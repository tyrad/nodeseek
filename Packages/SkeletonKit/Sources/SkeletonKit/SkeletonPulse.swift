import UIKit

@MainActor
final class SkeletonPulse {
    private static let key = "SkeletonKit.pulse"

    private weak var view: SkeletonView?
    private let style: SkeletonStyle

    init(view: SkeletonView, style: SkeletonStyle) {
        self.view = view
        self.style = style
    }

    func observe(window: UIWindow?) {
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window, style.duration > 0, style.minimumOpacity < 1 {
            for name in [UIWindow.didBecomeVisibleNotification, UIWindow.didBecomeHiddenNotification] {
                center.addObserver(self, selector: #selector(update), name: name, object: window)
            }
            center.addObserver(self, selector: #selector(update),
                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
            if let scene = window.windowScene {
                center.addObserver(self, selector: #selector(stop), name: UIScene.didEnterBackgroundNotification, object: scene)
                center.addObserver(self, selector: #selector(update), name: UIScene.didActivateNotification, object: scene)
            }
        }
        update()
    }

    @objc func update() {
        guard let view, let window = view.window, !window.isHidden, !view.isHidden,
              view.hasContent, window.windowScene?.activationState != .background else { return stop() }
        Self.update(on: view.layer, style: style, reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func stop() {
        view?.layer.removeAnimation(forKey: Self.key)
    }

    static func update(on layer: CALayer, style: SkeletonStyle, reduceMotion: Bool) {
        guard !reduceMotion, style.duration > 0, style.minimumOpacity < 1 else {
            layer.removeAnimation(forKey: key)
            return
        }
        guard layer.animation(forKey: key) == nil else { return }

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = style.minimumOpacity
        pulse.duration = style.duration
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: key)
    }
}
