import UIKit

/// 空态内容。外部决定显示时机、位置、文案和按钮行为。
@MainActor
final class EmptyStateView: UIView {
    enum ActionStyle {
        case primary
        case secondary
    }

    private let stack = UIStackView()
    private var icon: UIImageView?
    private var symbolName: String?
    private(set) var titleLabel: UILabel?
    private(set) var messageLabel: UILabel?
    private(set) var button: UIButton?
    private lazy var centerConstraint = stack.centerYAnchor.constraint(equalTo: centerYAnchor)

    /// 页面按其导航栏、标签栏和内容区域决定偏移。
    var verticalOffset: CGFloat {
        get { centerConstraint.constant }
        set { centerConstraint.constant = newValue }
    }

    convenience init(message: String, action: UIAction? = nil) {
        self.init(frame: .zero)
        let label = addMessage(message)
        if let action { addButton(action, style: .primary, below: label) }
    }

    convenience init(
        symbol: String,
        title: String,
        message: String? = nil,
        action: UIAction? = nil,
        actionStyle: ActionStyle = .primary
    ) {
        self.init(frame: .zero)
        let icon = UIImageView()
        icon.isAccessibilityElement = false
        icon.accessibilityElementsHidden = true
        stack.addArrangedSubview(icon)
        stack.setCustomSpacing(14, after: icon)
        self.icon = icon
        setSymbol(symbol)
        let label = makeLabel(title, color: .label)
        label.font = AppTypography.font(.headline)
        label.accessibilityTraits.insert(.header)
        titleLabel = label
        if let message { addMessage(message) }
        if let action { addButton(action, style: actionStyle, below: messageLabel ?? label) }
    }

    private override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        centerConstraint.priority = .defaultHigh - 1
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerConstraint,
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts),
                                               name: AppTextSizeSettings.didChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // 翻页、刷新及账号变化时复用原有控件和回调。
    func update(symbol: String, title: String, message: String? = nil, actionTitle: String? = nil) {
        setSymbol(symbol)
        titleLabel?.text = title
        if let message, messageLabel == nil { addMessage(message) }
        messageLabel?.text = message
        messageLabel?.isHidden = message?.isEmpty != false
        button?.configuration?.title = actionTitle
        button?.isHidden = actionTitle == nil
        if let titleLabel, button != nil {
            stack.setCustomSpacing(messageLabel?.isHidden == false ? 6 : 20, after: titleLabel)
        }
    }

    private func setSymbol(_ name: String) {
        guard name != symbolName else { return }
        symbolName = name
        let configuration = UIImage.SymbolConfiguration(pointSize: 38, weight: .regular)
            .applying(UIImage.SymbolConfiguration(hierarchicalColor: .secondaryLabel))
        icon?.image = UIImage(systemName: name, withConfiguration: configuration)
        icon?.isHidden = icon?.image == nil
    }

    private func makeLabel(_ text: String, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 0
        if button == nil {
            stack.addArrangedSubview(label)
        } else {
            stack.insertArrangedSubview(label, at: stack.arrangedSubviews.count - 1)
        }
        return label
    }

    @discardableResult
    private func addMessage(_ message: String) -> UILabel {
        let label = makeLabel(message, color: .secondaryLabel)
        label.font = AppTypography.font(.subheadline)
        label.isHidden = message.isEmpty
        messageLabel = label
        if button != nil { stack.setCustomSpacing(20, after: label) }
        return label
    }

    private func addButton(_ action: UIAction, style: ActionStyle, below label: UILabel) {
        var config: UIButton.Configuration
        switch style {
        case .primary:
            config = .filled()
            config.cornerStyle = .capsule
            config.baseBackgroundColor = .label
            config.baseForegroundColor = .systemBackground
            config.contentInsets = .init(top: 10, leading: 22, bottom: 10, trailing: 22)
            config.setTitleFont(AppTypography.font(basePointSize: 16, weight: .semibold))
        case .secondary:
            config = .tinted()
            config.baseBackgroundColor = .secondarySystemFill
            config.baseForegroundColor = .label
            config.setTitleFont(AppTypography.font(.body))
        }
        config.imagePadding = 6
        config.titleAlignment = .center
        config.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration: config, primaryAction: action)
        button.titleLabel?.textAlignment = .center
        let minimum = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimum.priority = .defaultHigh
        minimum.isActive = true
        stack.setCustomSpacing(20, after: label)
        stack.addArrangedSubview(button)
        self.button = button
    }

    @objc private func refreshFonts() {
        titleLabel?.font = AppTypography.font(.headline)
        messageLabel?.font = AppTypography.font(.subheadline)
        button?.setNeedsUpdateConfiguration()
    }

    // 空白处的下拉刷新与点按收键盘仍然由外部列表响应。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let button, !button.isHidden else { return false }
        return button.point(inside: convert(point, to: button), with: event)
    }
}
