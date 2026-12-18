//
//  DetailImageLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/4/28.
//

import Foundation
import UIKit

final class DetailImageLoader {
    // MARK: - Types

    private typealias OriginalDataCompletion = (DetailOriginalDataPayload) -> Void
    private typealias InlineImageCompletion = (DetailInlineImageResult) -> Void
    private typealias SVGImageCompletion = (UIImage?) -> Void

    private struct SVGRenderKey: Hashable {
        let data: Data
        let cacheGeneration: UInt64
    }

    // MARK: - Shared Instance

    static let shared = DetailImageLoader()

    // MARK: - Dependencies

    private let imageDataLoader: ImageDataLoader
    private let thumbnailLoader: DetailThumbnailLoader
    private let optimizationModeProvider: () -> DetailImageOptimizationMode

    // MARK: - State

    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.detailimage.state")
    private let inlineImageCache = DetailImageMemoryCache<DetailInlineImageCacheKey>(totalCostLimit: 32 * 1024 * 1024)
    // SVG 全尺寸位图最多保留一张。按原始字节取图，URL 不变但内容改动时仍会重新绘制。
    private let svgImageCache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.countLimit = 1
        return cache
    }()
    private var cacheGeneration: UInt64 = 0
    private var svgImageCallbacks: [SVGRenderKey: [SVGImageCompletion]] = [:]
    private var inlineImageCallbacks: [DetailInlineImageCacheKey: [InlineImageCompletion]] = [:]
    private var animatedAssets: [URL: DetailWeakAnimatedImageAsset] = [:]

    // MARK: - Initialization

    /// 使用默认缓存目录和全局图片 data loader。
    /// 详情图缓存目录（缩略图在其下的 thumbnails），磁盘清理也按这个目录工作。
    nonisolated static var defaultCacheDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("DetailImages", isDirectory: true)
    }

    convenience init() {
        self.init(
            imageDataLoader: .shared,
            cacheDirectory: Self.defaultCacheDirectory,
            optimizationModeProvider: { DetailImageConfig.optimizationMode }
        )
    }

    /// 测试或定制场景使用的初始化入口，可注入 URLSession 和缓存目录。
    convenience init(
        session: URLSession,
        cacheDirectory: URL,
        optimizationModeProvider: @escaping () -> DetailImageOptimizationMode = { DetailImageConfig.optimizationMode }
    ) {
        self.init(
            imageDataLoader: ImageDataLoader(
                session: session,
                diskCache: ImageDiskCache(directory: cacheDirectory.appendingPathComponent("originals", isDirectory: true))
            ),
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: optimizationModeProvider
        )
    }

    /// 指定原图 data loader、缓存目录和优化配置来源。
    init(
        imageDataLoader: ImageDataLoader,
        cacheDirectory: URL,
        optimizationModeProvider: @escaping () -> DetailImageOptimizationMode = { DetailImageConfig.optimizationMode }
    ) {
        self.imageDataLoader = imageDataLoader
        self.thumbnailLoader = DetailThumbnailLoader(cacheDirectory: cacheDirectory)
        self.optimizationModeProvider = optimizationModeProvider
    }

    // MARK: - Preview Loading

    /// 加载用于大图预览的 UIImage；解码失败时返回 fallback 图，避免预览链路拿到空结果。
    func loadImageForPreview(_ imageURL: URL, completion: @escaping (UIImage?) -> Void) {
        // 大图浏览器在主线程调用；磁盘命中时读原图和整图解码是同步的，统一放到后台。
        DispatchQueue.global(qos: .userInitiated).async {
            self.loadPreviewImage(imageURL, completion: completion)
        }
    }

    private func loadPreviewImage(_ imageURL: URL, completion: @escaping (UIImage?) -> Void) {
        loadOriginalDataPayload(for: imageURL) { [weak self] payload in
            guard let self else { return }
            // SVG 已画进位图，直接复用。UIImage(data:) 的位图输入仍在后台提前解码。
            let image = payload.renderedSVGImage ?? ImageRenderer.image(data: payload.data, mimeType: payload.mimeType)
                .map { $0.preparingForDisplay() ?? $0 }
            self.logOptimization(
                mode: self.optimizationModeProvider(),
                "preview load source=\(payload.source.rawValue) fallback=\(payload.isFallback) url=\(imageURL.absoluteString) bytes=\(payload.data.count) pixelSize=\(Self.string(from: payload.pixelSize))"
            )
            completion(image ?? DetailImageFallback.image)
        }
    }

    // MARK: - Original File Loading

    /// 加载原始图片 payload，用于保存、分享或写入临时文件；不可用时返回 `.unavailable`。
    func loadOriginalImagePayload(
        for imageURL: URL,
        completion: @escaping (Result<DetailOriginalFilePayload, DetailOriginalFileError>) -> Void
    ) {
        // 保存、分享在主线程发起，磁盘命中时会同步读取整张原图，放到后台。
        DispatchQueue.global(qos: .userInitiated).async {
            self.loadOriginalPayload(for: imageURL, completion: completion)
        }
    }

    private func loadOriginalPayload(
        for imageURL: URL,
        completion: @escaping (Result<DetailOriginalFilePayload, DetailOriginalFileError>) -> Void
    ) {
        loadOriginalDataPayload(for: imageURL) { payload in
            guard payload.isFallback == false else {
                completion(.failure(.unavailable))
                return
            }

            completion(.success(DetailOriginalFilePayload(
                data: payload.data,
                mimeType: payload.mimeType,
                suggestedFileExtension: Self.suggestedFileExtension(for: imageURL, mimeType: payload.mimeType)
            )))
        }
    }

    // MARK: - Inline Image Loading

    /// 加载正文 inline 展示图，只返回 UIImage；不关心 SVG report 等额外类型信息时使用。
    func loadImageForInline(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        allowsOptimization: Bool = true,
        completion: @escaping (UIImage?) -> Void
    ) {
        loadImageForInlineResult(
            imageURL,
            maxPixelWidth: maxPixelWidth,
            displayScale: displayScale,
            allowsOptimization: allowsOptimization
        ) { result in
            completion(result.image)
        }
    }

    /// 加载正文 inline 展示结果；优化开启时走 thumbnail，否则按原始 data downsample。
    func loadImageForInlineResult(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        allowsOptimization: Bool = true,
        completion: @escaping (DetailInlineImageResult) -> Void
    ) {
        // 磁盘命中也可能需要识别动画并生成首帧，统一放到后台处理。
        DispatchQueue.global(qos: .userInitiated).async {
            self.loadInlineResult(imageURL, maxPixelWidth: maxPixelWidth, displayScale: displayScale,
                                  allowsOptimization: allowsOptimization, completion: completion)
        }
    }

    private func loadInlineResult(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        allowsOptimization: Bool,
        completion: @escaping (DetailInlineImageResult) -> Void
    ) {
        let mode = optimizationModeProvider()
        if allowsOptimization,
           isOptimizableDetailImageURL(imageURL),
           case let .enabled(maxThumbnailBytes, _) = mode
        {
            thumbnailLoader.loadThumbnail(
                imageURL: imageURL,
                maxPixelWidth: maxPixelWidth,
                maxThumbnailBytes: maxThumbnailBytes,
                mode: mode,
                cachedOriginalData: { self.imageDataLoader.cachedData(for: $0) },
                loadOriginalDataPayload: { url, completion in
                    self.loadOriginalDataPayload(for: url, completion: completion)
                },
                animatedResult: { payload, pixels in
                    self.animatedInlineResult(payload, url: imageURL, maximumPixelSize: pixels)
                },
                completion: completion
            )
            return
        }

        loadInlineImageWithoutThumbnail(
            imageURL,
            maxPixelWidth: maxPixelWidth,
            displayScale: displayScale,
            completion: completion
        )
    }

    // MARK: - Cache Management

    /// 清理详情图的内存缓存和 thumbnail 磁盘缓存，不清理通用原图 data 缓存。
    func clearDetailImageCache() throws {
        stateQueue.sync {
            cacheGeneration &+= 1
            svgImageCache.removeAllObjects()
            inlineImageCache.removeAll()
            inlineImageCallbacks.removeAll()
            animatedAssets.removeAll()
        }
        try thumbnailLoader.clearCache()
    }

    /// 返回详情图 thumbnail 磁盘缓存大小，单位为 byte。
    func detailImageCacheByteSize() -> Int {
        thumbnailLoader.cacheByteSize()
    }

    // MARK: - Inline Pipeline

    private func loadInlineImageWithoutThumbnail(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        completion: @escaping InlineImageCompletion
    ) {
        let pixelWidth = max(1, Int(ceil(maxPixelWidth)))
        let imageScale = max(displayScale, 1)
        let cacheURL = ImageURLResolver.resolve(imageURL) ?? imageURL
        let key = DetailInlineImageCacheKey(
            url: cacheURL,
            maxPixelWidth: pixelWidth,
            displayScaleKey: Int((imageScale * 100).rounded())
        )

        if let cachedImage = stateQueue.sync(execute: { inlineImageCache[key] }) {
            logDiagnostics(
                "inline cache hit url=\(cacheURL.absoluteString) maxPixelWidth=\(pixelWidth) imageSize=\(Self.string(from: cachedImage.image?.size ?? .zero))"
            )
            completion(cachedImage)
            return
        }

        let shouldStartLoad = stateQueue.sync { () -> Bool in
            DetailImageCallbackQueue.enqueue(completion, for: key, in: &inlineImageCallbacks)
        }
        guard shouldStartLoad else { return }

        logDiagnostics(
            "inline load start url=\(imageURL.absoluteString) resolved=\(cacheURL.absoluteString) maxPixelWidth=\(pixelWidth) displayScale=\(Self.numberString(imageScale))"
        )
        loadOriginalDataPayload(for: imageURL) { [weak self] payload in
            guard let self else { return }
            if let result = self.animatedInlineResult(payload, url: cacheURL, maximumPixelSize: pixelWidth) {
                let callbacks = self.stateQueue.sync {
                    DetailImageCallbackQueue.take(for: key, from: &self.inlineImageCallbacks)
                }
                callbacks.forEach { $0(result) }
                return
            }
            let image = payload.renderedSVGImage.map { ImageRenderer.boundedImage($0, maxPixelSize: pixelWidth) } ?? ImageRenderer.downsampledImage(
                data: payload.data,
                maxPixelSize: pixelWidth
            ) ?? ImageRenderer.image(data: payload.data, mimeType: payload.mimeType, maxPixelSize: pixelWidth)
            let failed = payload.isFallback || image == nil
            let result = DetailInlineImageResult(
                image: image,
                resolvedKind: DetailImagePayloadFactory.resolvedKind(from: payload.data, mimeType: payload.mimeType),
                originalSize: failed ? nil : payload.pixelSize,
                isFallback: failed
            )
            self.logDiagnostics(
                "inline load payload url=\(imageURL.absoluteString) fallback=\(payload.isFallback) payloadImageSize=\(Self.string(from: payload.pixelSize)) finalImageSize=\(Self.string(from: image?.size ?? .zero))"
            )
            let callbacks = self.stateQueue.sync {
                if !failed {
                    self.inlineImageCache[key] = result
                }
                return DetailImageCallbackQueue.take(for: key, from: &self.inlineImageCallbacks)
            }
            callbacks.forEach { $0(result) }
        }
    }

    // MARK: - Payload Loading

    private func animatedInlineResult(
        _ payload: DetailOriginalDataPayload, url: URL, maximumPixelSize: Int
    ) -> DetailInlineImageResult? {
        guard !payload.isFallback, DetailWebPAnimation.isAnimated(payload.data) else { return nil }
        let key = ImageURLResolver.resolve(url) ?? url
        let asset = stateQueue.sync {
            if let asset = animatedAssets[key]?.value { return asset }
            animatedAssets = animatedAssets.filter { $0.value.value != nil }
            let asset = DetailAnimatedImageAsset(data: payload.data)
            animatedAssets[key] = DetailWeakAnimatedImageAsset(asset)
            return asset
        }
        let image = ImageRenderer.downsampledImage(
            data: payload.data, maxPixelSize: min(maximumPixelSize, DetailWebPAnimation.maximumPixelSize)
        ) ?? DetailImageFallback.image
        return DetailInlineImageResult(image: image, resolvedKind: nil,
                                       originalSize: payload.pixelSize, animationAsset: asset)
    }

    private func loadOriginalDataPayload(for imageURL: URL, completion: @escaping OriginalDataCompletion) {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else {
            AppLog.error(.image, "attachment URL 非法，使用兜底图 url=\(imageURL.absoluteString)")
            completion(DetailImageFallback.originalDataPayload(source: .network))
            return
        }

        let generation = stateQueue.sync { cacheGeneration }
        imageDataLoader.loadData(for: imageURL) { [self] result in
            switch result {
            case .success(let dataPayload):
                let complete: SVGImageCompletion = { image in
                    completion(DetailImagePayloadFactory.originalDataPayload(
                        resolvedURL: dataPayload.resolvedURL,
                        data: dataPayload.data,
                        mimeType: dataPayload.mimeType,
                        source: DetailImagePayloadFactory.loadSource(from: dataPayload.source),
                        renderedSVGImage: image
                    ))
                }
                if ImageRenderer.shouldRenderSVG(data: dataPayload.data, mimeType: dataPayload.mimeType) {
                    loadRenderedSVG(dataPayload, generation: generation, completion: complete)
                } else {
                    complete(nil)
                }
            case .failure:
                AppLog.error(.image, "attachment 下载失败，使用兜底图 url=\(resolvedURL.absoluteString)")
                completion(DetailImageFallback.originalDataPayload(source: .network))
            }
        }
    }

    private func loadRenderedSVG(_ payload: ImageDataPayload, generation: UInt64, completion: @escaping SVGImageCompletion) {
        let cacheKey = payload.data as NSData
        let key = SVGRenderKey(data: payload.data, cacheGeneration: generation)
        let (cachedImage, shouldRender): (UIImage?, Bool) = stateQueue.sync {
            if let image = svgImageCache.object(forKey: cacheKey) { return (image, false) }
            return (nil, DetailImageCallbackQueue.enqueue(completion, for: key, in: &svgImageCallbacks))
        }
        if let cachedImage {
            completion(cachedImage)
            return
        }
        guard shouldRender else { return }

        let image = ImageRenderer.image(data: payload.data, mimeType: payload.mimeType)
        let callbacks = stateQueue.sync {
            if let image, generation == cacheGeneration { svgImageCache.setObject(image, forKey: cacheKey) }
            return DetailImageCallbackQueue.take(for: key, from: &svgImageCallbacks)
        }
        callbacks.forEach { $0(image) }
    }

    // MARK: - Rules

    private func isOptimizableDetailImageURL(_ url: URL) -> Bool {
        if StickerImageRules.isStickerURL(url) {
            return false
        }

        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "webm":
            return false
        default:
            return true
        }
    }

    // MARK: - File Metadata

    /// 根据 URL 扩展名或 MIME 推断原图保存时使用的文件扩展名。
    static func suggestedFileExtension(for imageURL: URL, mimeType: String?) -> String {
        DetailImageFileExtension.suggested(for: imageURL, mimeType: mimeType)
    }

    // MARK: - Logging

    private func logDiagnostics(_ message: String) {
        guard NodeSeekDebugConfig.enableDetailRenderDiagnostics else { return }
        AppLog.info(.image, message)
    }

    private func logOptimization(mode: DetailImageOptimizationMode, _ message: String) {
        guard case let .enabled(_, loggingEnabled) = mode, loggingEnabled else { return }
        AppLog.info(.image, message)
    }

    // MARK: - Formatting

    private static func string(from size: CGSize) -> String {
        "\(numberString(size.width))x\(numberString(size.height))"
    }

    private static func numberString(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
}
