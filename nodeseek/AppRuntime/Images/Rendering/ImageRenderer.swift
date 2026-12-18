//
//  ImageRenderer.swift
//  nodeseek
//
//  Created by Codex on 2026/5/9.
//

import Foundation
import ImageIO
import UIKit

nonisolated enum ImageRenderer {
    private enum Limits {
        static let svgFallbackSize = CGSize(width: 320, height: 180)
    }

    static func image(
        data: Data,
        mimeType: String?,
        maxPixelSize: Int? = nil
    ) -> UIImage? {
        if shouldRenderSVG(data: data, mimeType: mimeType) {
            return renderSVGImage(data: data, maxPixelSize: maxPixelSize)
        }

        if let maxPixelSize, let image = downsampledImage(data: data, maxPixelSize: maxPixelSize) {
            return image
        }

        return UIImage(data: data)
    }

    static func limitedImage(data: Data, mimeType: String?, maxPixelSize: Int) -> UIImage? {
        if shouldRenderSVG(data: data, mimeType: mimeType) {
            return renderSVGImage(data: data, maxPixelSize: maxPixelSize)
        }
        return downsampledImage(data: data, maxPixelSize: maxPixelSize)
    }

    static func boundedImage(_ image: UIImage, maxPixelSize: Int) -> UIImage {
        // SVG 位图带 2～3 倍 scale，按像素比较；只比点数会把超限的位图原样留下。
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let maxSide = max(pixelSize.width, pixelSize.height)
        guard maxPixelSize > 0, maxSide > CGFloat(maxPixelSize) else { return image }
        let ratio = CGFloat(maxPixelSize) / maxSide
        let size = CGSize(width: max(1, (pixelSize.width * ratio).rounded()), height: max(1, (pixelSize.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func pixelSize(data: Data, mimeType: String?) -> CGSize? {
        if shouldRenderSVG(data: data, mimeType: mimeType) {
            return renderSVGImage(data: data)?.size
        }

        return rasterPixelSize(data: data)
    }

    static func rasterPixelSize(data: Data) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else {
            return nil
        }

        // 元数据尺寸与自动旋转后的缩略图方向保持一致。
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5 ... 8).contains(orientation) {
            return CGSize(width: CGFloat(height.doubleValue), height: CGFloat(width.doubleValue))
        }
        return CGSize(width: CGFloat(width.doubleValue), height: CGFloat(height.doubleValue))
    }

    static func downsampledImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard maxPixelSize > 0 else { return nil }

        // ImageIO 缩小大 WebP 时会先解出整张原图位图，改由 libwebp 在解码阶段缩放。
        if let image = WebPScaledDecoder.downsampledImage(data: data, maxPixelSize: maxPixelSize) {
            return image
        }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }

        // 在解码阶段直接生成目标尺寸缩略图，避免先把大图完整解码进内存再缩放。
        let downsampleOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions) else {
            return nil
        }

        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }

    static func shouldRenderSVG(data: Data, mimeType: String?) -> Bool {
        if mimeType?.lowercased().contains("svg") == true {
            return true
        }
        return SVGContentInspector.looksLikeSVG(data)
    }

    private static func renderSVGImage(data: Data, maxPixelSize: Int? = nil) -> UIImage? {
        SVGImageRenderer.image(
            from: data,
            fallbackSize: Limits.svgFallbackSize,
            maxPixelSide: maxPixelSize.map(CGFloat.init) ?? SVGImageRenderer.pixelLimit
        )
    }
}
