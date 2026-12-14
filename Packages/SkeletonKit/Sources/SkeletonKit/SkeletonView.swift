import UIKit

/// 透明占位层。将卡片背景、分隔线等静态内容放在外层，避免随占位块一起变淡。
@MainActor
public final class SkeletonView: UIView {
    public typealias Layout = @MainActor (SkeletonCanvas) -> Void
    public typealias RowLayout = @MainActor (SkeletonCanvas, Int) -> Void

    private enum Content {
        case single(Layout?)
        case rows(Int, CGFloat, RowLayout)
    }

    private let style: SkeletonStyle
    private lazy var pulse = SkeletonPulse(view: self, style: style)
    private var shapes: [CAShapeLayer] = []
    private var renderedBounds = CGRect.null
    private var dirtyRect = CGRect.null
    private var content: Content {
        didSet {
            invalidateIntrinsicContentSize()
            setNeedsDisplay()
            pulse.update()
        }
    }

    /// 赋值后替换之前的单块或重复行布局。设为 nil 清空占位并停止动画。
    public var layout: Layout? {
        get {
            if case .single(let draw) = content { return draw }
            return nil
        }
        set { content = .single(newValue) }
    }

    public init(style: SkeletonStyle = .init(), layout: Layout? = nil) {
        self.style = style
        content = .single(layout)
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 行内坐标从零开始。高度由行数和行高决定，宽度交给外部约束。
    public func rows(count: Int, height: CGFloat, _ draw: @escaping RowLayout) {
        guard count > 0, height > 0, (CGFloat(count) * height).isFinite else {
            layout = nil
            return
        }
        content = .rows(count, height, draw)
    }

    public override var intrinsicContentSize: CGSize {
        if case .rows(let count, let height, _) = content {
            return CGSize(width: UIView.noIntrinsicMetric, height: CGFloat(count) * height)
        }
        return super.intrinsicContentSize
    }

    // 保留调用方的重绘入口。图形由子层负责，父视图不创建整屏位图。
    public override func setNeedsDisplay() {
        dirtyRect = .infinite
        setNeedsLayout()
    }

    public override func setNeedsDisplay(_ rect: CGRect) {
        dirtyRect = dirtyRect.union(rect)
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let dirty = renderedBounds == bounds ? bounds.intersection(dirtyRect) : bounds
        renderedBounds = bounds
        dirtyRect = .null

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard !bounds.isEmpty, hasContent else {
            resizeLayers(to: 0)
            return
        }
        guard !dirty.isEmpty else { return }

        switch content {
        case .single(let draw):
            resizeLayers(to: 1)
            render(shapes[0], frame: bounds) { draw?($0) }
        case .rows(let count, let height, let draw):
            func limit(_ value: CGFloat) -> Int {
                min(count, Int(exactly: value) ?? count)
            }
            resizeLayers(to: limit(ceil(bounds.height / height)))
            let first = limit(floor((dirty.minY - bounds.minY) / height))
            let end = limit(ceil((dirty.maxY - bounds.minY) / height))
            // 非整数原点相减可能让末行边界多出一个舍入误差。
            for index in (first..<end).clamped(to: shapes.indices) {
                let frame = CGRect(x: bounds.minX, y: bounds.minY + CGFloat(index) * height,
                                   width: bounds.width, height: height)
                render(shapes[index], frame: frame) { draw($0, index) }
            }
        }
    }

    private func resizeLayers(to count: Int) {
        while shapes.count > count {
            shapes.removeLast().removeFromSuperlayer()
        }
        while shapes.count < count {
            let shape = CAShapeLayer()
            // 长条超出当前行时不能覆盖相邻行。
            shape.masksToBounds = true
            layer.addSublayer(shape)
            shapes.append(shape)
        }
    }

    private func render(_ shape: CAShapeLayer, frame: CGRect, draw: (SkeletonCanvas) -> Void) {
        let canvas = SkeletonCanvas(size: frame.size, rightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft)
        draw(canvas)
        shape.frame = frame
        shape.contentsScale = max(traitCollection.displayScale, 1)
        shape.fillColor = style.color.resolvedColor(with: traitCollection).cgColor
        shape.path = canvas.path
    }

    public override var semanticContentAttribute: UISemanticContentAttribute {
        didSet { setNeedsDisplay() }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection)
            || traitCollection.layoutDirection != previousTraitCollection?.layoutDirection
            || traitCollection.displayScale != previousTraitCollection?.displayScale {
            setNeedsDisplay()
        }
    }

    var hasContent: Bool {
        if case .single(nil) = content { return false }
        return true
    }

    public override var isHidden: Bool {
        didSet { pulse.update() }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        pulse.observe(window: window)
    }
}
