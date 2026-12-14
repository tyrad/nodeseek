import SkeletonKit
import UIKit

/// 首次加载时的占位楼层，尺寸贴近真实楼层，避免内容到达时首屏跳动。
/// 骨架文字条铺满整行。
final class DetailSkeletonListCell: UICollectionViewCell {
    enum Kind {
        case header
        case comment
    }

    private enum Layout {
        static let horizontalInset: CGFloat = 20
        static let commentHorizontalInset: CGFloat = 12
        static let verticalInset: CGFloat = 10
        static let cardInset: CGFloat = 12
        static let avatarSize: CGFloat = 40
        static let avatarCornerRadius: CGFloat = 8
        static let avatarSpacing: CGFloat = 12
        static let lineSpacing: CGFloat = 10
        static let titleHeight: CGFloat = 22
        static let metaHeight: CGFloat = 14
        static let bodyHeight: CGFloat = 16
        static let imageHeight: CGFloat = 180
    }

    static func height(for kind: Kind) -> CGFloat {
        switch kind {
        case .header:
            let lines = Layout.titleHeight + Layout.avatarSize + 2 * Layout.bodyHeight + Layout.imageHeight
            return 2 * Layout.horizontalInset + lines + 4 * Layout.lineSpacing
        case .comment:
            let text = Layout.metaHeight + 3 * Layout.bodyHeight + 3 * Layout.lineSpacing
            return 2 * Layout.verticalInset + 2 * Layout.cardInset + max(Layout.avatarSize, text)
        }
    }

    private let card = UIView()
    private let skeleton = SkeletonView()
    private var kind: Kind?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemBackground
        isAccessibilityElement = false
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 8
        card.isHidden = true
        contentView.addSubview(card)
        contentView.addSubview(skeleton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ kind: Kind) {
        guard self.kind != kind else { return }
        self.kind = kind
        accessibilityIdentifier = kind == .header ? "post-detail-skeleton-header" : "post-detail-skeleton-comment"
        card.isHidden = kind == .header
        skeleton.layout = { canvas in
            switch kind {
            case .header: Self.drawHeader(canvas)
            case .comment: Self.drawComment(canvas)
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        if kind == .comment {
            let frame = bounds.insetBy(dx: Layout.commentHorizontalInset, dy: Layout.verticalInset)
            card.frame = frame.isEmpty ? .zero : frame
        }
        skeleton.frame = bounds
    }

    private static func drawHeader(_ canvas: SkeletonCanvas) {
        let inset = Layout.horizontalInset
        let width = canvas.width - 2 * inset
        var y = inset
        canvas.rect(x: inset, y: y, width: width, height: Layout.titleHeight, cornerRadius: 6)
        y += Layout.titleHeight + Layout.lineSpacing
        drawAvatar(canvas, x: inset, y: y)
        let offset = Layout.avatarSize + Layout.avatarSpacing
        canvas.bar(x: inset + offset, y: y + (Layout.avatarSize - Layout.metaHeight) / 2,
                   width: min(width * 0.48, width - offset), height: Layout.metaHeight)
        y += Layout.avatarSize + Layout.lineSpacing
        for _ in 0..<2 {
            canvas.rect(x: inset, y: y, width: width, height: Layout.bodyHeight, cornerRadius: 5)
            y += Layout.bodyHeight + Layout.lineSpacing
        }
        canvas.rect(x: inset, y: y, width: width, height: Layout.imageHeight, cornerRadius: 8)
    }

    private static func drawComment(_ canvas: SkeletonCanvas) {
        let inset = Layout.commentHorizontalInset + Layout.cardInset
        var y = Layout.verticalInset + Layout.cardInset
        drawAvatar(canvas, x: inset, y: y)
        let leading = inset + Layout.avatarSize + Layout.avatarSpacing
        let width = canvas.width - leading - inset
        canvas.bar(x: leading, y: y, width: width, height: Layout.metaHeight)
        y += Layout.metaHeight + Layout.lineSpacing
        for _ in 0..<3 {
            canvas.rect(x: leading, y: y, width: width, height: Layout.bodyHeight, cornerRadius: 5)
            y += Layout.bodyHeight + Layout.lineSpacing
        }
    }

    private static func drawAvatar(_ canvas: SkeletonCanvas, x: CGFloat, y: CGFloat) {
        canvas.rect(x: x, y: y, width: Layout.avatarSize, height: Layout.avatarSize, cornerRadius: Layout.avatarCornerRadius)
    }
}
