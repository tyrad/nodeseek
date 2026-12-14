import SkeletonKit
import UIKit

/// 个人页的头像、统计和菜单共用一层动画，卡片底色保持不变。
final class UserProfileSkeletonView: UIView {
    private enum Layout {
        static let stats = CGRect(x: 16, y: 90, width: 0, height: 72)
        static let menu = CGRect(x: 16, y: 204, width: 0, height: 92)
    }

    private let statsCard = UIView()
    private let menuCard = UIView()
    private let skeleton = SkeletonView { canvas in
        canvas.rect(x: 20, y: 0, width: 72, height: 72, cornerRadius: 16)
        canvas.rect(x: 106, y: 13.5, width: min(120, canvas.width - 126), height: 22, cornerRadius: 6)
        canvas.bar(x: 106, y: 45.5, width: min(170, canvas.width - 126), height: 13)

        let columnWidth = (canvas.width - 2 * Layout.stats.minX) / 4
        let statsTop = Layout.stats.midY - 18.5
        for index in 0..<4 {
            let center = Layout.stats.minX + (CGFloat(index) + 0.5) * columnWidth
            canvas.rect(x: center - 20, y: statsTop, width: 40, height: 18, cornerRadius: 5)
            canvas.bar(x: center - 14, y: statsTop + 26, width: 28, height: 11)
        }

        canvas.bar(x: 32, y: Layout.menu.minY - 16, width: 36, height: 12)
        for index in 0..<2 {
            let center = Layout.menu.minY + (CGFloat(index) + 0.5) * Layout.menu.height / 2
            canvas.rect(x: 32, y: center - 10, width: 20, height: 20, cornerRadius: 5)
            canvas.bar(x: 66, y: center - 7.5, width: index == 0 ? 72 : 56, height: 15)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        for card in [statsCard, menuCard] {
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 14
            card.layer.cornerCurve = .continuous
            addSubview(card)
        }
        addSubview(skeleton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Layout.menu.maxY)
    }

    override var isHidden: Bool {
        didSet { skeleton.isHidden = isHidden }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (card, frame) in [(statsCard, Layout.stats), (menuCard, Layout.menu)] {
            var rect = frame
            rect.size.width = max(0, bounds.width - 2 * rect.minX)
            card.frame = rect
        }
        skeleton.frame = bounds
    }
}
