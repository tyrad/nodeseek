import SkeletonKit
import UIKit

@MainActor
enum DirectMessageSkeletonView {
    private struct Row {
        let outgoing: Bool
        let width: CGFloat
        let lines: Int
        var showsAvatar = true
    }

    private static let rows: [Row] = [
        .init(outgoing: true, width: 0.38, lines: 1),
        .init(outgoing: false, width: 0.32, lines: 1),
        .init(outgoing: true, width: 0.53, lines: 2),
        .init(outgoing: false, width: 0.37, lines: 1, showsAvatar: false),
        .init(outgoing: false, width: 0.58, lines: 2),
        .init(outgoing: true, width: 0.44, lines: 1)
    ]

    static func make() -> SkeletonView {
        let skeleton = SkeletonView(style: .init(minimumOpacity: 0.6)) { canvas in
            let lineHeight = ceil(DirectMessageCell.font(.body).lineHeight)
            var top: CGFloat = 12
            for row in rows where top < canvas.height {
                let height = max(40, CGFloat(row.lines) * lineHeight + 16)
                let width = max(40, min(canvas.width * row.width, canvas.width - 78, 262))
                let x = row.outgoing ? canvas.width - width - 50 : 50
                canvas.rect(x: x, y: top, width: width, height: height, cornerRadius: 18)
                if row.showsAvatar {
                    let avatarX = row.outgoing ? canvas.width - 42 : 12
                    canvas.circle(x: avatarX, y: top + height - 32, diameter: 30)
                }
                top += height + (row.showsAvatar ? 11 : 6)
            }
        }
        skeleton.accessibilityIdentifier = "direct-message-skeleton"
        skeleton.accessibilityLabel = DirectMessageL10n.text("正在加载私信")
        skeleton.isAccessibilityElement = true
        return skeleton
    }
}
