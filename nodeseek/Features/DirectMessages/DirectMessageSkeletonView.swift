import UIKit

final class DirectMessageSkeletonView: UIView {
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

    private static let pulseKey = "skeleton_pulse"

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "direct-message-skeleton"
        accessibilityLabel = DirectMessageL10n.text("正在加载私信")
        isAccessibilityElement = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        backgroundColor = .clear
        isOpaque = false
        NotificationCenter.default.addObserver(self, selector: #selector(updatePulse),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHidden: Bool {
        didSet { updatePulse() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePulse()
    }

    override func draw(_ rect: CGRect) {
        let lineHeight = ceil(DirectMessageCell.font(.body, traits: traitCollection).lineHeight)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        UIColor.systemGray5.setFill()
        var top = bounds.minY + 12
        for row in Self.rows where top < bounds.maxY {
            let height = max(40, CGFloat(row.lines) * lineHeight + 16)
            let width = max(40, min(bounds.width * row.width, bounds.width - 78, 262))
            let trailing = row.outgoing != rtl
            let x = trailing ? bounds.maxX - width - 50 : bounds.minX + 50
            let bubble = CGRect(x: x, y: top, width: width, height: height)
            UIBezierPath(roundedRect: bubble, cornerRadius: 18).fill()
            if row.showsAvatar {
                let avatarX = trailing ? bounds.maxX - 42 : bounds.minX + 12
                let avatar = CGRect(x: avatarX, y: bubble.maxY - 32, width: 30, height: 30)
                UIBezierPath(ovalIn: avatar).fill()
            }
            top = bubble.maxY + (row.showsAvatar ? 11 : 6)
        }
    }

    @objc private func updatePulse() {
        guard window != nil, !isHidden, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAnimation(forKey: Self.pulseKey)
            return
        }
        guard layer.animation(forKey: Self.pulseKey) == nil else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0.6
        animation.duration = 0.8
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: Self.pulseKey)
    }
}
