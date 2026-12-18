//
//  SVGImageRenderer.swift
//  nodeseek
//

import SwiftDraw
import UIKit

nonisolated enum SVGImageRenderer {
    static let pixelLimit: CGFloat = 2048

    #if DEBUG
    /// 测试用：每次绘制时回报是否在主线程和位图像素尺寸。其他测试遗留的后台头像绘制也会回调，按尺寸区分。
    nonisolated(unsafe) static var renderThreadObserver: ((_ isMainThread: Bool, _ pixelSize: CGSize) -> Void)?
    #endif

    static func image(from data: Data, size: CGSize, scale: CGFloat = 1) -> UIImage? {
        guard let svg = parse(data, fallbackSize: size) else { return nil }
        return rasterize(.svg(svg), size: size, scale: scale)
    }

    static func image(from data: Data, fallbackSize: CGSize, maxPixelSide: CGFloat) -> UIImage? {
        guard maxPixelSide.isFinite, maxPixelSide >= 1 else { return nil }
        let normalized = SVGImageNormalizer.normalizedData(from: data)
        let drawing: Drawing
        if let report = SVGTerminalReport(data: normalized) {
            drawing = .terminal(report)
        } else if let svg = parseNormalized(normalized, fallbackSize: fallbackSize) {
            drawing = .svg(svg)
        } else {
            return nil
        }

        // 报告里的小字需要放大查看，尽量保留 3 倍清晰度，限制按实际像素计算。
        let ratio = min(pixelLimit, maxPixelSide) / max(drawing.size.width, drawing.size.height)
        let shrink = min(1, ratio)
        let size = CGSize(width: drawing.size.width * shrink, height: drawing.size.height * shrink)
        return rasterize(drawing, size: size, scale: min(3, max(1, floor(ratio))))
    }

    private static func parse(_ data: Data, fallbackSize: CGSize) -> SVG? {
        parseNormalized(SVGImageNormalizer.normalizedData(from: data), fallbackSize: fallbackSize)
    }

    private static func parseNormalized(_ normalized: Data, fallbackSize: CGSize) -> SVG? {
        guard SVGRenderBudget.allows(normalized) else { return nil }
        if let svg = SVG(data: normalized) { return svg }

        // 无 viewBox 和固有尺寸的片段需要外部提供视口。
        guard let content = SVGContentInspector.inspect(data: normalized),
              content.metadata.viewBox == nil,
              content.metadata.width == nil || content.metadata.height == nil,
              let tag = content.text.range(of: content.metadata.openingTag) else { return nil }
        var text = content.text
        let position = text.index(tag.lowerBound, offsetBy: 4)
        var attributes = ""
        if content.metadata.width == nil { attributes += " width=\"\(fallbackSize.width)\"" }
        if content.metadata.height == nil { attributes += " height=\"\(fallbackSize.height)\"" }
        text.insert(contentsOf: attributes, at: position)
        return SVG(xml: text)
    }

    // 调用方在图片处理队列上执行。直接画进独立位图，避免工作线程创建 Core Animation 事务。
    private static func rasterize(_ drawing: Drawing, size: CGSize, scale: CGFloat) -> UIImage? {
        guard drawing.size.width.isFinite, drawing.size.height.isFinite, drawing.size.width > 0, drawing.size.height > 0,
              size.width > 0, size.height > 0, scale.isFinite, scale > 0 else { return nil }
        let width = max(1, (size.width * scale).rounded())
        let height = max(1, (size.height * scale).rounded())
        guard width <= pixelLimit, height <= pixelLimit,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }

        #if DEBUG
        renderThreadObserver?(Thread.isMainThread, CGSize(width: width, height: height))
        #endif
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        switch drawing {
        case .svg(let svg): context.draw(svg, in: rect)
        case .terminal(let report): report.draw(in: context, rect: rect)
        }
        guard let image = context.makeImage() else { return nil }
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }

    private enum Drawing {
        case svg(SVG)
        case terminal(SVGTerminalReport)

        var size: CGSize {
            switch self {
            case .svg(let svg): svg.size
            case .terminal(let report): report.background.size
            }
        }
    }
}
