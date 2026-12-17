//
//  SVGImageRenderer.swift
//  nodeseek
//
//  Created by Codex on 2026/5/6.
//

import SVGKit
import UIKit

enum SVGImageRenderer {
    enum RenderError: LocalizedError {
        case unsupportedData

        var errorDescription: String? {
            switch self {
            case .unsupportedData:
                return "SVG/位图数据均无法解析"
            }
        }
    }

    #if DEBUG
    static var renderThreadObserver: ((Bool) -> Void)?
    /// 报告建图层并绘制这一步所在线程（参数为是否主线程）。
    static var layerRenderThreadObserver: ((Bool) -> Void)?
    #endif

    static func image(from data: Data, size: CGSize) -> UIImage? {
        let svgImage = withSVGImage(from: data) { svgImage in
            svgImage.size = size
            return svgImage
        }
        return svgImage.flatMap(rasterizeOnMainThread)
    }

    static func image(from data: Data, fallbackSize: CGSize, maxPixelSide: CGFloat) -> UIImage? {
        let svgImage = withSVGImage(from: data) { svgImage in
            let sourceSize = svgImage.hasSize() ? svgImage.size : fallbackSize
            svgImage.size = normalizedSize(sourceSize, fallbackSize: fallbackSize, maxPixelSide: maxPixelSide)
            return svgImage
        }
        return svgImage.flatMap(rasterizeOnMainThread)
    }

    static func imageSize(from data: Data, fallbackSize: CGSize, maxPixelSide: CGFloat) -> CGSize? {
        withSVGImage(from: data) { svgImage in
            let sourceSize = svgImage.hasSize() ? svgImage.size : fallbackSize
            return normalizedSize(sourceSize, fallbackSize: fallbackSize, maxPixelSide: maxPixelSide)
        }
    }

    static func renderAsync(data: Data, targetSize: CGSize) async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let image = image(from: data, size: targetSize) else {
                    continuation.resume(throwing: RenderError.unsupportedData)
                    return
                }
                continuation.resume(returning: image)
            }
        }
    }

    private static func withSVGImage<Result>(
        from data: Data,
        _ body: @escaping (SVGKImage) -> Result?
    ) -> Result? {
        // 解析留在后台，避免列表快速滑动时占用主线程；绘制见 rasterizeOnMainThread。
        // SVGKit 内部状态不保证并发安全，所以解析统一放到串行队列。
        renderQueue.sync {
            #if DEBUG
            renderThreadObserver?(Thread.isMainThread)
            #endif
            guard let svgImage = SVGKImage(data: SVGImageNormalizer.normalizedData(from: data)) else {
                return nil
            }
            return body(svgImage)
        }
    }

    private static let renderQueue = DispatchQueue(label: "com.nodeseek.app.svgkit.render", qos: .userInitiated)

    /// 解析和设尺寸只生成 DOM，可以留在后台；绘制时 SVGKit 才建 CALayer 树。
    /// 在工作线程建图层会留下未提交的 Core Animation 事务，线程退出时被自动提交，
    /// 可能把主线程待布局的键盘窗口拉到后台布局而闪退，所以绘制和释放图层树都放回主线程。
    /// 必须在离开 renderQueue 后再切主线程：主线程也可能正在等 renderQueue。
    private static func rasterizeOnMainThread(_ svgImage: SVGKImage) -> UIImage? {
        let draw = { rasterize(svgImage) }
        return Thread.isMainThread ? draw() : DispatchQueue.main.sync(execute: draw)
    }

    /// 不用 `svgImage.uiImage`：SVGKit 导出时会读取 `UIScreen.main.scale`，后台调用会触发主线程检查警告。
    /// 这里自己创建画布，倍率取系统推荐格式，绘制逻辑与 SVGKit 导出一致。
    private static func rasterize(_ svgImage: SVGKImage) -> UIImage? {
        guard svgImage.hasSize() else { return nil }
        let size = svgImage.size
        guard size.width > 0, size.height > 0 else { return nil }

        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        // 广色域屏幕默认画成 16 位 P3，上屏时还要在主线程转换；头像是纯色块，标准 sRGB 足够。
        format.preferredRange = .standard
        #if DEBUG
        layerRenderThreadObserver?(Thread.isMainThread)
        #endif
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            svgImage.render(
                to: context.cgContext,
                antiAliased: true,
                curveFlatnessFactor: 1.0,
                interpolationQuality: .default,
                flipYaxis: false
            )
        }
        // 重设尺寸会让 SVGKit 丢弃缓存的图层树，让图层在当前（主）线程释放。
        svgImage.size = size
        return image
    }

    private static func normalizedSize(
        _ size: CGSize,
        fallbackSize: CGSize,
        maxPixelSide: CGFloat
    ) -> CGSize {
        let sourceWidth = size.width.isFinite && size.width > 0 ? size.width : fallbackSize.width
        let sourceHeight = size.height.isFinite && size.height > 0 ? size.height : fallbackSize.height

        guard max(sourceWidth, sourceHeight) > maxPixelSide else {
            return CGSize(width: sourceWidth, height: sourceHeight)
        }

        let scale = maxPixelSide / max(sourceWidth, sourceHeight)
        return CGSize(width: sourceWidth * scale, height: sourceHeight * scale)
    }
}
