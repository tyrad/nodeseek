import SkeletonKit
import UIKit

/// 与热榜列表对齐，分隔线独立于占位块的呼吸动画。
final class HotListSkeletonView: UIView {
    private static let rowHeight: CGFloat = 72
    private static let contentInset: CGFloat = 48
    private static let titleWidths: [CGFloat] = [0.86, 0.7, 0.92, 0.64, 0.8, 0.74, 0.9, 0.6, 0.82, 0.7]

    private let skeleton = SkeletonView()
    private let separators = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "hot-list-loading"
        isAccessibilityElement = true
        accessibilityLabel = HotListL10n.text("正在加载…")
        isUserInteractionEnabled = false
        clipsToBounds = true

        skeleton.rows(count: Self.titleWidths.count, height: Self.rowHeight) { row, index in
            let leading = Self.contentInset
            let titleWidth = row.width * Self.titleWidths[index] - leading
            row.rect(x: 20, y: 15, width: 16, height: 18, cornerRadius: 4)
            row.rect(x: leading, y: 15, width: titleWidth, height: 18, cornerRadius: 5)
            row.rect(x: leading, y: 43, width: 16, height: 16, cornerRadius: 4)
            row.bar(x: leading + 22, y: 45, width: row.width * 0.30, height: 12)
            let statsWidth = row.width * 0.26
            row.bar(x: row.width - 16 - statsWidth, y: 45, width: statsWidth, height: 12)
        }
        addSubview(skeleton)
        layer.addSublayer(separators)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHidden: Bool {
        didSet { skeleton.isHidden = isHidden }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        skeleton.frame = bounds
        let scale = max(traitCollection.displayScale, 1)
        let hairline = 1 / scale
        let start = effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : Self.contentInset
        let width = max(0, bounds.width - Self.contentInset)
        let path = CGMutablePath()
        for index in Self.titleWidths.indices {
            let y = CGFloat(index + 1) * Self.rowHeight - hairline
            path.addRect(CGRect(x: start, y: y, width: width, height: hairline))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        separators.frame = bounds
        separators.contentsScale = scale
        separators.fillColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        separators.path = path
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }
}
