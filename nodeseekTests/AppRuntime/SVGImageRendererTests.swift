//
//  SVGImageRendererTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/4/27.
//

import UIKit
import XCTest
@testable import nodeseek

final class SVGImageRendererTests: XCTestCase {

    private let avatarRenderSize = CGSize(width: 56, height: 56)
    private let svgData = SVGRendererFixtures.avatarLike

    func testRenderingStaysOffMainThreadWhenRequestedFromBackgroundQueue() {
        let expectation = expectation(description: "后台请求完成")
        var observedMainThread = false

        SVGImageRenderer.renderThreadObserver = { isMainThread, _ in observedMainThread = isMainThread }
        defer { SVGImageRenderer.renderThreadObserver = nil }

        DispatchQueue.global(qos: .userInitiated).async { [svgData, avatarRenderSize] in
            let image = SVGImageRenderer.image(from: svgData, size: avatarRenderSize)
            XCTAssertNotNil(image)
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 3)
        XCTAssertFalse(observedMainThread)
    }

    // 主线程忙于滚动时，头像和帖子图片都必须能独立完成绘制。
    @MainActor
    func testBackgroundRenderingDoesNotWaitForMainQueue() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "baseline-check-place-svg", withExtension: "txt"))
        let report = try Data(contentsOf: url)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [svgData, avatarRenderSize] in
            defer { finished.signal() }
            XCTAssertNotNil(SVGImageRenderer.image(from: svgData, size: avatarRenderSize))
            XCTAssertNotNil(SVGImageRenderer.image(from: report, fallbackSize: avatarRenderSize, maxPixelSide: 2048))
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    }

    /// 正文和缩略图复用的 SVG 位图带 2～3 倍 scale，按像素上限缩小时不能拿点数比较。
    func testBoundedImageLimitsPhysicalPixelsOfScaledImage() throws {
        let image = try XCTUnwrap(SVGImageRenderer.image(from: svgData, fallbackSize: avatarRenderSize, maxPixelSide: 2048))
        XCTAssertGreaterThanOrEqual(image.scale, 2)
        let cgImage = try XCTUnwrap(image.cgImage)
        let limit = max(cgImage.width, cgImage.height) / 2
        let bounded = try XCTUnwrap(ImageRenderer.boundedImage(image, maxPixelSize: limit).cgImage)
        XCTAssertEqual(max(bounded.width, bounded.height), limit)
    }

    /// 1800×1 的分割线缩到 600 像素时短边不能四舍五入成 0。
    func testBoundedImageKeepsAtLeastOnePixelOnShortSide() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let line = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 1), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1))
        }
        let bounded = try XCTUnwrap(ImageRenderer.boundedImage(line, maxPixelSize: 600).cgImage)
        XCTAssertEqual(bounded.width, 600)
        XCTAssertEqual(bounded.height, 1)
    }

    func testPostImageLimitIsInPhysicalPixels() throws {
        let image = try XCTUnwrap(SVGImageRenderer.image(from: svgData, fallbackSize: avatarRenderSize, maxPixelSide: 120))
        XCTAssertEqual(image.cgImage?.width, 120)
        XCTAssertEqual(image.cgImage?.height, 120)
    }

    func testFullCheckPlaceReportWithXMLCommentsInStyleBlock() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "baseline-check-place-svg", withExtension: "txt"))
        let data = try Data(contentsOf: url)
        let report = try XCTUnwrap(ImageRenderer.image(data: data, mimeType: "image/svg+xml"))
        XCTAssertEqual(report.size.width, 621.6, accuracy: 0.5)
        XCTAssertEqual(report.size.height, 658, accuracy: 0.5)
    }

    /// 真实报告的样式带结尾分号和注释，仍要走 Core Text 快速路径，否则出图会慢数倍。
    /// Check.Place IP 报告（report.check.place/ip/4KPPVQL8N.svg）：旧版 SVGKit 画出整张透明图。
    func testCheckPlaceIPReportIsVisible() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "baseline-check-place-ip-svg", withExtension: "txt"))
        let data = try Data(contentsOf: url)
        let report = try XCTUnwrap(ImageRenderer.image(data: data, mimeType: "image/svg+xml"))
        XCTAssertEqual(report.size.width, 621.6, accuracy: 0.5)
        XCTAssertEqual(report.size.height, 630, accuracy: 0.5)
        XCTAssertGreaterThan(Self.opaqueRatio(of: try XCTUnwrap(report.cgImage)), 0.9)
    }

    /// 缩到 32×32 后统计不透明像素占比，用来判断图片是否空白。
    static func opaqueRatio(of image: CGImage) -> Double {
        let side = 32
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
        let opaque = stride(from: 3, to: side * side * 4, by: 4).filter { pixels[$0] > 8 }.count
        return Double(opaque) / Double(side * side)
    }

    func testCheckPlaceReportUsesTerminalFastPath() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "baseline-check-place-svg", withExtension: "txt"))
        let normalized = SVGImageNormalizer.normalizedData(from: try Data(contentsOf: url))
        XCTAssertNotNil(SVGTerminalReport(data: normalized))
    }

    /// 预处理不再把 em 换算成 px（交给 SwiftDraw 按实际字号算），快速路径要自己读 em。
    func testTerminalReportReadsEmLengths() {
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="160px" height="4em" xml:space="preserve">
          <style>
            * { font-family: SimHei, Consolas, DejaVu Sans Mono, SF Mono, monospace; font-size: 14px; }
            tspan, text { font-variant-ligatures: none; dominant-baseline: central; white-space: pre; fill: #bbbbbb; }
          </style>
          <rect x="0" y="1em" width="160" height="1em" fill="#000000"/>
          <text xml:space="preserve" x="0" y="1.5em"><tspan x="0">ABC</tspan></text>
        </svg>
        """.utf8)
        XCTAssertNotNil(SVGTerminalReport(data: data))
    }

    func testTerminalReportKeepsColoredTextAtItsColumnInsideTheViewBox() throws {
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="160" height="80" viewBox="0 0 80 80" xml:space="preserve">
          <style>
            * { font-family: SimHei, Consolas, DejaVu Sans Mono, SF Mono, monospace; font-size: 14px; }
            tspan, text { font-variant-ligatures: none; dominant-baseline: central; white-space: pre; fill: #bbbbbb; }
            .green { fill: #00bb00; }
            .red { fill: #bb0000; }
          </style>
          <rect x="0" y="0" width="80" height="80" fill="#000000"/>
          <text x="0ch" y="2em"><tspan class="green">中</tspan><tspan class="red">ABC</tspan></text>
        </svg>
        """.utf8)
        let image = try XCTUnwrap(SVGImageRenderer.image(from: data, fallbackSize: .zero, maxPixelSide: 160))
        let bitmap = try XCTUnwrap(image.cgImage)
        let bytes = try XCTUnwrap(bitmap.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(bytes))
        var greenColumns = Set<Int>()
        var redColumns = Set<Int>()
        for y in 16..<42 {
            for x in 0..<bitmap.width {
                let pixel = y * bitmap.bytesPerRow + x * 4
                if pixels[pixel + 1] > 90 { greenColumns.insert(x) }
                if pixels[pixel + 2] > 90 { redColumns.insert(x) }
            }
        }
        XCTAssertFalse(greenColumns.isEmpty)
        XCTAssertFalse(redColumns.isEmpty)
        XCTAssertTrue(greenColumns.isSubset(of: Set(40..<57)))
        XCTAssertTrue(redColumns.isSubset(of: Set(57..<83)))
    }

    /// 图案填充原先在预处理里被整体删掉，只剩底色。
    func testPatternFillIsDrawn() throws {
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="40" height="40" viewBox="0 0 40 40">
          <defs><pattern id="dots" width="20" height="20" patternUnits="userSpaceOnUse"><circle cx="10" cy="10" r="8" fill="#ff0000"/></pattern></defs>
          <rect width="40" height="40" fill="#0000ff"/>
          <rect width="40" height="40" fill="url(#dots)"/>
        </svg>
        """.utf8)
        let image = try XCTUnwrap(SVGImageRenderer.image(from: data, size: CGSize(width: 40, height: 40)))
        let bitmap = try XCTUnwrap(image.cgImage)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(try XCTUnwrap(bitmap.dataProvider?.data)))
        // 位图按 BGRA 排列，圆心 (10, 10) 应为红色。
        let center = bitmap.bytesPerRow * 10 + 10 * 4
        XCTAssertGreaterThan(pixels[center + 2], 200)
        XCTAssertLessThan(pixels[center], 60)
    }

    /// 实际在 512KB 栈的后台队列渲染，过深的嵌套在这里会栈溢出闪退，应按加载失败返回。
    func testDeeplyNestedSVGFailsInsteadOfCrashingOnBackgroundQueue() {
        let data = Data((#"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100">"#
            + String(repeating: "<svg>", count: 150) + #"<rect width="5" height="5"/>"#
            + String(repeating: "</svg>", count: 150) + "</svg>").utf8)
        let rendered = expectation(description: "rendered")
        var postImage: UIImage?
        var avatarImage: UIImage?
        DispatchQueue.global(qos: .userInitiated).async {
            postImage = SVGImageRenderer.image(from: data, fallbackSize: CGSize(width: 320, height: 180), maxPixelSide: 2048)
            avatarImage = SVGImageRenderer.image(from: data, size: CGSize(width: 40, height: 40))
            rendered.fulfill()
        }
        wait(for: [rendered], timeout: 30)
        XCTAssertNil(postImage)
        XCTAssertNil(avatarImage)
    }

    func testMissingViewportUsesFallbackSize() throws {
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg"><rect width="20" height="10" fill="red"/></svg>
        """.utf8)
        let fallback = CGSize(width: 20, height: 10)
        let image = try XCTUnwrap(SVGImageRenderer.image(from: data, fallbackSize: fallback, maxPixelSide: 120))
        XCTAssertEqual(image.size, fallback)
    }

    func testAvatarMaskPreservesTransparencyAndOrientationAtDisplayScale() throws {
        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
          <defs><mask id="crop"><rect width="10" height="5" fill="white"/></mask></defs>
          <rect width="10" height="10" fill="blue" mask="url(#crop)"/>
        </svg>
        """.utf8)
        let image = try XCTUnwrap(SVGImageRenderer.image(from: data, size: avatarRenderSize, scale: 3))
        let bitmap = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(bitmap.width, 168)
        XCTAssertEqual(bitmap.colorSpace?.name, CGColorSpace.sRGB)
        let bytes = try XCTUnwrap(bitmap.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(bytes))
        // 位图按 BGRA 排列，上半部蓝色，下半部透明。
        XCTAssertEqual(pixels[bitmap.bytesPerRow * 42 + 84 * 4], 255)
        XCTAssertEqual(pixels[bitmap.bytesPerRow * 126 + 84 * 4 + 3], 0)
    }

    /// 重叠请求各自持有画布，不依赖共享绘制状态。
    func testSVGRenderingFromMainAndBackgroundDoesNotDeadlock() {
        let backgroundDone = expectation(description: "后台渲染完成")
        backgroundDone.expectedFulfillmentCount = 12
        for _ in 0..<12 {
            DispatchQueue.global(qos: .userInitiated).async { [svgData, avatarRenderSize] in
                XCTAssertNotNil(SVGImageRenderer.image(from: svgData, size: avatarRenderSize))
                backgroundDone.fulfill()
            }
        }
        for _ in 0..<12 {
            XCTAssertNotNil(SVGImageRenderer.image(from: svgData, size: avatarRenderSize))
        }
        wait(for: [backgroundDone], timeout: 10)
    }
}

/// 120 个半透明圆加渐变，接近真实头像的复杂度。
enum SVGRendererFixtures {
    static let avatarLike: Data = {
        var circles = ""
        for index in 0..<120 {
            let radius = 10 + (index % 20)
            let cx = 20 + (index * 11) % 360
            let cy = 20 + (index * 7) % 360
            let opacity = 0.2 + Double(index % 6) * 0.1
            circles += "<circle cx=\"\(cx)\" cy=\"\(cy)\" r=\"\(radius)\" fill=\"#4F46E5\" opacity=\"\(opacity)\"/>"
        }

        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400">
          <defs>
            <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
              <stop offset="0%" stop-color="#E5E7EB"/>
              <stop offset="100%" stop-color="#9CA3AF"/>
            </linearGradient>
          </defs>
          <rect width="400" height="400" fill="url(#bg)"/>
          \(circles)
          <circle cx="200" cy="160" r="70" fill="#111827"/>
          <rect x="110" y="250" width="180" height="95" rx="48" fill="#111827"/>
        </svg>
        """
        return Data(svg.utf8)
    }()
}
