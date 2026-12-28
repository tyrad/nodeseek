import UIKit
import UniformTypeIdentifiers

final class ClipboardLinkPrompt: UIView {
    var onPaste: ((String) -> Void)?
    private let row = UIStackView()

    private enum Layout {
        /// 首页发帖按钮和详情页评论栏都在底部 60 点以内，提示停在它们上方。
        static let bottomClearance: CGFloat = 72
        static let cornerRadius: CGFloat = 30
        static let dismissDistance: CGFloat = 24
        static let dismissVelocity: CGFloat = 300
    }

    /// 多 Tab 布局的 Tab 栏在导航栈内层，要取选中页才能拿到避开 Tab 栏的安全区。
    static func visiblePageView(in navigation: UINavigationController) -> UIView {
        let top = navigation.topViewController
        let page = (top as? UITabBarController)?.selectedViewController ?? top
        // 回到前台时，已加载的页面可能尚未挂到导航视图，不能跨视图层级建立约束。
        guard let view = page?.viewIfLoaded, view.isDescendant(of: navigation.view) else {
            return navigation.view
        }
        return view
    }

    func show(in navigation: UINavigationController) {
        accessibilityIdentifier = "clipboard-link-prompt"
        configureBackground()
        let label = UILabel()
        label.text = AppL10n.text("复制了 NodeSeek 链接？")
        label.numberOfLines = 0
        label.font = AppTypography.font(.subheadline)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: AppL10n.text("关闭")) { [weak self] _ in
                self?.dismiss()
                return true
            }
        ]

        let hint = UILabel()
        hint.text = AppL10n.text("如需关闭，请前往「设置 › 帖子与私信」")
        hint.numberOfLines = 0
        hint.font = AppTypography.font(.caption2)
        // 深色卡片底色较亮，小字相应提亮。
        hint.textColor = UIColor { $0.userInterfaceStyle == .dark ? .white.withAlphaComponent(0.75) : .secondaryLabel }
        // 高于标题的抗拉伸优先级，让提示变宽来保持一行，屏幕放不下时才换行。
        hint.setContentCompressionResistancePriority(UILayoutPriority(500), for: .horizontal)
        let texts = UIStackView(arrangedSubviews: [label, hint])
        texts.axis = .vertical
        texts.spacing = 2
        row.addArrangedSubview(texts)
        installPasteButton()
        row.alignment = .center
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        translatesAutoresizingMaskIntoConstraints = false
        navigation.view.addSubview(self)

        let page = Self.visiblePageView(in: navigation).safeAreaLayoutGuide
        let container = navigation.view.safeAreaLayoutGuide
        // 键盘收起时，这条参考线就是底部安全区；弹出时提示随键盘上移。
        let keyboard = navigation.view.keyboardLayoutGuide
        // 切到其他页面后，系统会移除与原页面的约束，靠下面两条低优先级约束留在底部居中。
        let fallbackBottom = bottomAnchor.constraint(equalTo: keyboard.topAnchor, constant: -Layout.bottomClearance)
        fallbackBottom.priority = .defaultLow
        let fallbackCenter = centerXAnchor.constraint(equalTo: container.centerXAnchor)
        fallbackCenter.priority = .defaultLow
        let pageCenter = centerXAnchor.constraint(equalTo: page.centerXAnchor)
        pageCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            pageCenter, fallbackCenter, fallbackBottom,
            bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor, constant: -Layout.bottomClearance),
            bottomAnchor.constraint(lessThanOrEqualTo: keyboard.topAnchor, constant: -Layout.bottomClearance),
            leadingAnchor.constraint(greaterThanOrEqualTo: page.leadingAnchor, constant: 16),
            trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -16),
            leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
            trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        UIAccessibility.post(notification: .announcement, argument: [label.text, hint.text].compactMap { $0 }.joined(separator: "\n"))

        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.alpha = 1
            self.transform = .identity
        }
        if !UIAccessibility.isVoiceOverRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.dismiss()
            }
        }
    }

    /// 浅色靠投影浮起来。深色里投影不明显，底色要比 Tab 栏和发帖按钮更亮，再加一圈高光边。
    private func configureBackground() {
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .systemGray4 : .systemBackground }
        layer.cornerRadius = Layout.cornerRadius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 8)
        layer.shadowRadius = 20
        layer.borderWidth = 0.5
        updateLayerColors()
    }

    private func updateLayerColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        layer.shadowOpacity = isDark ? 0.7 : 0.22
        let border = isDark ? UIColor.white.withAlphaComponent(0.22) : UIColor.separator.resolvedColor(with: traitCollection)
        layer.borderColor = border.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Layout.cornerRadius).cgPath
    }

    private func dismiss() {
        guard superview != nil, isUserInteractionEnabled else { return }
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.alpha = 0
            self.transform = CGAffineTransform(translationX: 0, y: self.transform.ty + 24)
        } completion: { _ in
            self.removeFromSuperview()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss()
        return true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let distance = max(0, pan.translation(in: superview).y)
        switch pan.state {
        case .changed:
            transform = CGAffineTransform(translationX: 0, y: distance)
        case .ended where distance > Layout.dismissDistance || pan.velocity(in: superview).y > Layout.dismissVelocity:
            dismiss()
        case .ended, .cancelled, .failed:
            guard isUserInteractionEnabled else { return }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = .identity
            }
        default:
            break
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard row.arrangedSubviews.count > 1,
              traitCollection.hasDifferentColorAppearance(comparedTo: previous) else { return }
        updateLayerColors()
        // 系统粘贴按钮只在创建时取色，深浅色切换后要重建。
        row.arrangedSubviews.last?.removeFromSuperview()
        installPasteButton()
    }

    private func installPasteButton() {
        let paste = pasteButton()
        paste.accessibilityIdentifier = "clipboard-link-paste"
        paste.setContentCompressionResistancePriority(.required, for: .horizontal)
        // UIPasteControl 首次布局时固有宽度可能为 0，先为「粘贴」留出空间。
        paste.widthAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        paste.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        row.addArrangedSubview(paste)
    }

    private func pasteButton() -> UIControl {
        if #available(iOS 16.0, *) {
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.url.identifier, UTType.text.identifier])
            let configuration = UIPasteControl.Configuration()
            configuration.displayMode = .labelOnly
            configuration.cornerStyle = .capsule
            configuration.baseBackgroundColor = .label
            configuration.baseForegroundColor = .systemBackground
            let control = UIPasteControl(configuration: configuration)
            control.target = self
            return control
        }

        // iOS 15 没有系统粘贴按钮，只在用户点按后取值。
        var configuration = UIButton.Configuration.filled()
        configuration.title = AppL10n.text("粘贴")
        configuration.setTitleFont(AppTypography.font(.body))
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        return UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.onPaste?(UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? "")
        })
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first else { return }
        let complete: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor [weak self] in self?.onPaste?(text) }
        }
        if provider.canLoadObject(ofClass: NSURL.self) {
            provider.loadObject(ofClass: NSURL.self) { value, _ in
                let text = (value as? URL)?.absoluteString ?? ""
                complete(text)
            }
        } else {
            provider.loadObject(ofClass: NSString.self) { value, _ in
                let text = value as? String ?? ""
                complete(text)
            }
        }
    }
}
