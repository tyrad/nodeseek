//
//  DetailImageLoaderTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/1.
//

import CryptoKit
import Darwin
import Foundation
import ImageIO
@testable import nodeseek
import Testing
import UIKit

@MainActor
@Suite(.serialized)
struct DetailImageLoaderTests {
    @Test func inlineFailureIsExplicitAndNeverBecomesAnEightPixelImageSize() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/broken.webp"))
        DetailImageURLProtocol.reset()
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        for optimized in [true, false] {
            let loader = DetailImageLoader(session: session, cacheDirectory: directory.appendingPathComponent(String(optimized)))
            DetailImageURLProtocol.stub(data: Data("<!doctype html><html>expired image host</html>".utf8), mimeType: "text/html", for: url)
            for _ in 0 ..< 2 {
                let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
                    loader.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1, allowsOptimization: optimized) {
                        continuation.resume(returning: $0)
                    }
                }
                #expect(result.isFallback)
                #expect(result.originalSize == nil)
                #expect(result.animationAsset == nil)
                #expect(loader.detailImageCacheByteSize() == 0)
            }
            DetailImageURLProtocol.stub(data: try DetailWebPTestFixture.data(name: "static"), mimeType: "image/webp", for: url)
            let recovered: DetailInlineImageResult = await withCheckedContinuation { continuation in
                loader.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1, allowsOptimization: optimized) {
                    continuation.resume(returning: $0)
                }
            }
            #expect(!recovered.isFallback)
            #expect(recovered.originalSize == CGSize(width: 32, height: 24))
        }
        #expect(DetailImageURLProtocol.totalRequestCount() == 6)
    }

    @Test func animatedWebPBypassesLegacyJPEGAndSharesOnlyLiveAssets() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/animated.webp"))
        let data = try DetailWebPTestFixture.data()
        try Self.writeCachedThumbnail(Self.makeNoisyJPEGData(width: 20, height: 20, quality: 0.8), for: url, in: directory)
        DetailImageURLProtocol.reset()
        DetailImageURLProtocol.stub(data: data, mimeType: "image/webp", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        let loader = DetailImageLoader(session: session, cacheDirectory: directory)
        var first: DetailInlineImageResult? = await withCheckedContinuation { continuation in
            loader.loadImageForInlineResult(url, maxPixelWidth: 1000, displayScale: 3) {
                #expect(!Thread.isMainThread)
                continuation.resume(returning: $0)
            }
        }
        #expect(first?.animationAsset != nil)
        #expect(first?.originalSize == CGSize(width: 640, height: 640))
        #expect(first?.image?.size == CGSize(width: 512, height: 512))
        var second: DetailInlineImageResult? = await withCheckedContinuation { continuation in
            loader.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1) { continuation.resume(returning: $0) }
        }
        #expect(first?.animationAsset === second?.animationAsset)
        #expect(second?.image?.size == CGSize(width: 320, height: 320))
        let original = try await Self.loadOriginalImagePayload(loader: loader, url: url)
        #expect(original.data == data)
        let cold = DetailImageLoader(session: session, cacheDirectory: directory)
        let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
            cold.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1) { continuation.resume(returning: $0) }
        }
        #expect(result.animationAsset != nil)
        #expect(DetailImageURLProtocol.totalRequestCount() == 1)
        weak var asset = first?.animationAsset
        first = nil
        second = nil
        #expect(asset == nil, "原图资源不能被展示图缓存常驻持有")
    }

    @Test func webPIsDetectedFromContentAndDisabledOptimizationStillReturnsAnimation() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/animation.jpg"))
        DetailImageURLProtocol.reset()
        DetailImageURLProtocol.stub(data: try DetailWebPTestFixture.data(), mimeType: "application/octet-stream", for: url)
        let loader = DetailImageLoader(
            session: URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self)),
            cacheDirectory: directory, optimizationModeProvider: { .disabled }
        )
        let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
            loader.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1) { continuation.resume(returning: $0) }
        }
        #expect(result.animationAsset != nil)
        #expect(result.originalSize == CGSize(width: 640, height: 640))
        #expect(loader.detailImageCacheByteSize() == 0)
    }

    /// 4 张 6000×4000 大 WebP 并发加载：覆盖首次下载与“原图已缓存、缩略图缺失”两条路径，后者在全局队列并发解码。
    @Test func largeWebPsDecodeWithoutFullSizeMemoryPeak() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        DetailImageURLProtocol.reset()
        let data = try DetailWebPTestFixture.data(name: "webp-large-p3-6000x4000")
        let urls = try (0 ..< 4).map { index in
            let url = try #require(URL(string: "https://images.example.com/large/webp-\(index).webp"))
            DetailImageURLProtocol.stub(data: data, mimeType: "image/webp", for: url)
            return url
        }
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))

        func loadAll(_ loader: DetailImageLoader) async -> (results: [DetailInlineImageResult], peak: Int) {
            await Self.measurePeakFootprint {
                await withTaskGroup(of: DetailInlineImageResult.self) { group in
                    for url in urls {
                        group.addTask {
                            await withCheckedContinuation { continuation in
                                loader.loadImageForInlineResult(url, maxPixelWidth: 1100, displayScale: 3) {
                                    continuation.resume(returning: $0)
                                }
                            }
                        }
                    }
                    return await group.reduce(into: []) { $0.append($1) }
                }
            }
        }

        let network = await loadAll(DetailImageLoader(session: session, cacheDirectory: directory))
        let diskLoader = DetailImageLoader(session: session, cacheDirectory: directory)
        try diskLoader.clearDetailImageCache()
        let disk = await loadAll(diskLoader)

        for result in network.results + disk.results {
            #expect(!result.isFallback)
            #expect(result.animationAsset == nil)
            let image = try #require(result.image)
            #expect(max(image.size.width, image.size.height) * image.scale <= 1100)
        }
        #expect(DetailImageURLProtocol.totalRequestCount() == urls.count, "原图缓存命中时不应重复下载")
        // 旧 ImageIO 路径单张 6000×4000 位图即约 92MB，4 张并发会叠加至 300MB+。
        #expect(network.peak < 80 * 1_048_576, "首次下载峰值 \(network.peak / 1_048_576)MB")
        #expect(disk.peak < 80 * 1_048_576, "缓存命中并发解码峰值 \(disk.peak / 1_048_576)MB")
    }

    @Test func staticWebPRemainsStaticAndCanUseThumbnailCache() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/static.webp"))
        DetailImageURLProtocol.reset()
        DetailImageURLProtocol.stub(data: try DetailWebPTestFixture.data(name: "static"), mimeType: "image/webp", for: url)
        let loader = DetailImageLoader(
            session: URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self)),
            cacheDirectory: directory
        )
        let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
            loader.loadImageForInlineResult(url, maxPixelWidth: 320, displayScale: 1) { continuation.resume(returning: $0) }
        }
        #expect(result.animationAsset == nil)
        #expect(result.originalSize == CGSize(width: 32, height: 24))
        #expect(loader.detailImageCacheByteSize() > 0)
        #expect(DetailImageURLProtocol.totalRequestCount() == 1)
    }

    @Test func legacyThumbnailWithoutOriginalNeverStartsNetworkAcrossColdLoads() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/legacy.jpg"))
        let data = try Self.makeNoisyJPEGData(width: 60, height: 360, quality: 0.8)
        try Self.writeCachedThumbnail(data, for: url, in: directory)
        DetailImageURLProtocol.reset()
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        for _ in 0 ..< 2 {
            let loader = DetailImageLoader(session: session, cacheDirectory: directory)
            let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
                loader.loadImageForInlineResult(url, maxPixelWidth: 600, displayScale: 2) {
                    continuation.resume(returning: $0)
                }
            }
            #expect(result.originalSize == CGSize(width: 60, height: 360))
            #expect(result.image?.size == CGSize(width: 60, height: 360))
        }
        #expect(DetailImageURLProtocol.totalRequestCount() == 0)
    }

    @Test func terminalReportSharesItsFullBitmapBetweenInlinePreviewAndOriginalRequests() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("report.svg")
        let fixture = try #require(Bundle(for: DetailImagePlaceholderTests.self)
            .url(forResource: "baseline-check-place-svg", withExtension: "txt"))
        let data = try Data(contentsOf: fixture)
        try data.write(to: url)
        // 上一个测试类遗留的后台头像绘制也会回调，只数报告宽度（原版 1865、改后 1764）的绘制。
        let lock = NSLock()
        var renderWidths = [Int]()
        SVGImageRenderer.renderThreadObserver = { _, size in lock.withLock { renderWidths.append(Int(size.width)) } }
        func reportRenders() -> Int { lock.withLock { renderWidths.filter { [1865, 1764].contains($0) }.count } }
        defer { SVGImageRenderer.renderThreadObserver = nil }
        let loader = DetailImageLoader(session: .shared, cacheDirectory: directory)
        let inline = try #require(await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600))
        #expect(inline.cgImage?.width == 1865)
        #expect(reportRenders() == 1)
        let measuresLatency = ProcessInfo.processInfo.environment["NODESEEK_REPORT_REUSE_BENCHMARK"] == "1"
        var previewTimes = [Double]()
        for _ in 0 ..< (measuresLatency ? 12 : 2) {
            let start = CACurrentMediaTime()
            let preview = try #require(await Self.loadPreviewImage(loader: loader, url: url))
            previewTimes.append((CACurrentMediaTime() - start) * 1000)
            #expect(preview.cgImage?.width == inline.cgImage?.width)
            #expect(preview.cgImage?.height == inline.cgImage?.height)
        }
        if measuresLatency {
            print("Report preview: \(previewTimes.sorted()[6]) ms; renders: \(reportRenders())")
        }
        let original = try await Self.loadOriginalImagePayload(loader: loader, url: url)
        #expect(original.data == data)
        #expect(reportRenders() == 1)

        let changed = try #require(String(data: data, encoding: .utf8))
            .replacingOccurrences(of: "width=\"74ch\"", with: "width=\"70ch\"")
        try Data(changed.utf8).write(to: url, options: .atomic)
        let changedPreview = try #require(await Self.loadPreviewImage(loader: loader, url: url))
        #expect(changedPreview.cgImage?.width == 1764)
        #expect(reportRenders() == 2)

        try loader.clearDetailImageCache()
        let nextPreview = try #require(await Self.loadPreviewImage(loader: loader, url: url))
        #expect(nextPreview.cgImage?.width == 1764)
        #expect(reportRenders() == 3)
    }

    @Test(arguments: [true, false])
    func concurrentReportInlineAndPreviewRequestsShareOneRender(sameURL: Bool) async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/concurrent-report.svg"))
        let previewURL = sameURL ? url : url.appendingPathExtension("copy")
        DetailImageURLProtocol.reset()
        let data = Self.makeCheckPlaceReportSVGData()
        DetailImageURLProtocol.stub(data: data, mimeType: "image/svg+xml", for: url)
        DetailImageURLProtocol.stub(data: data, mimeType: "image/svg+xml", for: previewURL)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        let loader = DetailImageLoader(session: session, cacheDirectory: directory)
        let lock = NSLock()
        // 上一个测试类遗留的后台头像绘制也会回调，只数和报告同宽的绘制。
        var renderWidths = [Int]()
        SVGImageRenderer.renderThreadObserver = { _, size in lock.withLock { renderWidths.append(Int(size.width)) } }
        defer { SVGImageRenderer.renderThreadObserver = nil }

        async let inlineImage = Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)
        async let previewImage = Self.loadPreviewImage(loader: loader, url: previewURL)
        let (inline, preview) = await (inlineImage, previewImage)
        #expect(inline?.cgImage != nil)
        #expect(inline?.cgImage?.width == preview?.cgImage?.width)
        let reportWidth = try #require(inline?.cgImage?.width)
        #expect(lock.withLock { renderWidths.filter { $0 == reportWidth }.count } == 1)
        #expect(DetailImageURLProtocol.totalRequestCount() == (sameURL ? 1 : 2))
    }

    @Test func cachedOriginalIsReadAndDecodedOffTheMainThread() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.example.com/cached-preview.jpg"))
        let resolvedURL = try #require(ImageURLResolver.resolve(url))
        let data = try Self.makeNoisyJPEGData(width: 240, height: 180, quality: 0.9)
        try ImageDiskCache(directory: directory.appendingPathComponent("originals")).store(data, for: resolvedURL)
        DetailImageURLProtocol.reset()
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        let loader = DetailImageLoader(session: session, cacheDirectory: directory)

        // 大图浏览器在主线程发起请求；磁盘命中时读文件和整图解码不能占用主线程。
        let previewRanOnMain = await withCheckedContinuation { continuation in
            loader.loadImageForPreview(url) { _ in continuation.resume(returning: Thread.isMainThread) }
        }
        let originalRanOnMain = await withCheckedContinuation { continuation in
            loader.loadOriginalImagePayload(for: url) { _ in continuation.resume(returning: Thread.isMainThread) }
        }

        #expect(previewRanOnMain == false)
        #expect(originalRanOnMain == false)
        #expect(DetailImageURLProtocol.totalRequestCount() == 0)
    }

    @Test func localReportSupportsPreviewAndOriginalPayloadWithoutNetwork() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("report.jpg")
        let data = try Self.makeNoisyJPEGData(width: 240, height: 180, quality: 0.9)
        try data.write(to: url)
        DetailImageURLProtocol.reset()
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        let loader = DetailImageLoader(session: session, cacheDirectory: directory.appendingPathComponent("cache"))

        let image = try #require(await Self.loadPreviewImage(loader: loader, url: url))
        #expect(image.size == CGSize(width: 240, height: 180))
        let payload = try await Self.loadOriginalImagePayload(loader: loader, url: url)
        #expect(payload.data == data)
        #expect(payload.suggestedFileExtension == "jpg")
        #expect(DetailImageURLProtocol.totalRequestCount() == 0)

        try FileManager.default.removeItem(at: url)
        do {
            _ = try await Self.loadOriginalImagePayload(loader: loader, url: url)
            Issue.record("本地文件删除后不应返回旧文件或发起网络请求")
        } catch {
            #expect(error as? DetailOriginalFileError == .unavailable)
        }
        #expect(DetailImageURLProtocol.totalRequestCount() == 0)
    }

    @Test func inlineLongImagePreservesOriginalSizeWithBoundedDecodeAcrossCaches() async throws {
        let url = try #require(URL(string: "https://images.example.com/long.jpg"))
        let data = try Self.makeNoisyJPEGData(width: 750, height: 4500, quality: 0.8)
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        DetailImageURLProtocol.reset()
        DetailImageURLProtocol.stub(data: data, mimeType: "image/jpeg", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: DetailImageURLProtocol.self))
        let loader = DetailImageLoader(session: session, cacheDirectory: directory)
        let diskLoader = DetailImageLoader(session: session, cacheDirectory: directory)
        let unoptimizedLoader = DetailImageLoader(
            session: session, cacheDirectory: directory, optimizationModeProvider: { .disabled }
        )
        for currentLoader in [loader, loader, diskLoader, unoptimizedLoader] {
            let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
                currentLoader.loadImageForInlineResult(url, maxPixelWidth: 600, displayScale: 2) {
                    continuation.resume(returning: $0)
                }
            }
            let image = try #require(result.image)
            #expect(result.originalSize == CGSize(width: 750, height: 4500))
            #expect(max(image.size.width, image.size.height) <= 600)
            let layout = DetailImageLayout.presentation(for: try #require(result.originalSize), maxWidth: 320, kind: .normal)
            #expect(layout.size == CGSize(width: 320, height: 240))
            #expect(layout.mode == .topCrop)
        }
        #expect(DetailImageURLProtocol.totalRequestCount() == 1)
    }

    @Test func originalSizeMatchesRotatedThumbnailOrientation() throws {
        let data = try Self.makeNoisyJPEGData(width: 100, height: 1000, quality: 0.8)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let rotatedData = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(rotatedData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        #expect(ImageRenderer.pixelSize(data: rotatedData as Data, mimeType: "image/jpeg") == CGSize(width: 1000, height: 100))
        let thumbnail = try #require(ImageRenderer.downsampledImage(data: rotatedData as Data, maxPixelSize: 500))
        #expect(thumbnail.size == CGSize(width: 500, height: 50))
    }

    @Test func defaultOptimizationConfigEnablesThumbnailCache() {
        #expect(DetailImageConfig.optimizationMode == .enabled(
            maxThumbnailBytes: 300 * 1024,
            loggingEnabled: false
        ))
    }

    @Test func optimizedInlineLoadCachesOriginalAndBoundedThumbnailForPreviewReuse() async throws {
        let url = try #require(URL(string: "https://images.example.com/photo.jpg"))
        let sourceData = try Self.makeNoisyJPEGData(width: 1200, height: 900, quality: 0.95)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/jpeg", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 80 * 1024, loggingEnabled: true)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 360)
        let previewImage = await Self.loadPreviewImage(loader: loader, url: url)
        let requestCount = protocolType.totalRequestCount()
        let thumbnailByteSize = loader.detailImageCacheByteSize()

        #expect(inlineImage != nil)
        #expect(previewImage != nil)
        #expect(requestCount == 1)
        #expect(thumbnailByteSize > 0)
        #expect(thumbnailByteSize <= 80 * 1024)
        #expect(thumbnailByteSize < sourceData.count)
        #expect(max(inlineImage?.size.width ?? 0, inlineImage?.size.height ?? 0) <= 360)
    }

    @Test func disabledOptimizationKeepsSharedOriginalCacheWithoutThumbnailCache() async throws {
        let url = try #require(URL(string: "https://images.example.com/plain.jpg"))
        let sourceData = try Self.makeNoisyJPEGData(width: 640, height: 480, quality: 0.9)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/jpeg", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: { .disabled }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 320)
        let payload = try await Self.loadOriginalImagePayload(loader: loader, url: url)

        #expect(inlineImage != nil)
        #expect(payload.data == sourceData)
        #expect(protocolType.totalRequestCount() == 1)
        #expect(loader.detailImageCacheByteSize() == 0)
    }

    @Test func optimizedInlineLoadDoesNotCacheThumbnailWhenByteLimitCannotBeMet() async throws {
        let url = try #require(URL(string: "https://images.example.com/tiny-limit.jpg"))
        let sourceData = try Self.makeNoisyJPEGData(width: 900, height: 700, quality: 0.95)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/jpeg", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 256, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 900)

        #expect(inlineImage != nil)
        #expect(loader.detailImageCacheByteSize() == 0)
    }

    @Test func originalImagePayloadPreservesNetworkDataAndSuggestsExtensionFromURL() async throws {
        let url = try #require(URL(string: "https://images.example.com/photo.webp?token=abc"))
        let sourceData = try Self.makeNoisyJPEGData(width: 80, height: 60, quality: 0.85)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/webp", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(session: session, cacheDirectory: cacheDirectory)

        let payload = try await Self.loadOriginalImagePayload(loader: loader, url: url)

        #expect(payload.data == sourceData)
        #expect(payload.mimeType == "image/webp")
        #expect(payload.suggestedFileExtension == "webp")
        #expect(protocolType.totalRequestCount() == 1)
    }

    @Test func suggestedFileExtensionUsesMimeTypeWhenURLHasNoExtension() throws {
        let url = try #require(URL(string: "https://images.example.com/download?id=1"))

        #expect(DetailImageLoader.suggestedFileExtension(for: url, mimeType: "image/png") == "png")
        #expect(DetailImageLoader.suggestedFileExtension(for: url, mimeType: "image/jpeg; charset=binary") == "jpg")
    }

    @Test func originalImagePayloadFailsForInvalidImageDataInsteadOfReturningFallback() async throws {
        let url = try #require(URL(string: "https://images.example.com/broken.gif"))
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: Data("<html>not an image</html>".utf8), mimeType: "text/html", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(session: session, cacheDirectory: cacheDirectory)

        await #expect(throws: DetailOriginalFileError.unavailable) {
            try await Self.loadOriginalImagePayload(loader: loader, url: url)
        }
    }

    @Test func inlineLoadRendersToolValueCardSVG() async throws {
        let url = try #require(URL(string: "https://tool.5588.la/share/vps/9e8336414982cada098a032db6639651.svg"))
        let sourceData = Self.makeToolValueCardSVGData()
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect((inlineImage?.size.width ?? 0) > 100)
        #expect((inlineImage?.size.height ?? 0) > 100)
        #expect((inlineImage?.size.height ?? 0) > (inlineImage?.size.width ?? 0) * 0.85)
    }

    @Test func inlineLoadRendersCheckPlaceReportSVGWithFontRelativeUnitsWithoutThumbnailCache() async throws {
        let url = try #require(URL(string: "https://report.check.place/ip/NPR7IUKQC.svg"))
        let sourceData = Self.makeCheckPlaceReportSVGData()
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect(loader.detailImageCacheByteSize() == 0)
        #expect((inlineImage?.size.width ?? 0) > 100)
        #expect((inlineImage?.size.height ?? 0) > 100)
    }

    @Test func inlineLoadRendersReportLikeSVGWithoutThumbnailCacheRegardlessPath() async throws {
        let url = try #require(URL(string: "https://report.check.place/net/31G5DHSHP.svg"))
        let sourceData = Self.makeCheckPlaceReportSVGData(width: "82ch", height: "42em")
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect(loader.detailImageCacheByteSize() == 0)
        #expect((inlineImage?.size.width ?? 0) > 300)
        #expect((inlineImage?.size.height ?? 0) > 300)
    }

    @Test func inlineLoadRendersNeonFXSVGWithRGBAColors() async throws {
        let url = try #require(URL(string: "https://neonfx.jsnav.de/openapi/image?compact=1"))
        let sourceData = Self.makeNeonFXSVGData()
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect((inlineImage?.size.width ?? 0) > 500)
        #expect((inlineImage?.size.height ?? 0) > 100)
        #expect(Self.distinctSampledPixelCount(in: try #require(inlineImage)) > 8)
    }

    @Test func optimizedInlineLoadRefreshesNoExtensionSVGEndpointWhenOldThumbnailCacheExists() async throws {
        let url = try #require(URL(string: "https://neonfx.jsnav.de/openapi/image?compact=1"))
        let sourceData = Self.makeNeonFXSVGData()
        let staleThumbnailData = try Self.makeNoisyJPEGData(width: 80, height: 50, quality: 0.8)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        try Self.writeCachedThumbnail(staleThumbnailData, for: url, in: cacheDirectory)

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect(protocolType.totalRequestCount() == 1)
        #expect((inlineImage?.size.width ?? 0) > 500)
        #expect((inlineImage?.size.height ?? 0) > 100)
        #expect(Self.distinctSampledPixelCount(in: try #require(inlineImage)) > 8)
    }

    @Test func optimizedInlineLoadRefreshesReportSVGWhenOldThumbnailCacheExists() async throws {
        let url = try #require(URL(string: "https://report.check.place/net/31G5DHSHP.svg"))
        let sourceData = Self.makeCheckPlaceReportSVGData(width: "82ch", height: "42em")
        let staleThumbnailData = try Self.makeNoisyJPEGData(width: 80, height: 50, quality: 0.8)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        try Self.writeCachedThumbnail(staleThumbnailData, for: url, in: cacheDirectory)

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let inlineImage = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 600)

        #expect(protocolType.totalRequestCount() == 1)
        #expect(loader.detailImageCacheByteSize() == 0)
        #expect((inlineImage?.size.width ?? 0) > 300)
        #expect((inlineImage?.size.height ?? 0) > 300)
    }

    @Test func inlineLoadRendersTCPQualityReportSVGWithScopedCSSAndClearsLegacyThumbnail() async throws {
        let url = try #require(URL(string: "https://tcpquality.org/r/d3c7d25000cc40b4d3a220a7f9ba32ab/svg/ipv4.svg"))
        let sourceData = Self.makeTCPQualityReportSVGData()
        let staleThumbnailData = try Self.makeNoisyJPEGData(width: 80, height: 50, quality: 0.8)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        try Self.writeCachedThumbnail(staleThumbnailData, for: url, in: cacheDirectory)

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/svg+xml", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 300 * 1024, loggingEnabled: false)
            }
        )

        let result: DetailInlineImageResult = await withCheckedContinuation { continuation in
            loader.loadImageForInlineResult(url, maxPixelWidth: 600, displayScale: 1) {
                continuation.resume(returning: $0)
            }
        }
        let image = try #require(result.image)

        #expect(result.resolvedKind == .report)
        #expect(loader.detailImageCacheByteSize() == 0)
        #expect(image.size == CGSize(width: 824, height: 220))

        // 验证进度条与表头颜色正确生效，而不是因后代选择器失效而退化成纯黑。
        let goodBar = try #require(Self.sampledRGB(in: image, xRatio: 40.0 / 824.0, yRatio: 82.0 / 220.0))
        let warnBar = try #require(Self.sampledRGB(in: image, xRatio: 90.0 / 824.0, yRatio: 82.0 / 220.0))
        let badBar = try #require(Self.sampledRGB(in: image, xRatio: 160.0 / 824.0, yRatio: 82.0 / 220.0))
        let headerRow = try #require(Self.sampledRGB(in: image, xRatio: 400.0 / 824.0, yRatio: 118.0 / 220.0))
        #expect(goodBar.g > 180 && goodBar.g > goodBar.r + 40)
        #expect(warnBar.r > 200 && warnBar.g > 170)
        #expect(badBar.r > 200 && badBar.r > badBar.g + 40)
        #expect(headerRow.b > 50 && headerRow.b > headerRow.r + 15)
        // 标题与正文应渲染出亮色文字像素，而非深底黑字。
        #expect(Self.hasBrightPixel(in: image, rectRatio: CGRect(x: 0.02, y: 0.05, width: 0.30, height: 0.20)))
    }

    @Test func clearsDetailThumbnailDiskAndMemoryCaches() async throws {
        let url = try #require(URL(string: "https://images.example.com/clear.jpg"))
        let sourceData = try Self.makeNoisyJPEGData(width: 900, height: 700, quality: 0.9)
        let cacheDirectory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let protocolType = DetailImageURLProtocol.self
        protocolType.reset()
        protocolType.stub(data: sourceData, mimeType: "image/jpeg", for: url)
        let session = URLSession(configuration: Self.urlSessionConfiguration(protocolType: protocolType))
        let loader = DetailImageLoader(
            session: session,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: {
                .enabled(maxThumbnailBytes: 80 * 1024, loggingEnabled: false)
            }
        )

        _ = await Self.loadInlineImage(loader: loader, url: url, maxPixelWidth: 320)
        #expect(loader.detailImageCacheByteSize() > 0)

        try loader.clearDetailImageCache()
        let payload = try await Self.loadOriginalImagePayload(loader: loader, url: url)

        #expect(loader.detailImageCacheByteSize() == 0)
        #expect(payload.data == sourceData)
        #expect(protocolType.totalRequestCount() == 1)
    }

    private static func loadInlineImage(
        loader: DetailImageLoader,
        url: URL,
        maxPixelWidth: CGFloat
    ) async -> UIImage? {
        await withCheckedContinuation { continuation in
            loader.loadImageForInline(
                url,
                maxPixelWidth: maxPixelWidth,
                displayScale: 1
            ) { image in
                continuation.resume(returning: image)
            }
        }
    }

    private static func loadPreviewImage(loader: DetailImageLoader, url: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            loader.loadImageForPreview(url) { image in
                continuation.resume(returning: image)
            }
        }
    }

    private static func loadOriginalImagePayload(
        loader: DetailImageLoader,
        url: URL
    ) async throws -> DetailOriginalFilePayload {
        try await withCheckedThrowingContinuation { continuation in
            loader.loadOriginalImagePayload(for: url) { result in
                continuation.resume(with: result)
            }
        }
    }

    private static func urlSessionConfiguration(protocolType: URLProtocol.Type) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolType]
        return configuration
    }

    private static func measurePeakFootprint<T>(_ body: () async -> T) async -> (T, Int) {
        let sampler = FootprintSampler()
        let value = await body()
        return (value, sampler.stop())
    }

    private static func makeTemporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DetailImageLoaderTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func writeCachedThumbnail(_ data: Data, for url: URL, in cacheDirectory: URL) throws {
        let key = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let thumbnailURL = cacheDirectory
            .appendingPathComponent("thumbnails", isDirectory: true)
            .appendingPathComponent("\(key).jpg", isDirectory: false)
        try FileManager.default.createDirectory(
            at: thumbnailURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: thumbnailURL, options: [.atomic])
    }

    private static func distinctSampledPixelCount(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return 0 }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var colors = Set<UInt32>()
        let xStride = max(width / 12, 1)
        let yStride = max(height / 12, 1)
        for y in stride(from: 0, to: height, by: yStride) {
            for x in stride(from: 0, to: width, by: xStride) {
                let index = y * bytesPerRow + x * bytesPerPixel
                let red = UInt32(pixels[index])
                let green = UInt32(pixels[index + 1])
                let blue = UInt32(pixels[index + 2])
                let alpha = UInt32(pixels[index + 3])
                colors.insert(red << 24 | green << 16 | blue << 8 | alpha)
            }
        }
        return colors.count
    }

    private static func sampledRGB(in image: UIImage, xRatio: CGFloat, yRatio: CGFloat) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let x = min(max(Int((CGFloat(width) * xRatio).rounded()), 0), width - 1)
        let y = min(max(Int((CGFloat(height) * yRatio).rounded()), 0), height - 1)
        let index = y * bytesPerRow + x * 4
        return (pixels[index], pixels[index + 1], pixels[index + 2])
    }

    private static func hasBrightPixel(in image: UIImage, rectRatio: CGRect) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return false }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let minX = min(max(Int(CGFloat(width) * rectRatio.minX), 0), width - 1)
        let maxX = min(max(Int(CGFloat(width) * rectRatio.maxX), minX + 1), width)
        let minY = min(max(Int(CGFloat(height) * rectRatio.minY), 0), height - 1)
        let maxY = min(max(Int(CGFloat(height) * rectRatio.maxY), minY + 1), height)
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let index = y * bytesPerRow + x * 4
                if pixels[index] >= 180 && pixels[index + 1] >= 180 && pixels[index + 2] >= 180 {
                    return true
                }
            }
        }
        return false
    }

    private static func makeTCPQualityReportSVGData() -> Data {
        Data("""
        <svg xmlns="http://www.w3.org/2000/svg" class="report-vector tq-vector" width="824" height="220" viewBox="0 0 824 220" role="img" aria-label="IPv4 回程">
        <title>IPv4 回程</title>
        <style>
        @font-face{font-family:"TcpQuality Inter";src:url("data:font/woff2;base64,AAAA;BBBB:CCCC") format("woff2");font-weight:400 750}
        .tq-vector text{font:14px "TcpQuality Inter",system-ui,sans-serif;fill:#e6edf1;font-variant-numeric:tabular-nums}
        .tq-vector .heading{font-size:24px;font-weight:720}
        .tq-vector .label{font-weight:650;fill:#a9ddd7}
        .tq-vector .credit,.tq-vector .muted{fill:#a7bbca}
        .tq-vector .good{fill:#8ce0ac}.tq-vector .warn{fill:#f3cb83}.tq-vector .bad{fill:#ffa3a2}
        .tq-vector .goodfill{fill:#8ce0ac}.tq-vector .warnfill{fill:#f3cb83}.tq-vector .badfill{fill:#ffa3a2}
        .tq-vector .header{fill:#223443}.tq-vector .stripe{fill:#192734}.tq-vector .track{fill:#455768}
        </style>
        <rect width="824" height="220" rx="10" fill="#131e2a"/>
        <rect x="18" y="78" width="195" height="8" class="track"/>
        <rect x="18" y="78" width="195" height="8" class="badfill"/>
        <rect x="18" y="78" width="109" height="8" class="warnfill"/>
        <rect x="18" y="78" width="61" height="8" class="goodfill"/>
        <rect x="18" y="107" width="788" height="25" class="header"/>
        <rect x="18" y="157" width="788" height="25" class="stripe"/>
        <text x="18" y="40" class="heading" text-anchor="start">IPv4 回程</text>
        <text x="806" y="30" class="credit" text-anchor="end">测试节点</text>
        <text x="224" y="124" class="label" text-anchor="middle">电信</text>
        <text x="464" y="124" class="label" text-anchor="middle">联通</text>
        <text x="704" y="124" class="label" text-anchor="middle">移动</text>
        <text x="28" y="149" class="label" text-anchor="start">河北</text>
        <text x="186" y="149" class="" text-anchor="end"><title>he-ct-v4.ibsgss.uk 219.148.62.1</title>163</text>
        <text x="260" y="149" class="good" text-anchor="end">141 ms</text>
        <text x="316" y="149" class="bad" text-anchor="end">66%</text>
        </svg>
        """.utf8)
    }

    private static func makeNoisyJPEGData(width: Int, height: Int, quality: CGFloat) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let index = (y * width + x) * 4
                bytes[index] = UInt8((x * 13 + y * 7) % 256)
                bytes[index + 1] = UInt8((x * 5 + y * 17) % 256)
                bytes[index + 2] = UInt8((x * 23 + y * 3) % 256)
                bytes[index + 3] = 255
            }
        }

        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let cgImage = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ))
        let image = UIImage(cgImage: cgImage)
        return try #require(image.jpegData(compressionQuality: quality))
    }

    private static func makeToolValueCardSVGData() -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="600" height="810" viewBox="0 0 600 810">
          <defs>
            <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
              <stop offset="0%" stop-color="#fdf2f8"/>
              <stop offset="100%" stop-color="#eef2ff"/>
            </linearGradient>
            <linearGradient id="divider" x1="0" y1="0" x2="1" y2="0">
              <stop offset="0%" stop-color="#f43f5e"/>
              <stop offset="100%" stop-color="#f97316"/>
            </linearGradient>
          </defs>
          <rect width="600" height="810" rx="28" fill="url(#bg)"/>
          <rect x="40" y="40" width="520" height="480" rx="22" fill="#ffffff" stroke="#e2e8f0"/>
          <rect x="240" y="80" width="120" height="120" rx="24" fill="#34d399"/>
          <text x="300" y="155" text-anchor="middle" font-size="48" fill="#ffffff" font-family="sans-serif">CNY </text>
          <text x="300" y="230" text-anchor="middle" font-size="22" fill="#3b0a2a" font-family="sans-serif">剩余价值</text>
          <rect x="380" y="208" width="106" height="26" rx="8" fill="#38bdf8" fill-opacity="0.24" stroke="#38bdf8" stroke-opacity="0.9"/><text x="433" y="226" text-anchor="middle" font-size="13" font-weight="700" fill="#38bdf8" font-family="sans-serif">折扣-51.6</text>
          <text x="300" y="300" text-anchor="middle" font-size="48" fill="#16a34a" font-weight="700" font-family="sans-serif">CNY 292.5</text>
          <rect x="120" y="318" width="360" height="8" rx="4" fill="url(#divider)"/>
          <text x="80" y="364" font-size="13" fill="#94a3b8" font-family="sans-serif">品名</text>
          <text x="520" y="364" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">搬瓦工CN2 GIA-E</text>
          <text x="80" y="392" font-size="13" fill="#94a3b8" font-family="sans-serif">配置</text>
          <text x="520" y="392" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">2C / 1G / 20G</text>
          <text x="80" y="420" font-size="13" fill="#94a3b8" font-family="sans-serif">流量/网络速率</text>
          <text x="520" y="420" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">1T 单 / 25G</text>
          <text x="80" y="448" font-size="13" fill="#94a3b8" font-family="sans-serif">付费周期</text>
          <text x="520" y="448" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">季度</text>
          <text x="80" y="476" font-size="13" fill="#94a3b8" font-family="sans-serif">续费金额</text>
          <text x="520" y="476" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">49.9 USD</text>
          <text x="80" y="504" font-size="13" fill="#94a3b8" font-family="sans-serif">备注</text>
          <text x="520" y="504" text-anchor="end" font-size="15" font-weight="600" fill="#3b0a2a" font-family="sans-serif">--</text>

          <rect x="40" y="540" width="520" height="220" rx="22" fill="#ffffff" stroke="#e2e8f0"/>
          <circle cx="90" cy="600" r="26" fill="#dbeafe"/>
          <text x="90" y="608" text-anchor="middle" font-size="18" fill="#2563eb" font-family="sans-serif">⏱</text>
          <text x="140" y="600" font-size="20" fill="#3b0a2a" font-family="sans-serif">剩余时间</text>
          <text x="140" y="630" font-size="14" fill="#94a3b8" font-family="sans-serif">到期于 2026-08-03</text>
          <text x="520" y="610" text-anchor="end" font-size="42" fill="#3b82f6" font-weight="700" font-family="sans-serif">92</text>
          <text x="520" y="640" text-anchor="end" font-size="14" fill="#94a3b8" font-family="sans-serif">天</text>
          <rect x="80" y="678" width="440" height="20" rx="10" fill="#e2e8f0"/>
          <rect x="80" y="678" width="{440 * 1}" height="20" rx="10" fill="#7dd3fc"/>
          <text x="80" y="730" font-size="14" fill="#94a3b8" font-family="sans-serif">2026-05-03</text>
          <text x="520" y="730" text-anchor="end" font-size="14" fill="#94a3b8" font-family="sans-serif">2026-08-03</text>
          <text x="300" y="790" text-anchor="middle" font-size="12" fill="#94a3b8" font-family="sans-serif">由 tool.5588.la 提供</text>
        </svg>
        """.utf8)
    }

    private static func makeCheckPlaceReportSVGData(width: String = "74ch", height: String = "47em") -> Data {
        Data("""
        <svg width="\(width)" height="\(height)" xmlns="http://www.w3.org/2000/svg" xml:space="preserve">
            <style>
                * {
                    font-family: SimHei, Consolas, DejaVu Sans Mono, SF Mono, monospace;
                    font-size: 14px;
                }
                tspan, text {
                    dominant-baseline: central;
                    white-space: pre;
                    fill: #bbbbbb;
                }
                .bg { stroke-width: "0.5px"; }
                .bold { font-weight: bold; }
                .fa2 { fill: #00bb00; }
                .ba2 { stroke: #00bb00; fill: #00bb00; }
            </style>
            <rect width="100%" height="100%" x="0" y="0" style="fill: #000000"/>
            <g class="bg">
                <rect x="11ch" y="38em" width="6ch" height="1em" class="ba2"/>
            </g>
            <text x="0ch" y="0.5em"><tspan>########################################################################</tspan></text>
            <text x="0ch" y="1.5em"><tspan>                      </tspan><tspan class="bold">IP质量体检报告：</tspan><tspan class="bold fa2">128.241.*.*</tspan></text>
            <text x="0ch" y="2.5em"><tspan>                   </tspan><tspan>https://github.com/xykt/IPQuality</tspan></text>
        </svg>
        """.utf8)
    }

    private static func makeNeonFXSVGData() -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="560" height="120" viewBox="0 0 560 120">
          <defs>
            <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
              <stop offset="0%" stop-color="#060712"/>
              <stop offset="100%" stop-color="#0a1236"/>
            </linearGradient>
            <pattern id="dots" width="18" height="18" patternUnits="userSpaceOnUse">
              <circle cx="1.2" cy="1.2" r="1.1" fill="rgba(255,255,255,0.06)"/>
            </pattern>
            <linearGradient id="area" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0%" stop-color="rgba(0,229,255,0.22)"/>
              <stop offset="100%" stop-color="rgba(0,229,255,0.00)"/>
            </linearGradient>
          </defs>
          <rect width="560" height="120" rx="18" fill="url(#bg)"/>
          <rect width="560" height="120" rx="18" fill="url(#dots)" opacity="0.95"/>
          <rect x="8" y="8" width="544" height="104" rx="14"
                fill="rgba(255,255,255,0.05)" stroke="rgba(255,255,255,0.10)"/>
          <text x="22" y="52" fill="rgba(255,255,255,0.95)"
                font-family="ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace"
                font-size="22" font-weight="800">USD/CNY 7.18</text>
          <path d="M 12 94 Q 120 88 240 108 T 548 100" fill="none"
                stroke="rgba(0,229,255,0.9)" stroke-width="2.2"/>
          <path d="M 12 116 L 12 94 Q 120 88 240 108 T 548 100 L 548 116 Z" fill="url(#area)"/>
        </svg>
        """.utf8)
    }
}

