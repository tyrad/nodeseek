import UIKit
import Testing
@testable import SkeletonKit

@MainActor
struct SkeletonKitTests {
    @Test func drawsShapesAndSkipsInvalidWidths() {
        let view = SkeletonView { canvas in
            canvas.circle(x: 0, y: 0, diameter: 20)
            canvas.bar(x: 24, y: 0, width: canvas.width - 28, height: 8)
            canvas.rect(x: 24, y: 12, width: 10, height: 8)
            canvas.bar(x: 38, y: 12, width: -15, height: 8)
        }
        let pixels = render(view, width: 48, height: 20)
        #expect(pixels.alpha(0, 0) == 0)
        #expect(pixels.alpha(10, 10) == 255)
        #expect(pixels.alpha(42, 4) == 255)
        #expect(pixels.alpha(24, 12) == 255)
        #expect(pixels.alpha(36, 16) == 0)
        #expect(view.subviews.isEmpty)
        #expect(!view.isUserInteractionEnabled && !view.isAccessibilityElement)
    }

    @Test func rowsUseLocalCoordinatesAndClipOverflow() {
        let view = SkeletonView()
        var indices: [Int] = []
        view.rows(count: 10, height: 12) { row, index in
            indices.append(index)
            row.rect(x: 1, y: 6, width: 10, height: 18)
        }
        #expect(view.intrinsicContentSize.height == 120)
        let pixels = render(view, width: 40, height: 24)
        #expect(indices == [0, 1])
        #expect(pixels.alpha(3, 8) == 255)
        #expect(pixels.alpha(3, 13) == 0)
        #expect(pixels.alpha(3, 20) == 255)
        #expect(view.subviews.isEmpty)
        view.layout = { _ in }
        #expect(view.intrinsicContentSize.height == UIView.noIntrinsicMetric)
        view.rows(count: 0, height: 12) { _, _ in Issue.record("不应绘制空行") }
        #expect(render(view, width: 40, height: 24).alpha(3, 8) == 0)
    }

    @Test func partialRedrawOnlyVisitsIntersectingRows() {
        var visited: [Int] = []
        let view = SkeletonView()
        view.rows(count: 100, height: 12) { _, index in visited.append(index) }
        view.frame = CGRect(x: 0, y: 0, width: 80, height: 120)
        view.layoutIfNeeded()
        #expect(visited == Array(0..<10))
        visited.removeAll()
        view.setNeedsDisplay(CGRect(x: 0, y: 24, width: 80, height: 13))
        view.layoutIfNeeded()
        #expect(visited == [2, 3])
    }

    @Test func fractionalBoundsOriginDoesNotCreateAnExtraRow() {
        let view = SkeletonView()
        var rows: [Int] = []
        view.rows(count: 20, height: 12) { _, index in rows.append(index) }
        view.bounds = CGRect(x: 0, y: 10.3, width: 80, height: 120)
        view.layoutIfNeeded()
        #expect(rows == Array(0..<10))
    }

    @Test func reusesLayersAndDropsUnusedRowsOnLayoutChange() throws {
        let view = SkeletonView()
        view.rows(count: 10, height: 12) { canvas, _ in
            canvas.circle(x: 2, y: 0, diameter: 10)
            canvas.bar(x: 18, y: 2, width: canvas.width - 24, height: 8)
        }
        _ = render(view, width: 80, height: 120)
        let initial = try #require(view.layer.sublayers as? [CAShapeLayer])
        #expect(initial.count == 10)
        #expect(initial.allSatisfy { $0.masksToBounds && $0.path != nil })
        _ = render(view, width: 120, height: 30)
        let resized = try #require(view.layer.sublayers as? [CAShapeLayer])
        #expect(resized == Array(initial.prefix(3)))
        #expect(resized.allSatisfy { $0.frame.width == 120 && $0.animationKeys()?.isEmpty != false })
        view.layout = { $0.bar(x: 0, y: 0, width: 20, height: 8) }
        view.layoutIfNeeded()
        #expect(view.layer.sublayers?.count == 1)
        #expect(view.layer.sublayers?.first === initial.first)
        view.layout = nil
        view.layoutIfNeeded()
        #expect(view.layer.sublayers?.isEmpty != false)
    }

