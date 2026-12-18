//
//  AvatarCacheStrategyTests.swift
//  nodeseekTests
//

import Foundation
import Kingfisher
import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class AvatarCacheStrategyTests: XCTestCase {
    private var createdCaches: [ImageCache] = []
    private var createdSuiteNames: [String] = []

    override func tearDown() async throws {
        for cache in createdCaches {
            cache.clearMemoryCache()
            await cache.clearDiskCache()
        }
        createdCaches.removeAll()
        for suiteName in createdSuiteNames {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        createdSuiteNames.removeAll()
        StubAvatarURLProtocol.reset()
        try await super.tearDown()
    }

    func testAvatarCacheOptionsUseFixedTTLWithoutExtendingExpiration() {
        let cache = AvatarImageLoadingOptions.cache
        XCTAssertEqual(Self.seconds(of: cache.memoryStorage.config.expiration) ?? -1, AvatarCachePolicy.memoryExpirationSeconds, accuracy: 0.5)
        XCTAssertEqual(Self.seconds(of: cache.diskStorage.config.expiration) ?? -1, AvatarCachePolicy.diskExpirationSeconds, accuracy: 0.5)
        XCTAssertEqual(cache.diskStorage.config.sizeLimit, AvatarCachePolicy.diskSizeLimitBytes)

        let downloader = ImageDownloader(name: "AvatarCacheStrategyTests-Options")
        let parsed = KingfisherParsedOptionsInfo(AvatarImageLoadingOptions.makeOptions(downloader: downloader))

        XCTAssertEqual(Self.seconds(of: parsed.memoryCacheExpiration) ?? -1, AvatarCachePolicy.memoryExpirationSeconds, accuracy: 0.5)
        XCTAssertEqual(Self.seconds(of: parsed.diskCacheExpiration) ?? -1, AvatarCachePolicy.diskExpirationSeconds, accuracy: 0.5)
        if case .none = parsed.memoryCacheAccessExtendingExpiration {} else {
            XCTFail("内存缓存不应因读取自动续期")
        }
        if case .none = parsed.diskCacheAccessExtendingExpiration {} else {
            XCTFail("磁盘缓存不应因读取自动续期")
        }
    }

    func testDiskReadDoesNotExtendExpirationTimestamp() async throws {
        let cache = makeIsolatedCache()
        let url = URL(string: "https://avatar.invalid/fixed-ttl-\(UUID().uuidString).png")!
        let downloader = ImageDownloader(name: "AvatarCacheStrategyTests-DiskRead-\(UUID().uuidString)")
        let rawOptions = AvatarImageLoadingOptions.makeOptions(downloader: downloader, cache: cache)
        let options = KingfisherParsedOptionsInfo(rawOptions)
        let image = Self.solidImage(.red, size: CGSize(width: 56, height: 56))

        await store(image, forKey: url.cacheKey, options: options, in: cache)
        cache.clearMemoryCache()

        let filePath = cache.cachePath(forKey: url.cacheKey, processorIdentifier: options.processor.identifier)
        let shortenedExpiration = Date().addingTimeInterval(600)
        try FileManager.default.setAttributes([.modificationDate: shortenedExpiration], ofItemAtPath: filePath)

        let loaded: UIImage? = await withCheckedContinuation { continuation in
            cache.retrieveImageInDiskCache(forKey: url.cacheKey, options: rawOptions) { result in
                continuation.resume(returning: try? result.get())
            }
        }
        XCTAssertNotNil(loaded)

        // 等待 Kingfisher 异步元数据队列执行完毕，确认未把过期时间顺延回 24 小时后。
        try await Task.sleep(nanoseconds: 150_000_000)
        let attrs = try FileManager.default.attributesOfItem(atPath: filePath)
        let afterReadExpiration = try XCTUnwrap(attrs[.modificationDate] as? Date)
        XCTAssertEqual(afterReadExpiration.timeIntervalSince1970, shortenedExpiration.timeIntervalSince1970, accuracy: 2.0)
    }

    func testMigrationClearsLegacyDiskCacheOnceAndPreservesNewCacheAfterward() async throws {
        let cache = makeIsolatedCache()
        let defaults = makeIsolatedDefaults()
        let url = URL(string: "https://avatar.invalid/legacy-\(UUID().uuidString).png")!
        let downloader = ImageDownloader(name: "AvatarCacheStrategyTests-Migration-\(UUID().uuidString)")
        let options = KingfisherParsedOptionsInfo(AvatarImageLoadingOptions.makeOptions(downloader: downloader, cache: cache))

        await store(Self.solidImage(.red, size: CGSize(width: 56, height: 56)), forKey: url.cacheKey, options: options, in: cache)
        XCTAssertTrue(cache.isCached(forKey: url.cacheKey, processorIdentifier: options.processor.identifier))

        let didMigrateFirst = await runMigration(cache: cache, defaults: defaults)
        XCTAssertTrue(didMigrateFirst)
        XCTAssertEqual(defaults.integer(forKey: AvatarCachePolicy.policyVersionStorageKey), AvatarCachePolicy.policyVersion)
        XCTAssertFalse(cache.isCached(forKey: url.cacheKey, processorIdentifier: options.processor.identifier))

        // 迁移后写入的新缓存不应在后续启动被重复清空。
        await store(Self.solidImage(.blue, size: CGSize(width: 56, height: 56)), forKey: url.cacheKey, options: options, in: cache)
        let didMigrateSecond = await runMigration(cache: cache, defaults: defaults)
        XCTAssertFalse(didMigrateSecond)
        XCTAssertTrue(cache.isCached(forKey: url.cacheKey, processorIdentifier: options.processor.identifier))
    }

    private func runMigration(cache: ImageCache, defaults: UserDefaults) async -> Bool {
        var started = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            started = AvatarCacheMigration.migrateIfNeeded(cache: cache, defaults: defaults) {
                continuation.resume()
            }
        }
        return started
    }

    func testSVGPreviewAndThumbnailAreRasterizedOffMainThread() async throws {
        let cache = makeIsolatedCache()
        let loader = makeIsolatedLoader(cache: cache)
        let url = URL(string: "https://avatar.invalid/preview-\(UUID().uuidString).svg")!
        let svg = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 60 60">
          <rect width="60" height="60" fill="blue"/>
        </svg>
        """.utf8)
        StubAvatarURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/svg+xml"]
            )!
            return (response, svg)
        }

        // 其他测试遗留的后台绘制也会回调，只要求本测试的两次绘制都在、且没有任何一次在主线程。
        let lock = NSLock()
        var renderThreads: [Bool] = []
        SVGImageRenderer.renderThreadObserver = { isMainThread, _ in lock.withLock { renderThreads.append(isMainThread) } }
        defer { SVGImageRenderer.renderThreadObserver = nil }
        let photo = await AvatarOriginalPhotoLoader.photo(for: url, loader: loader)
        let thumbnail = await loader.cachedAvatarImage(from: url)
        let observed = lock.withLock { renderThreads }
        XCTAssertGreaterThanOrEqual(observed.count, 2)
        XCTAssertFalse(observed.contains(true))
        XCTAssertEqual(photo?.original.data, svg)
        XCTAssertEqual(photo?.image.size.width, 512)
        XCTAssertEqual(thumbnail?.size.width, 56)
        XCTAssertEqual(thumbnail?.scale, UIScreen.main.scale)
        XCTAssertEqual(Self.dominantChannel(of: try XCTUnwrap(thumbnail)), .blue)
    }

    func testOriginalPhotoLoaderFetchesLatestAndSyncsThumbnailCacheAndAvatarView() async throws {
        let cache = makeIsolatedCache()
        let notificationCenter = NotificationCenter()
        let url = URL(string: "https://avatar.invalid/sync-\(UUID().uuidString).png")!
        let oldImage = Self.solidImage(.red, size: CGSize(width: 56, height: 56))
        let newPNG = Self.pngData(.blue, size: CGSize(width: 120, height: 120))

        StubAvatarURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, newPNG)
        }

        let loader = makeIsolatedLoader(cache: cache, notificationCenter: notificationCenter)
        let options = KingfisherParsedOptionsInfo(AvatarImageLoadingOptions.makeOptions(
            downloader: makeStubDownloader(),
            cache: cache
        ))
        await store(oldImage, forKey: url.cacheKey, options: options, in: cache)

        let avatarView = NodeSeekAvatarView(loader: loader)
        avatarView.load(url: url, requestID: "sync-test")
        try await waitUntil { avatarView.image != nil && Self.dominantChannel(of: avatarView.image!) == .red }

        let loadedPhoto = await AvatarOriginalPhotoLoader.photo(for: url, loader: loader)
        let photo = try XCTUnwrap(loadedPhoto)
        XCTAssertEqual(Self.dominantChannel(of: photo.image), .blue)
        XCTAssertEqual(photo.original.data, newPNG)

        try await waitUntil { avatarView.image != nil && Self.dominantChannel(of: avatarView.image!) == .blue }
        let cachedAfterSyncImage = await loader.cachedAvatarImage(from: url)
        let cachedAfterSync = try XCTUnwrap(cachedAfterSyncImage)
        XCTAssertEqual(Self.dominantChannel(of: cachedAfterSync), .blue)
    }

    func testNodeSeekAvatarViewOriginRefreshKeepsOldImageWhileLoadingAndOnFailure() async throws {
        let cache = makeIsolatedCache()
        let notificationCenter = NotificationCenter()
        let url = URL(string: "https://avatar.invalid/profile-refresh-\(UUID().uuidString).png")!
        let oldImage = Self.solidImage(.red, size: CGSize(width: 56, height: 56))
        let newPNG = Self.pngData(.blue, size: CGSize(width: 90, height: 90))

        let loader = makeIsolatedLoader(cache: cache, notificationCenter: notificationCenter)
        let options = KingfisherParsedOptionsInfo(AvatarImageLoadingOptions.makeOptions(
            downloader: makeStubDownloader(),
            cache: cache
        ))
        await store(oldImage, forKey: url.cacheKey, options: options, in: cache)

        StubAvatarURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, newPNG)
        }

        let avatarView = NodeSeekAvatarView(loader: loader)
        avatarView.loadRefreshingFromOrigin(url: url)
        // 进入个人主页瞬间先展示已有缓存旧图，不闪占位。
        XCTAssertEqual(Self.dominantChannel(of: try XCTUnwrap(avatarView.image)), .red)

        try await waitUntil { avatarView.image != nil && Self.dominantChannel(of: avatarView.image!) == .blue }

        // 再次回源失败时应继续保留现有新图，不退回占位图。
        StubAvatarURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 500,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data())
        }
        avatarView.loadRefreshingFromOrigin(url: url)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(Self.dominantChannel(of: try XCTUnwrap(avatarView.image)), .blue)
    }

    func testOriginalPhotoLoaderRetriesOnceAfterCookieSyncOnHTMLChallenge() async throws {
        let cache = makeIsolatedCache()
        let cookieSession = StubCookieSession()
        let url = URL(string: "https://avatar.invalid/challenge-\(UUID().uuidString).png")!
        let validPNG = Self.pngData(.green, size: CGSize(width: 80, height: 80))

        var attempts = 0
        StubAvatarURLProtocol.handler = { request in
            attempts += 1
            if attempts == 1 {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/html"]
                )!
                return (response, Data("<html><title>Just a moment...</title></html>".utf8))
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, validPNG)
        }

        let loader = makeIsolatedLoader(cache: cache, cookieSession: cookieSession)
        let loadedPhoto = await AvatarOriginalPhotoLoader.photo(for: url, loader: loader)
        let photo = try XCTUnwrap(loadedPhoto)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(cookieSession.prepareMediaRequestCount, 1)
        XCTAssertEqual(Self.dominantChannel(of: photo.image), .green)
    }

    func testSettingsAvatarStorageDetailUsesFixedTTLSummary() {
        XCTAssertEqual(StorageUsageItem.Kind.avatars.detail, "超过 50 MB 或缓存满 24 小时后自动清理")
    }

    func testUserProfileOpeningRefreshesAvatarFromOriginAndUpdatesCache() async throws {
        let uid = 987654
        let avatarURL = NodeSeekNotificationURLBuilder.avatarURL(memberID: uid)
        let cache = makeIsolatedCache()
        let oldImage = Self.solidImage(.red, size: CGSize(width: 56, height: 56))
        let newPNG = Self.pngData(.blue, size: CGSize(width: 96, height: 96))

        let loader = makeIsolatedLoader(cache: cache)
        let options = KingfisherParsedOptionsInfo(AvatarImageLoadingOptions.makeOptions(
            downloader: makeStubDownloader(),
            cache: cache
        ))
        await store(oldImage, forKey: avatarURL.cacheKey, options: options, in: cache)

        let profileJSON = Data("""
        {"success":true,"detail":{"member_id":\(uid),"member_name":"测试用户","rank":3,"coin":0,"stardust":0,
        "bio":"","nPost":0,"nComment":0,"follows":0,"fans":0,"readme":"","roles":[],"followed":false}}
        """.utf8)
        var requestedAvatarWithNoCache = false
        StubAvatarURLProtocol.handler = { request in
            let url = request.url!
            if url.path.contains("/avatar/") {
                if request.value(forHTTPHeaderField: "Cache-Control") == "no-cache" {
                    requestedAvatarWithNoCache = true
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "image/png"]
                )!
                return (response, newPNG)
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, profileJSON)
        }

        let client = NodeSeekUserContentClient(session: URLSession(configuration: makeStubSessionConfiguration()))
        let store = CurrentAccountStore(storageKey: "avatar-profile-refresh-\(UUID().uuidString)")
        let controller = UserProfileViewController(
            uid: uid,
            client: client,
            currentAccountStore: store,
            avatarLoader: loader
        )
        controller.loadViewIfNeeded()

        func findAvatarImageView() -> UIImageView? {
            func descendants(_ view: UIView) -> [UIView] {
                [view] + view.subviews.flatMap(descendants)
            }
            return descendants(controller.view)
                .first { $0.accessibilityIdentifier == "user-profile-avatar" }?
                .subviews
                .compactMap { $0 as? UIImageView }
                .first
        }

        try await waitUntil {
            guard let image = findAvatarImageView()?.image else { return false }
            return Self.dominantChannel(of: image) == .blue
        }
        XCTAssertTrue(requestedAvatarWithNoCache)
        let cachedImage = await loader.cachedAvatarImage(from: avatarURL)
        let cached = try XCTUnwrap(cachedImage)
        XCTAssertEqual(Self.dominantChannel(of: cached), .blue)
        await store.clear()
    }

    // MARK: - Helpers

    private static func seconds(of expiration: StorageExpiration?) -> TimeInterval? {
        guard case let .seconds(seconds) = expiration else { return nil }
        return seconds
    }

    private func makeIsolatedCache() -> ImageCache {
        let cache = AvatarImageLoadingOptions.makeCache(name: "AvatarCacheStrategyTests-\(UUID().uuidString)")
        createdCaches.append(cache)
        return cache
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.nodeseek.tests.avatar.\(UUID().uuidString)"
        createdSuiteNames.append(suiteName)
        return UserDefaults(suiteName: suiteName)!
    }

    private func makeStubSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAvatarURLProtocol.self]
        return config
    }

    private func makeStubDownloader() -> ImageDownloader {
        let downloader = ImageDownloader(name: "StubAvatarDownloader-\(UUID().uuidString)")
        downloader.sessionConfiguration = makeStubSessionConfiguration()
        return downloader
    }

    private func makeIsolatedLoader(
        cache: ImageCache,
        cookieSession: NodeSeekCookieSessionManaging? = nil,
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> AvatarImageLoader {
        AvatarImageLoader(
            cookieSession: cookieSession ?? StubCookieSession(),
            cache: cache,
            downloader: makeStubDownloader(),
            originDownloader: makeStubDownloader(),
            originalSession: URLSession(configuration: makeStubSessionConfiguration()),
            notificationCenter: notificationCenter
        )
    }

    private func store(
        _ image: UIImage,
        forKey key: String,
        options: KingfisherParsedOptionsInfo,
        in cache: ImageCache
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            cache.store(image, original: nil, forKey: key, options: options, toDisk: true) { _ in
                continuation.resume()
            }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertTrue(condition())
    }

    private enum Channel {
        case red, green, blue, other
    }

    private static func dominantChannel(of image: UIImage) -> Channel {
        guard let cgImage = image.cgImage else { return .other }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .other }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Int(pixel[0]), g = Int(pixel[1]), b = Int(pixel[2])
        if r > 180 && r > g + 80 && r > b + 80 { return .red }
        if g > 180 && g > r + 80 && g > b + 80 { return .green }
        if b > 180 && b > r + 80 && b > g + 80 { return .blue }
        return .other
    }

    private static func solidImage(_ color: UIColor, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private static func pngData(_ color: UIColor, size: CGSize) -> Data {
        solidImage(color, size: size).pngData() ?? Data()
    }
}

@MainActor
private final class StubCookieSession: NodeSeekCookieSessionManaging {
    private(set) var prepareMediaRequestCount = 0

    func prepareWebViewLoad(userInterfaceStyle: UIUserInterfaceStyle?) async {}
    func captureWebViewSession() async {}
    func prepareHTTPLoad() async {}
    func prepareMediaRequest() async {
        prepareMediaRequestCount += 1
    }
    func clearLoginSession() async {}
}

private final class StubAvatarURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func reset() {
        handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
