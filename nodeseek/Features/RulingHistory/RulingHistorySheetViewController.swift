import UIKit

/// 半屏展示某位用户近 90 天的公开管理记录。
final class RulingHistorySheetViewController: UIViewController {
    var onOpenLink: ((URL) -> Void)?

    private let uid: Int
    private let name: String
    private let avatarURL: URL?
    private let client: RulingHistoryClient
    private let subtitle = UILabel()
    private let scrollView = UIScrollView()
    private let content = UIStackView()
    private var loadTask: Task<Void, Never>?

    static let rulingPageURL = URL(string: "https://www.nodeseek.com/ruling")!

    init(uid: Int, name: String, avatarURL: URL?, client: RulingHistoryClient = .shared) {
        self.uid = uid
        self.name = name
        self.avatarURL = avatarURL
        self.client = client
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "ruling-history-sheet"
        let header = makeHeader()
        let divider = UIView()
        divider.backgroundColor = .separator
        content.axis = .vertical
        content.spacing = 10
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 24, trailing: 16)
        scrollView.alwaysBounceVertical = true
        scrollView.addSubview(content)
        for item in [header, divider, scrollView] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),
            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
        load()
    }

    // MARK: - 数据

    private func load() {
        loadTask?.cancel()
        showLoading()
        let uid = uid
        let client = client
        loadTask = Task { [weak self] in
            do {
                let response = try await client.history(uid: uid)
                guard !Task.isCancelled else { return }
                self?.show(response)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showError(error as? RulingHistoryClient.Failure ?? .unavailable)
            }
        }
    }

    private func reset() {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
    }

    private func showLoading() {
        reset()
        subtitle.text = RulingHistoryStrings.text("title")
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        indicator.accessibilityLabel = RulingHistoryStrings.text("loading")
        indicator.heightAnchor.constraint(equalToConstant: 120).isActive = true
        content.addArrangedSubview(indicator)
    }

    private func show(_ response: RulingHistoryResponse) {
        reset()
        guard !response.items.isEmpty else {
            subtitle.text = RulingHistoryStrings.text("title")
            let since = response.coverageSince.map { Self.dayFormatter.string(from: $0) } ?? "-"
            content.addArrangedSubview(makeState(
                symbol: "magnifyingglass", title: RulingHistoryStrings.text("empty-title"),
                message: String(format: RulingHistoryStrings.text("empty-message"), since),
                buttonTitle: RulingHistoryStrings.text("open-site"), prominent: false
            ) { [weak self] in self?.onOpenLink?(Self.rulingPageURL) })
            let about = makeAboutButton()
            let row = UIStackView(arrangedSubviews: [about])
            row.axis = .vertical
            row.alignment = .center
            content.addArrangedSubview(row)
            return
        }
        subtitle.text = String(format: RulingHistoryStrings.text("summary"), response.items.count)
        for record in response.items {
            content.addArrangedSubview(makeCard(record))
        }
        content.addArrangedSubview(makeFooter(response))
    }

    private func showError(_ failure: RulingHistoryClient.Failure) {
        reset()
        subtitle.text = RulingHistoryStrings.text("title")
        content.addArrangedSubview(makeState(
            symbol: "arrow.clockwise", title: RulingHistoryStrings.text("error-title"),
            message: RulingHistoryStrings.text(failure == .rateLimited ? "rate-limited" : "error-message"),
            buttonTitle: RulingHistoryStrings.text("retry"), prominent: true
        ) { [weak self] in self?.load() })
    }

    // MARK: - 视图

    private func makeHeader() -> UIView {
        let avatar = UIImageView()
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 20
        avatar.backgroundColor = .secondarySystemBackground
        avatar.widthAnchor.constraint(equalToConstant: 40).isActive = true
        avatar.heightAnchor.constraint(equalToConstant: 40).isActive = true
        if let avatarURL {
            AvatarImageLoader.shared.loadAvatar(into: avatar, postID: "ruling-\(uid)", avatarURL: avatarURL)
        }
        let title = UILabel()
        title.text = name
        title.font = AppTypography.font(.headline)
        title.textColor = .label
        title.numberOfLines = 0
        subtitle.font = AppTypography.font(.subheadline)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [title, subtitle])
        texts.axis = .vertical
        texts.spacing = 2
        let close = UIButton(type: .close)
        close.accessibilityIdentifier = "ruling-history-close"
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        close.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [avatar, texts, close])
        row.alignment = .center
        row.spacing = 10
        return row
    }

    private func makeCard(_ record: RulingRecord) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
        stack.backgroundColor = .secondarySystemGroupedBackground
        stack.layer.cornerRadius = 12
        stack.layer.cornerCurve = .continuous
        stack.accessibilityIdentifier = "ruling-history-record-\(record.id)"

        let date = label(Self.dateFormatter.string(from: record.createdAt), style: .footnote, color: .secondaryLabel)
        let relative = label(Self.relativeFormatter.localizedString(for: record.createdAt, relativeTo: Date()),
                             style: .footnote, color: .secondaryLabel)
        relative.textAlignment = .natural
        relative.setContentHuggingPriority(.required, for: .horizontal)
        relative.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [date, UIView(), relative])
        top.spacing = 8
        stack.addArrangedSubview(top)

        let chips = record.chips
        if !chips.isEmpty {
            let flow = RulingChipFlowView()
            chips.forEach { flow.addChip(text: Self.text(for: $0), isAlert: Self.isAlert($0)) }
            stack.addArrangedSubview(flow)
        }
        if let reason = record.reason, !reason.isEmpty {
            stack.addArrangedSubview(label(reason, style: .body, color: .label))
        }
        let extras = record.extraActions
        if !extras.isEmpty {
            stack.addArrangedSubview(label(extras.joined(separator: "\n"), style: .subheadline, color: .secondaryLabel))
        }
        stack.addArrangedSubview(makeSourceRow(record))
        return stack
    }

    private func makeSourceRow(_ record: RulingRecord) -> UIView {
        let text: String
        if let floor = record.floor, floor > 0, record.postURL != nil {
            text = String(format: RulingHistoryStrings.text("admin-floor"), record.admin, floor)
        } else if record.postURL != nil {
            text = String(format: RulingHistoryStrings.text("admin-post"), record.admin)
        } else {
            text = String(format: RulingHistoryStrings.text("admin"), record.admin)
        }
        guard let url = record.postURL else {
            return label(text, style: .footnote, color: .secondaryLabel)
        }
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = .secondaryLabel
        configuration.titleAlignment = .leading
        configuration.attributedTitle = AttributedString(text, attributes: AttributeContainer([
            .font: AppTypography.font(.footnote)
        ]))
        configuration.image = UIImage(systemName: "chevron.forward",
                                      withConfiguration: UIImage.SymbolConfiguration(font: AppTypography.font(.caption2)))
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        button.titleLabel?.numberOfLines = 0
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        button.accessibilityIdentifier = "ruling-history-open-post-\(record.id)"
        button.addAction(UIAction { [weak self] _ in self?.onOpenLink?(url) }, for: .touchUpInside)
        return button
    }

    private func makeFooter(_ response: RulingHistoryResponse) -> UIView {
        let updated = response.updatedAt.map { Self.dateFormatter.string(from: $0) } ?? "-"
        let note = label(String(format: RulingHistoryStrings.text("coverage"), updated),
                         style: .caption1, color: .secondaryLabel)
        let open = linkButton(RulingHistoryStrings.text("open-site"), identifier: "ruling-history-open-site") { [weak self] in
            self?.onOpenLink?(Self.rulingPageURL)
        }
        let links = UIStackView(arrangedSubviews: [makeAboutButton(), open])
        links.spacing = 20
        let stack = UIStackView(arrangedSubviews: [note, links])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 2, bottom: 0, trailing: 2)
        return stack
    }

    private func linkButton(_ title: String, identifier: String, color: UIColor = .label,
                            action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = color
        configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: AppTypography.font(.footnote),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]))
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityIdentifier = identifier
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    /// 说明数据来源与采集频率，打消「会不会给 NodeSeek 添负担」的疑虑。
    private func makeAboutButton() -> UIButton {
        linkButton(RulingHistoryStrings.text("about"), identifier: "ruling-history-about", color: .secondaryLabel) { [weak self] in
            guard let self else { return }
            let about = RulingHistoryAboutViewController()
            about.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            present(about, animated: true)
        }
    }

    private func makeState(symbol: String, title: String, message: String, buttonTitle: String,
                           prominent: Bool, action: @escaping () -> Void) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol,
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)))
        icon.tintColor = .secondaryLabel
        icon.isAccessibilityElement = false
        let titleLabel = label(title, style: .headline, color: .label)
        let messageLabel = label(message, style: .subheadline, color: .secondaryLabel)
        for item in [titleLabel, messageLabel] { item.textAlignment = .center }
        var configuration = prominent ? UIButton.Configuration.filled() : UIButton.Configuration.bordered()
        configuration.cornerStyle = .capsule
        // 主题为黑白：主按钮用反色，次按钮用浅灰底。
        configuration.baseBackgroundColor = prominent ? .label : .tertiarySystemFill
        configuration.baseForegroundColor = prominent ? .systemBackground : .label
        configuration.contentInsets = .init(top: 10, leading: 20, bottom: 10, trailing: 20)
        configuration.attributedTitle = AttributedString(buttonTitle, attributes: AttributeContainer([
            .font: AppTypography.font(.body)
        ]))
        let button = UIButton(configuration: configuration)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityIdentifier = "ruling-history-state-action"
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, messageLabel, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.setCustomSpacing(16, after: messageLabel)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 36, leading: 16, bottom: 24, trailing: 16)
        return stack
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = AppTypography.font(style)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    // MARK: - 格式

    static func text(for chip: RulingRecord.Chip) -> String {
        switch chip {
        case .suspend(let days): return String(format: RulingHistoryStrings.text("suspend"), days)
        case .unsuspend: return RulingHistoryStrings.text("unsuspend")
        case .coin(let value): return String(format: RulingHistoryStrings.text("coin"), signed(value))
        case .stardust(let value): return String(format: RulingHistoryStrings.text("stardust"), signed(value))
        }
    }

    private static func isAlert(_ chip: RulingRecord.Chip) -> Bool {
        if case .suspend = chip { return true }
        return false
    }

    private static func signed(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.positivePrefix = formatter.plusSign
        formatter.zeroSymbol = "0"
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()
}