private final class DetailImageURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Stub: Sendable {
        let data: Data
        let mimeType: String
    }

    private static let lock = NSLock()
    private static var stubs: [String: Stub] = [:]
    private static var requestCounts: [String: Int] = [:]

    static func reset() {
        lock.lock()
        stubs.removeAll()
        requestCounts.removeAll()
        lock.unlock()
    }

    static func stub(data: Data, mimeType: String, for url: URL) {
        lock.lock()
        stubs[url.absoluteString] = Stub(data: data, mimeType: mimeType)
        lock.unlock()
    }

    static func totalRequestCount() -> Int {
        lock.lock()
        let count = requestCounts.values.reduce(0, +)
        lock.unlock()
        return count
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        Self.lock.lock()
        Self.requestCounts[url.absoluteString, default: 0] += 1
        let stub = Self.stubs[url.absoluteString]
        Self.lock.unlock()

        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        let response = URLResponse(
            url: url,
            mimeType: stub.mimeType,
            expectedContentLength: stub.data.count,
            textEncodingName: nil
        )
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// 后台每 0.5ms 采样进程 phys_footprint，返回相对起点的峰值增量。
private final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private let base: Int
    private var peak: Int
    private var running = true

    init() {
        base = Self.footprint()
        peak = base
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let value = Self.footprint()
                lock.withLock { peak = max(peak, value) }
                usleep(500)
            }
        }
    }

    func stop() -> Int {
        let value = Self.footprint()
        return lock.withLock {
            running = false
            return max(peak, value) - base
        }
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
