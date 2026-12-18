//
//  AvatarImageLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation
import Kingfisher
import UIKit

@MainActor
final class AvatarImageLoader {
    enum LoadResult {
        case success(url: URL, cacheType: CacheType)
        case failure(url: URL, reason: String)
    }

    struct UpdateEvent {
        let url: URL
        let image: UIImage
    }

    static let didUpdateAvatarNotification = Notification.Name("NodeSeekAvatarImageDidUpdate")
    static let updateEventUserInfoKey = "event"

    typealias Completion = (LoadResult) -> Void

    static let shared = AvatarImageLoader()

    let cache: ImageCache
    let notificationCenter: NotificationCenter

    private let downloader: ImageDownloader
    // 单独的下载器避免同一 URL 的回源请求被合并到正在进行的普通加载。
    private lazy var originDownloader: ImageDownloader = {
        let downloader = AvatarImageLoadingOptions.makeDownloader(name: "NodeSeekAvatarOrigin")
        downloader.downloadTimeout = 20
        return downloader
    }()
    private lazy var originalSession: URLSession = {
        URLSession(configuration: AvatarImageLoadingOptions.makeSessionConfiguration())
    }()
    private let cookieSession: NodeSeekCookieSessionManaging
    private var activeRequestTokens: [ObjectIdentifier: UUID] = [:]
    private var activePrefetchers: [UUID: ImagePrefetcher] = [:]

    convenience init() {
        self.init(cookieSession: NodeSeekCookieSession())
    }

    convenience init(cookieBridge: CookieBridge) {
        self.init(cookieSession: NodeSeekCookieSession(bridge: cookieBridge))
    }

    init(
        cookieSession: NodeSeekCookieSessionManaging,
        cache: ImageCache? = nil,
        downloader: ImageDownloader? = nil,
        originDownloader: ImageDownloader? = nil,
        originalSession: URLSession? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.cookieSession = cookieSession
        self.cache = cache ?? AvatarImageLoadingOptions.cache
        self.downloader = downloader ?? AvatarImageLoadingOptions.makeDownloader()
        self.notificationCenter = notificationCenter
        if let originDownloader {
            self.originDownloader = originDownloader
        }
        if let originalSession {
            self.originalSession = originalSession
        }
    }

    /// 同步读取内存缓存中的头像，不触发磁盘 I/O 或网络请求，也不会延长缓存有效期。
    func memoryCachedAvatarImage(for url: URL?) -> UIImage? {
        guard let url = ImageURLResolver.resolve(url) else { return nil }
        return cache.retrieveImageInMemoryCache(
            forKey: url.cacheKey,
            options: kingfisherOptions
        )
    }

    /// 仅从本地内存或磁盘缓存读取头像，不发起网络请求，也不会延长缓存有效期。
    func cachedAvatarImage(from url: URL?) async -> UIImage? {
        guard let url = ImageURLResolver.resolve(url) else { return nil }
        let options = kingfisherOptions + [.onlyFromCache]
        return try? await KingfisherManager.shared.retrieveImage(with: url, options: options).image
    }

    /// 返回可直接显示的头像。回源成功并解码后更新缓存，并通知页面同步更新。
    func avatarImage(from url: URL?, refreshFromOrigin: Bool) async -> UIImage? {
        guard let url = ImageURLResolver.resolve(url) else { return nil }
        let options = refreshFromOrigin
            ? AvatarImageLoadingOptions.makeOptions(
                downloader: originDownloader,
                refreshFromOrigin: true,
                cache: cache
            ) + [.forceRefresh]
            : kingfisherOptions
        let manager = KingfisherManager.shared
        let image: UIImage?
        do {
            image = try await manager.retrieveImage(with: url, options: options).image
        } catch let error as KingfisherError where AvatarImageLoadFailure.isHTMLPayload(error) && !Task.isCancelled {
            await cookieSession.prepareMediaRequest()
            image = try? await manager.retrieveImage(with: url, options: options).image
        } catch {
            image = nil
        }

        if refreshFromOrigin, let image {
            notifyAvatarUpdated(url: url, image: image)
        }
        return image
    }

    /// 直拉头像原图字节，不经过帖子图 14 天磁盘缓存，遇 challenge 页面时同步 Cookie 后重试一次。
    func fetchOriginalAvatarData(
        from url: URL?,
        refreshFromOrigin: Bool = true
    ) async -> (data: Data, mimeType: String?)? {
        guard let resolvedURL = ImageURLResolver.resolve(url) else { return nil }
        let firstAttempt = await performOriginalRequest(for: resolvedURL, refreshFromOrigin: refreshFromOrigin)
        switch firstAttempt {
        case let .success(payload):
            return payload
        case .challenge where !Task.isCancelled:
            await cookieSession.prepareMediaRequest()
            guard !Task.isCancelled else { return nil }
            if case let .success(payload) = await performOriginalRequest(for: resolvedURL, refreshFromOrigin: refreshFromOrigin) {
                return payload
            }
            return nil
        case .challenge, .failure:
            return nil
        }
    }

