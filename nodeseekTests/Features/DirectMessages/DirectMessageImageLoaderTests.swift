import Foundation
import Kingfisher
import Testing
import UIKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct DirectMessageImageLoaderTests {
    private let url = URL(string: "https://fixture.invalid/i/sample.png")!

    @Test func seededThumbnailIsShownWithoutDownloading() async throws {
        let (downloader, cache) = makeEnvironment()
        let local = Self.pngImage()
        DirectMessageImageLoader.seedThumbnail(local, for: url, cache: cache)

        #expect(DirectMessageImageLoader.cachedThumbnail(url, cache: cache) != nil)
        _ = try await DirectMessageImageLoader.thumbnail(url, downloader: downloader, cache: cache)
        #expect(ImageStubProtocol.requests.isEmpty)
    }

    @Test func thumbnailDownloadsOnceWithoutCookiesAndThenHitsCache() async throws {
        let (downloader, cache) = makeEnvironment()
        ImageStubProtocol.body = Self.pngData()

        let image = try await DirectMessageImageLoader.thumbnail(url, downloader: downloader, cache: cache)
        #expect(image.size.width > 0)
        _ = try await DirectMessageImageLoader.thumbnail(url, downloader: downloader, cache: cache)

        #expect(ImageStubProtocol.requests.count == 1)
        let request = try #require(ImageStubProtocol.requests.first)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Accept") == "image/*")
    }

    @Test(arguments: [false, true])
    func oversizedImageIsRejectedWithAndWithoutContentLength(hasLength: Bool) async throws {
        let data = Self.pngData()
        let (strict, _) = makeEnvironment(maximumBytes: data.count - 1)
        ImageStubProtocol.body = data
        ImageStubProtocol.sendsContentLength = hasLength
        await #expect(throws: (any Error).self) {
            try await DirectMessageImageLoader.original(url, downloader: strict)
        }

        let (allowed, _) = makeEnvironment(maximumBytes: data.count)
        ImageStubProtocol.body = data
        ImageStubProtocol.sendsContentLength = hasLength
        #expect(try await DirectMessageImageLoader.original(url, downloader: allowed) == data)
    }

    @Test func nonHTTPSAddressesAndRedirectsAreRejected() async throws {
        let (downloader, cache) = makeEnvironment()
        ImageStubProtocol.body = Self.pngData()

        let plain = try #require(URL(string: "http://fixture.invalid/i/sample.png"))
        await #expect(throws: (any Error).self) {
            try await DirectMessageImageLoader.thumbnail(plain, downloader: downloader, cache: cache)
        }
        #expect(ImageStubProtocol.requests.isEmpty)

        ImageStubProtocol.redirectTarget = plain
        await #expect(throws: (any Error).self) {
            try await DirectMessageImageLoader.original(url, downloader: downloader)
        }
        #expect(ImageStubProtocol.requests.map(\.url) == [url])
    }

    @Test func failedResponseIsNotCached() async throws {
        let (downloader, cache) = makeEnvironment()
        ImageStubProtocol.body = Self.pngData()
        ImageStubProtocol.statusCode = 404
        await #expect(throws: (any Error).self) {
            try await DirectMessageImageLoader.thumbnail(url, downloader: downloader, cache: cache)
        }
        #expect(DirectMessageImageLoader.cachedThumbnail(url, cache: cache) == nil)
    }

    private func makeEnvironment(maximumBytes: Int = DirectMessageImageLoader.maximumBytes) -> (ImageDownloader, ImageCache) {
        ImageStubProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageStubProtocol.self]
        let downloader = DirectMessageImageLoader.makeDownloader(configuration: configuration, maximumBytes: maximumBytes)
        downloader.downloadTimeout = 5
        let cache = ImageCache(name: "direct-message-tests-\(UUID().uuidString)")
        return (downloader, cache)
    }

    private static func pngImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private static func pngData() -> Data {
        pngImage().pngData()!
    }
}

private nonisolated final class ImageStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var sendsContentLength = true
    nonisolated(unsafe) static var redirectTarget: URL?

    static func reset() {
        requests = []
        body = Data()
        statusCode = 200
        sendsContentLength = true
        redirectTarget = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let url = request.url!
        if let target = Self.redirectTarget, target != url {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let headers = Self.sendsContentLength ? ["Content-Length": "\(Self.body.count)"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: Self.statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