/// 记录标签按可用宽度自动换行，最大字号下也不会挤出卡片。
final class RulingChipFlowView: UIView {
    private let spacing: CGFloat = 6
    private var chips: [RulingChipLabel] = []

    func addChip(text: String, isAlert: Bool) {
        let chip = RulingChipLabel(text: text, isAlert: isAlert)
        chips.append(chip)
        addSubview(chip)
        invalidateIntrinsicContentSize()
    }

    private func frames(for width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        return chips.map { chip in
            let size = chip.intrinsicContentSize
            let w = min(size.width, max(1, width))
            if x > 0, x + w > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            defer { x += w + spacing; lineHeight = max(lineHeight, size.height) }
            return CGRect(x: x, y: y, width: w, height: size.height)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (chip, frame) in zip(chips, frames(for: bounds.width)) { chip.frame = frame }
        let height = frames(for: bounds.width).last?.maxY ?? 0
        if abs(height - intrinsicContentSize.height) > 0.5 { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: CGSize {
        let width = bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude
        return CGSize(width: UIView.noIntrinsicMetric, height: frames(for: width).last?.maxY ?? 0)
    }
}

final class RulingChipLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
    private let isAlert: Bool

    init(text: String, isAlert: Bool) {
        self.isAlert = isAlert
        super.init(frame: .zero)
        self.text = text
        font = AppTypography.font(.caption1)
        textColor = isAlert ? .systemRed : .label
        layer.cornerRadius = 4
        layer.borderWidth = 1
        applyBorder()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyBorder() {
        layer.borderColor = (isAlert ? UIColor.systemRed : UIColor.separator).resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyBorder()
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

/// 「数据是怎么来的」说明：采集频率、数据量、对 NodeSeek 的影响和联系方式。
final class RulingHistoryAboutViewController: UIViewController {
    var onOpenLink: ((URL) -> Void)?
    static let feedbackURL = URL(string: "https://github.com/tyrad/nodeseek/issues")!

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "ruling-history-about-sheet"
        let title = UILabel()
        title.text = RulingHistoryStrings.text("about-title")
        title.font = AppTypography.font(.headline)
        title.textColor = .label
        title.numberOfLines = 0
        let close = UIButton(type: .close)
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        close.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [title, close])
        header.alignment = .center

        let paragraphs = ["about-schedule", "about-size", "about-load", "about-privacy", "about-contact"].map { key -> UILabel in
            let label = UILabel()
            label.text = RulingHistoryStrings.text(key)
            label.font = AppTypography.font(.subheadline)
            label.textColor = key == "about-contact" ? .secondaryLabel : .label
            label.numberOfLines = 0
            return label
        }
        var configuration = UIButton.Configuration.bordered()
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = .tertiarySystemFill
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .init(top: 10, leading: 20, bottom: 10, trailing: 20)
        configuration.attributedTitle = AttributedString(RulingHistoryStrings.text("about-feedback"), attributes: AttributeContainer([
            .font: AppTypography.font(.body)
        ]))
        let feedback = UIButton(configuration: configuration)
        feedback.accessibilityIdentifier = "ruling-history-feedback"
        feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        feedback.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let open = onOpenLink
            dismiss(animated: true) { open?(Self.feedbackURL) }
        }, for: .touchUpInside)

        let body = UIStackView(arrangedSubviews: paragraphs + [feedback])
        body.axis = .vertical
        body.alignment = .leading
        body.spacing = 12
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.addSubview(body)
        for item in [header, scroll, body] as [UIView] { item.translatesAutoresizingMaskIntoConstraints = false }
        view.addSubview(header)
        view.addSubview(scroll)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }
}