    /// 将头像原图下采样写入头像缩略图缓存，并广播更新，使小头像与刚看完的大头像立刻一致。
    @discardableResult
    func syncAvatarThumbnail(fromOriginalData data: Data, for url: URL?) async -> UIImage? {
        guard let resolvedURL = ImageURLResolver.resolve(url) else { return nil }
        let parsedOptions = KingfisherParsedOptionsInfo(kingfisherOptions)
        let processor = AvatarImageProcessor(size: AvatarImageLoadingOptions.targetSize)
        let processed = await Task.detached(priority: .userInitiated) {
            processor.process(item: .data(data), options: parsedOptions)
        }.value
        guard let thumbnail = processed, !Task.isCancelled else {
            return nil
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            cache.store(
                thumbnail,
                original: nil,
                forKey: resolvedURL.cacheKey,
                options: parsedOptions,
                toDisk: true
            ) { _ in
                continuation.resume()
            }
        }
        notifyAvatarUpdated(url: resolvedURL, image: thumbnail)
        return thumbnail
    }

    /// 提前把头像放进内存缓存：磁盘已有的直接读入内存，没有的先下载。
    /// 滚到对应行时直接命中内存，不再在主线程查磁盘，也不会出现淡入。
    func prefetch(_ urls: [URL?]) {
        var seen = Set<URL>()
        let resolved = urls
            .compactMap { ImageURLResolver.resolve($0) }
            .filter { seen.insert($0).inserted }
        guard !resolved.isEmpty else { return }

        let key = UUID()
        let prefetcher = ImagePrefetcher(
            urls: resolved,
            options: kingfisherOptions + [.alsoPrefetchToMemory],
            completionHandler: { _, _, _ in
                Task { @MainActor in
                    self.activePrefetchers.removeValue(forKey: key)
                }
            }
        )
        activePrefetchers[key] = prefetcher
        prefetcher.start()
    }

    func cancel(on imageView: UIImageView) {
        activeRequestTokens.removeValue(forKey: ObjectIdentifier(imageView))
        imageView.kf.cancelDownloadTask()
    }

    func loadImage(
        into imageView: UIImageView,
        requestID: String,
        imageURL: URL?,
        completion: Completion? = nil
    ) {
        loadAvatar(
            into: imageView,
            postID: requestID,
            avatarURL: imageURL,
            completion: completion
        )
    }

    func loadAvatar(
        into imageView: UIImageView,
        postID: String,
        avatarURL: URL?,
        completion: Completion? = nil
    ) {
        AvatarDimOverlayView.install(on: imageView)
        let requestToken = beginRequest(for: imageView)
        imageView.image = AvatarPlaceholderImage.image

        guard let avatarURL = ImageURLResolver.resolve(avatarURL) else {
            logAvatar(.notice, "头像URL缺失或非法 id=\(postID)")
            finishIfCurrent(requestToken, for: imageView)
            return
        }

        logAvatar(.debug, "开始加载头像 id=\(postID), url=\(avatarURL.absoluteString)")
        loadWithKingfisher(
            into: imageView,
            requestToken: requestToken,
            postID: postID,
            avatarURL: avatarURL,
            allowsCookieRetry: true,
            completion: completion
        )
    }

    func notifyAvatarUpdated(url: URL, image: UIImage) {
        let resolvedURL = ImageURLResolver.resolve(url) ?? url
        notificationCenter.post(
            name: Self.didUpdateAvatarNotification,
            object: self,
            userInfo: [Self.updateEventUserInfoKey: UpdateEvent(url: resolvedURL, image: image)]
        )
    }

    private enum OriginalFetchAttempt {
        case success((data: Data, mimeType: String?))
        case challenge
        case failure
    }

