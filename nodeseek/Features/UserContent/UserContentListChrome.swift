//
//  UserContentListChrome.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import UIKit

nonisolated enum UserContentL10n {
    static func text(_ key: String, bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: key, value: key, table: "UserContent")
    }
}

/// 列表为空时的说明：图标 + 标题 + 一句引导。
final class UserContentEmptyView: UIStackView {
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()

    init(symbolName: String, title: String, message: String, accessibilityIdentifier: String) {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 8
        isUserInteractionEnabled = false
        isHidden = true
        self.accessibilityIdentifier = accessibilityIdentifier
        translatesAutoresizingMaskIntoConstraints = false

        let imageView = UIImageView(image: UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle, scale: .large)
        ))
        imageView.tintColor = .tertiaryLabel
        imageView.adjustsImageSizeForAccessibilityContentSizeCategory = true
        imageView.isAccessibilityElement = false

        titleLabel.text = title
        titleLabel.font = AppTypography.font(.headline)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        messageLabel.text = message
        messageLabel.font = AppTypography.font(.subheadline)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        addArrangedSubview(imageView)
        setCustomSpacing(14, after: imageView)
        addArrangedSubview(titleLabel)
        addArrangedSubview(messageLabel)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private(set) var actionButton: UIButton?

    func addActionButton(_ button: UIButton) {
        actionButton = button
        addArrangedSubview(button)
        isUserInteractionEnabled = true
    }

    // 只有按钮接收触摸，空态文案和留白上的手势仍交给下方列表。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let button = actionButton, !button.isHidden else { return false }
        return button.point(inside: convert(point, to: button), with: event)
    }

    func update(title: String, message: String) {
        titleLabel.text = title
        messageLabel.text = message
        messageLabel.isHidden = message.isEmpty
    }
}

enum UserContentDisplayMode {
    case content
    case skeleton
    case firstPageError
}

final class UserContentErrorView: UIStackView {
    let messageLabel = UILabel()
    private let titleLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    var onRetry: (() -> Void)?

    init(accessibilityIdentifier: String) {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 10
        isHidden = true
        self.accessibilityIdentifier = accessibilityIdentifier
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = UserContentL10n.text("加载失败")
        titleLabel.textColor = ReadingColors.text

        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = UserContentL10n.text("重试")
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = AppTypography.font(.body)
            return outgoing
        }
        retryButton.configuration = configuration
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        addArrangedSubview(titleLabel)
        addArrangedSubview(messageLabel)
        addArrangedSubview(retryButton)
        updateTextSize()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 常驻页面（如通知）在 App 字号变化后调用
    func updateTextSize() {
        titleLabel.font = AppTypography.font(.headline)
        messageLabel.font = AppTypography.font(.subheadline)
        retryButton.setNeedsUpdateConfiguration()
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}

final class UserContentFooterView: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startAnimating() {
        indicator.startAnimating()
    }

    func stopAnimating() {
        indicator.stopAnimating()
    }
}