    @Test func recomputesLayoutForNarrowAndWideBounds() {
        let view = SkeletonView()
        view.layout = { canvas in
            canvas.bar(x: 8, y: 0, width: canvas.width - 24, height: 12)
        }
        #expect(render(view, width: 20, height: 12).alpha(6, 6) == 0)
        #expect(render(view, width: 200, height: 12).alpha(180, 6) == 255)
    }

    @Test func respectsReadingDirectionAndDynamicColor() {
        let color = UIColor { $0.userInterfaceStyle == .dark ? .systemBlue : .systemRed }
        let view = SkeletonView(style: SkeletonStyle(color: color)) { canvas in
            canvas.rect(x: 0, y: 0, width: 10, height: 10)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 40, height: 10))
        window.addSubview(view)
        view.semanticContentAttribute = .forceLeftToRight
        view.overrideUserInterfaceStyle = .light
        if #available(iOS 17.0, *) { view.updateTraitsIfNeeded() }
        let light = render(view, width: 40, height: 10)
        #expect(light.alpha(35, 5) == 0)
        #expect(light.red(5, 5) > light.blue(5, 5))
        view.semanticContentAttribute = .forceRightToLeft
        view.overrideUserInterfaceStyle = .dark
        if #available(iOS 17.0, *) { view.updateTraitsIfNeeded() }
        #expect(view.traitCollection.userInterfaceStyle == .dark)
        let dark = render(view, width: 40, height: 10)
        #expect(dark.alpha(5, 5) == 0)
        #expect(dark.red(35, 5) < dark.blue(35, 5))
    }

    @Test func pulseRespectsReduceMotionAndStaticStyle() throws {
        let layer = CALayer()
        let style = SkeletonStyle(minimumOpacity: 0.6)
        for _ in 0..<3 {
            SkeletonPulse.update(on: layer, style: style, reduceMotion: false)
        }
        let keys = try #require(layer.animationKeys())
        #expect(keys.count == 1)
        let pulse = try #require(layer.animation(forKey: keys[0]) as? CABasicAnimation)
        #expect(pulse.keyPath == "opacity" && pulse.duration == 0.8)
        #expect((pulse.toValue as? NSNumber)?.floatValue == 0.6)
        #expect(pulse.autoreverses)
        SkeletonPulse.update(on: layer, style: style, reduceMotion: true)
        #expect(layer.animationKeys()?.isEmpty != false)
        SkeletonPulse.update(on: layer, style: .init(duration: 0), reduceMotion: false)
        #expect(layer.animationKeys()?.isEmpty != false)
    }

    @Test func repeatedRowsShareOnePulseWhileVisible() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        window.isHidden = false
        defer { window.isHidden = true }
        let view = SkeletonView()
        view.frame = window.bounds
        view.rows(count: 10, height: 64) { row, _ in
            for x in 0..<5 { row.circle(x: CGFloat(x * 30), y: 10, diameter: 16) }
        }
        let expected = UIAccessibility.isReduceMotionEnabled ? 0 : 1
        func pulses() -> Int { view.layer.animationKeys()?.count ?? 0 }
        #expect(pulses() == 0)
        window.addSubview(view)
        #expect(pulses() == expected)
        view.isHidden = true
        #expect(pulses() == 0)
        view.isHidden = false
        #expect(pulses() == expected)
        view.removeFromSuperview()
        #expect(pulses() == 0)
        window.addSubview(view)
        #expect(pulses() == expected)
        view.layout = nil
        #expect(pulses() == 0)
    }

    @Test func hiddenWindowPausesAndRestoresPulse() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { window.isHidden = true }
        let view = SkeletonView { $0.bar(x: 8, y: 8, width: 40, height: 12) }
        view.frame = window.bounds
        window.addSubview(view)
        for hidden in [true, false, true, false] {
            window.isHidden = hidden
            let enabled = !hidden && !UIAccessibility.isReduceMotionEnabled
            #expect((view.layer.animationKeys()?.count ?? 0) == (enabled ? 1 : 0))
        }
    }

    private struct Pixels {
        let width: Int
        let bytes: [UInt8]
        func red(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4] }
        func blue(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 2] }
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
    }

    private func render(_ view: SkeletonView, width: Int, height: Int) -> Pixels {
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        view.layoutIfNeeded()
        // 让位图采用 UIKit 的左上角坐标原点。
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        view.layer.render(in: context)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return Pixels(width: width, bytes: Array(UnsafeBufferPointer(start: bytes, count: width * height * 4)))
    }
}
