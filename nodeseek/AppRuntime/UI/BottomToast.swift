//
//  BottomToast.swift
//  nodeseek
//
//  Created by Claude on 2026/10/30.
//

import UIKit

/// 底部轻提示，样式与帖子详情页的 toast 一致：反色圆角底 + 可选状态图标，自动消失。
@MainActor
enum BottomToast {
    enum Style {
        case success
        case failure
        case progress
        case info

        var image: UIImage? {
            if self == .info { return UIImage(systemName: "info.circle") }
            if self == .progress { return UIImage(systemName: "hourglass") }
            return UIImage(systemName: self == .success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
        }

        var tintColor: UIColor {
            if self == .progress || self == .info { return .systemBackground }
            return self == .success ? .systemGreen : .systemOrange
        }
    }

    static let accessibilityIdentifier = "bottom-toast"

    @discardableResult
    static func show(_ message: String, style: Style = .success, in sourceView: UIView, duration: TimeInterval = 2) -> UIView {
        // 挂到窗口上，和自动签到提示一样，不会被页面里的列表、导航层级遮住
        let view: UIView = sourceView.window ?? sourceView
        // 连续操作时只保留最新一条
        view.subviews
            .filter { $0.accessibilityIdentifier == accessibilityIdentifier }
            .forEach { $0.removeFromSuperview() }

        let toast = makeToastView(message: message, style: style)
        view.addSubview(toast)
        // 窗口安全区不包含 Tab 栏，需以当前页面可见的 Tab 栏顶部为基准。
        let bottomAnchor = visibleTabBar(from: sourceView)?.topAnchor
            ?? view.safeAreaLayoutGuide.bottomAnchor
        // Tab 栏控制器在外层导航栈里，进入详情时 Tab 栏离开窗口，系统会移除和它的约束。
        // 留一条低优先级的安全区约束兜底，否则提示失去竖直位置，会跑到屏幕顶部。
        let fallbackBottom = toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        fallbackBottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            toast.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            fallbackBottom
        ])
        UIAccessibility.post(notification: .announcement, argument: message)

        toast.alpha = 0
        toast.transform = CGAffineTransform(translationX: 0, y: 8)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            toast.alpha = 1
            toast.transform = .identity
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak toast] in
            guard let toast, toast.superview != nil else { return }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
                toast.alpha = 0
                toast.transform = CGAffineTransform(translationX: 0, y: 8)
            } completion: { _ in
                toast.removeFromSuperview()
            }
        }
        return toast
    }

    /// 提前收起指定提示，用于加载类提示在任务结束时消失。
    /// 只收自己弹出的那条：页面可能已切走，按窗口找会误收别的页面的提示。
    static func dismiss(_ toast: UIView) {
        guard toast.superview != nil else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
            toast.alpha = 0
            toast.transform = CGAffineTransform(translationX: 0, y: 8)
        } completion: { _ in
            toast.removeFromSuperview()
        }
    }

    private static func visibleTabBar(from sourceView: UIView) -> UITabBar? {
        var responder: UIResponder? = sourceView
        while let current = responder {
            if let controller = current as? UIViewController,
               let tabBar = controller.tabBarController?.tabBar,
               let window = sourceView.window,
               tabBar.window === window,
               !tabBar.isHidden, tabBar.alpha > 0,
               tabBar.convert(tabBar.bounds, to: window).intersects(window.bounds) {
                if #available(iOS 27.1, *), tabBar.traitCollection.verticalBarEdge != .unspecified { return nil }
                return tabBar
            }
            responder = current.next
        }
        return nil
    }

    private static func makeToastView(message: String, style: Style) -> UIView {
        let container = UIView()
        container.accessibilityIdentifier = accessibilityIdentifier
        container.isUserInteractionEnabled = false
        container.backgroundColor = UIColor.label.withAlphaComponent(0.92)
        container.layer.cornerRadius = 14
        container.layer.cornerCurve = .continuous
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.18
        container.layer.shadowRadius = 14
        container.layer.shadowOffset = CGSize(width: 0, height: 8)
        container.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: style.image)
        icon.tintColor = style.tintColor
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = message
        label.font = AppTypography.preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .systemBackground
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(icon)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }
}
