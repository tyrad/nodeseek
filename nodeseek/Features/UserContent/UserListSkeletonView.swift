import SkeletonKit
import UIKit

/// 同时用于分组页脚和可复用的单行卡片。卡片背景不参与呼吸动画。
final class UserListSkeletonView: UIView {
    enum Style {
        case member, stardust, credit, collection

        var height: CGFloat {
            switch self {
            case .member: 84
            case .stardust: 71
            case .credit: 39
            case .collection: 40
            }
        }
    }

    private let skeleton = SkeletonView()
    private let contentHeight: CGFloat

    init(style: Style, rowCount: Int = 5) {
        let spacing: CGFloat = 26
        let step = style.height + spacing
        contentHeight = CGFloat(rowCount) * style.height + CGFloat(max(0, rowCount - 1)) * spacing
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        accessibilityIdentifier = "user-list-skeleton"
        skeleton.rows(count: rowCount, height: step) { row, index in
            let ratio: CGFloat = index.isMultiple(of: 2) ? 1 : 0.78
            switch style {
            case .collection:
                row.bar(x: 0, y: 0, width: min(200, row.width), height: 18)
                row.bar(x: 0, y: 27, width: 80, height: 13)
                row.bar(x: 88, y: 27, width: 50, height: 13)
            case .member:
                row.rect(x: 0, y: 0, width: 44, height: 44, cornerRadius: 10)
                row.bar(x: 56, y: 4, width: 110 * ratio, height: 16)
                row.bar(x: 56, y: 28, width: 76, height: 12)
                row.bar(x: 0, y: 53, width: min(230 * ratio, row.width), height: 11)
                row.bar(x: 0, y: 73, width: min(190, row.width), height: 11)
            case .credit, .stardust:
                let titleWidth: CGFloat = style == .credit ? 150 : 120
                row.bar(x: 0, y: 1, width: min(titleWidth * ratio, row.width - 52), height: 16)
                row.bar(x: row.width - 44, y: 0, width: 44, height: 18)
                if style == .stardust { Self.drawParticipants(row, ratio: ratio) }
                row.bar(x: 0, y: style.height - 11, width: min(104, row.width - 66), height: 11)
                row.bar(x: row.width - 58, y: style.height - 11, width: 58, height: 11)
            }
        }
        addSubview(skeleton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: contentHeight + 20)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        skeleton.frame = CGRect(x: 16, y: 10, width: max(0, bounds.width - 32), height: max(0, bounds.height - 20))
    }

    private static func drawParticipants(_ row: SkeletonCanvas, ratio: CGFloat) {
        row.circle(x: 0, y: 28, diameter: 22)
        row.bar(x: 30, y: 33, width: 54, height: 12)
        row.rect(x: 92, y: 34, width: 16, height: 10, cornerRadius: 3)
        row.circle(x: 116, y: 28, diameter: 22)
        row.bar(x: 146, y: 33, width: min(54 * ratio, row.width - 146), height: 12)
    }
}