    private func performOriginalRequest(for url: URL, refreshFromOrigin: Bool) async -> OriginalFetchAttempt {
        let request = AvatarImageLoadingOptions.makeOriginalRequest(for: url, refreshFromOrigin: refreshFromOrigin)
        do {
            let (data, response) = try await originalSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure
            }
            if HTMLPayloadInspector.looksLikeHTMLPayload(data) {
                return .challenge
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                return (httpResponse.statusCode == 403 || httpResponse.statusCode == 503) ? .challenge : .failure
            }
            guard SVGContentInspector.looksLikeSVG(data) || AvatarImageProcessor.shouldAttemptBitmapDecode(data) else {
                return .failure
            }
            return .success((data: data, mimeType: httpResponse.mimeType))
        } catch {
            return .failure
        }
    }

    private func logAvatar(_ level: AppLogLevel, _ message: @autoclosure () -> String) {
        guard NodeSeekDebugConfig.enableAvatarImageLogs else { return }
        AppLog.log(level, .image, message())
    }

    private func beginRequest(for imageView: UIImageView) -> UUID {
        let viewID = ObjectIdentifier(imageView)
        let requestToken = UUID()
        activeRequestTokens[viewID] = requestToken
        imageView.kf.cancelDownloadTask()
        return requestToken
    }

    private func loadWithKingfisher(
        into imageView: UIImageView,
        requestToken: UUID,
        postID: String,
        avatarURL: URL,
        allowsCookieRetry: Bool,
        completion: Completion?
    ) {
        guard isCurrent(requestToken, for: imageView) else { return }

        imageView.kf.setImage(
            with: avatarURL,
            placeholder: AvatarPlaceholderImage.image,
            options: kingfisherOptions,
            completionHandler: { [weak self, weak imageView] result in
                guard let self, let imageView else { return }
                guard self.isCurrent(requestToken, for: imageView) else {
                    self.logAvatar(.debug, "忽略过期头像回调 id=\(postID)")
                    return
                }

                switch result {
                case let .success(retrieveResult):
                    self.logAvatar(.debug, "头像加载成功 id=\(postID), cache=\(String(describing: retrieveResult.cacheType))")
                    self.completeSuccess(
                        requestToken: requestToken,
                        imageView: imageView,
                        url: avatarURL,
                        cacheType: retrieveResult.cacheType,
                        completion: completion
                    )

                case let .failure(error):
                    self.handleKingfisherFailure(
                        error,
                        imageView: imageView,
                        requestToken: requestToken,
                        postID: postID,
                        avatarURL: avatarURL,
                        allowsCookieRetry: allowsCookieRetry,
                        completion: completion
                    )
                }
            }
        )
    }

    private func handleKingfisherFailure(
        _ error: KingfisherError,
        imageView: UIImageView,
        requestToken: UUID,
        postID: String,
        avatarURL: URL,
        allowsCookieRetry: Bool,
        completion: Completion?
    ) {
        if allowsCookieRetry, AvatarImageLoadFailure.isHTMLPayload(error) {
            retryAfterCookieSync(
                imageView: imageView,
                requestToken: requestToken,
                postID: postID,
                avatarURL: avatarURL,
                completion: completion
            )
            return
        }

        let details = AvatarImageLoadFailure.details(for: error)
        logAvatar(.error, "头像加载失败 id=\(postID), url=\(avatarURL.absoluteString), error=\(details)")
        completeFailure(
            requestToken: requestToken,
            imageView: imageView,
            url: avatarURL,
            reason: details,
            completion: completion
        )
    }

    private func retryAfterCookieSync(
        imageView: UIImageView,
        requestToken: UUID,
        postID: String,
        avatarURL: URL,
        completion: Completion?
    ) {
        logAvatar(.warning, "头像疑似 challenge 页面，准备同步 Cookie 后重试 id=\(postID), url=\(avatarURL.absoluteString)")
        Task { @MainActor [weak self, weak imageView] in
            guard let self, let imageView else { return }
            guard self.isCurrent(requestToken, for: imageView) else { return }
            await self.cookieSession.prepareMediaRequest()
            guard self.isCurrent(requestToken, for: imageView) else { return }

            self.logAvatar(.info, "头像重试前已同步 WebView Cookie 到 URLSession id=\(postID)")
            self.loadWithKingfisher(
                into: imageView,
                requestToken: requestToken,
                postID: postID,
                avatarURL: avatarURL,
                allowsCookieRetry: false,
                completion: completion
            )
        }
    }

    private func completeSuccess(
        requestToken: UUID,
        imageView: UIImageView,
        url: URL,
        cacheType: CacheType,
        completion: Completion?
    ) {
        finishIfCurrent(requestToken, for: imageView)
        completion?(.success(url: url, cacheType: cacheType))
    }

    private func completeFailure(
        requestToken: UUID,
        imageView: UIImageView,
        url: URL,
        reason: String,
        completion: Completion?
    ) {
        finishIfCurrent(requestToken, for: imageView)
        completion?(.failure(url: url, reason: reason))
    }

    private var kingfisherOptions: KingfisherOptionsInfo {
        AvatarImageLoadingOptions.makeOptions(downloader: downloader, cache: cache)
    }

    private func isCurrent(_ requestToken: UUID, for imageView: UIImageView) -> Bool {
        activeRequestTokens[ObjectIdentifier(imageView)] == requestToken
    }

    private func finishIfCurrent(_ requestToken: UUID, for imageView: UIImageView) {
        let viewID = ObjectIdentifier(imageView)
        guard activeRequestTokens[viewID] == requestToken else { return }
        activeRequestTokens.removeValue(forKey: viewID)
    }
}
