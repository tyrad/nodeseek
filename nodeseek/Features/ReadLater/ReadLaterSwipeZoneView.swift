//
//  ReadLaterSwipeZoneView.swift
//  nodeseek
//

import UIKit

/// 侧滑返回时浮在角落的玻璃扇形。只负责显示，不接收触摸。
final class ReadLaterSwipeZoneView: UIView {
    private enum Layout {
        /// 安全区以内的可见半径。
        static let visibleRadius: CGFloat = 126
        static let hiddenScale: CGFloat = 0.55
        static let armedScale: CGFloat = 1.08
        static let contentInset: CGFloat = 14
        static let contentWidth: CGFloat = 92
        static let iconPointSize: CGFloat = 30
    }

    /// 命中判断用的半径，和未选中时的外观一致。
    let radius: CGFloat
    let corner: CGPoint
    private let removesFromList: Bool
    private let shadowView = UIView()
    private let glassView = UIVisualEffectView()
    private let iconView = UIImageView()
    private let label = UILabel()
    private let stack = UIStackView()
    private(set) var isArmed = false
    private var isRevealed = false

    var statusText: String? { label.text }

    init(bounds: CGRect, safeAreaInsets: UIEdgeInsets, isRightToLeft: Bool, removesFromList: Bool) {
        // 底部小白条、iPhone Duo 侧边的竖排栏都会占掉一段，半径相应加大，露出的部分才够拖。
        let sideInset = isRightToLeft ? safeAreaInsets.left : safeAreaInsets.right
        radius = Layout.visibleRadius + max(sideInset, safeAreaInsets.bottom)
        corner = CGPoint(x: isRightToLeft ? bounds.minX : bounds.maxX, y: bounds.maxY)
        self.removesFromList = removesFromList
        super.init(frame: bounds)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        accessibilityIdentifier = "read-later-swipe-zone"

        shadowView.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        shadowView.center = corner
        shadowView.layer.shadowPath = UIBezierPath(ovalIn: shadowView.bounds).cgPath
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.16
        shadowView.layer.shadowRadius = 22
        shadowView.layer.shadowOffset = CGSize(width: isRightToLeft ? 2 : -2, height: -2)
        shadowView.alpha = 0
        addSubview(shadowView)

        glassView.center = corner
        if #available(iOS 26.0, *) {
            glassView.cornerConfiguration = .capsule()
        } else {
            glassView.clipsToBounds = true
        }
        addSubview(glassView)

        let symbol = UIImage.SymbolConfiguration(pointSize: Layout.iconPointSize, weight: .semibold)
        iconView.image = UIImage(systemName: removesFromList ? "minus.circle" : "eyeglasses", withConfiguration: symbol)
        iconView.contentMode = .scaleAspectFit
        label.font = AppTypography.font(basePointSize: 14, weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 3
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.alpha = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        addSubview(stack)

        // 内容放在扇形的视觉中心；侧边有竖排栏时再往里让，避免压在栏上。
        let offsetX = max(radius * 0.44, sideInset + Layout.contentInset + Layout.contentWidth / 2)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: leftAnchor, constant: corner.x + (isRightToLeft ? offsetX : -offsetX)),
            stack.centerYAnchor.constraint(equalTo: topAnchor, constant: corner.y - radius * 0.46),
            stack.widthAnchor.constraint(equalToConstant: Layout.contentWidth)
        ])
        applyVisibility()
        applyText()
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 稍等片刻再从角落弹出：快速一划返回时，手指离开前几乎看不到。
    func setRevealed(_ revealed: Bool) {
        guard revealed != isRevealed else { return }
        isRevealed = revealed
        spring(duration: 0.42, damping: 0.78, delay: revealed ? 0.08 : 0) {
            self.applyVisibility()
        }
    }

    func setArmed(_ armed: Bool) {
        guard armed != isArmed else { return }
        isArmed = armed
        UIView.transition(with: label, duration: 0.15, options: [.transitionCrossDissolve, .beginFromCurrentState]) {
            self.applyText()
        }
        spring(duration: 0.38, damping: 0.62, delay: 0) {
            self.applyVisibility()
            self.applyColors()
        }
        if armed, !UIAccessibility.isReduceMotionEnabled { bounceIcon() }
    }

    func dismiss() {
        isRevealed = false
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseIn]) {
            self.applyVisibility()
        } completion: { _ in
            self.removeFromSuperview()
        }
    }

    // MARK: - 外观

    /// 减弱动态效果时只做淡入淡出，不缩放。
    private var startScale: CGFloat { UIAccessibility.isReduceMotionEnabled ? 1 : Layout.hiddenScale }

    private func applyVisibility() {
        let armedScale = UIAccessibility.isReduceMotionEnabled ? 1 : Layout.armedScale
        setGlassScale(isRevealed ? (isArmed ? armedScale : 1) : startScale)
        glassView.effect = isRevealed ? makeEffect() : nil
        glassView.contentView.alpha = isRevealed ? 1 : 0
        shadowView.alpha = isRevealed ? 1 : 0
        stack.alpha = isRevealed ? 1 : 0
        stack.transform = isRevealed || startScale == 1 ? .identity : hiddenContentTransform
    }

    /// 内容跟着扇形从角落一起出来。
    private var hiddenContentTransform: CGAffineTransform {
        let shift: CGFloat = 26
        return CGAffineTransform(translationX: corner.x > bounds.midX ? shift : -shift, y: shift).scaledBy(x: 0.7, y: 0.7)
    }

    /// 改尺寸而不用缩放变换，玻璃边缘的高光才不会跟着变粗。
    private func setGlassScale(_ scale: CGFloat) {
        let size = radius * scale * 2
        glassView.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        if #unavailable(iOS 26.0) { glassView.layer.cornerRadius = size / 2 }
        shadowView.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func makeEffect() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            if isArmed { effect.tintColor = .label }
            return effect
        }
        return UIBlurEffect(style: .systemThickMaterial)
    }

    private func applyColors() {
        if #unavailable(iOS 26.0) { glassView.contentView.backgroundColor = isArmed ? .label : .clear }
        let foreground: UIColor = isArmed ? .systemBackground : .label
        iconView.tintColor = foreground
        label.textColor = foreground
    }

    private func applyText() {
        if isArmed {
            label.text = AppL10n.text(removesFromList ? "松手移出" : "松手加入")
        } else {
            label.text = AppL10n.text(removesFromList ? "移出稍后阅读" : "稍后阅读")
        }
    }

    private func bounceIcon() {
        if #available(iOS 17.0, *) {
            iconView.addSymbolEffect(.bounce.up, options: .nonRepeating)
            return
        }
        iconView.transform = CGAffineTransform(scaleX: 1.22, y: 1.22)
        spring(duration: 0.4, damping: 0.5, delay: 0) { self.iconView.transform = .identity }
    }

    private func spring(duration: TimeInterval, damping: CGFloat, delay: TimeInterval, _ animations: @escaping () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.2, delay: delay, options: [.beginFromCurrentState], animations: animations)
            return
        }
        UIView.animate(
            withDuration: duration, delay: delay, usingSpringWithDamping: damping, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction], animations: animations
        )
    }
}
