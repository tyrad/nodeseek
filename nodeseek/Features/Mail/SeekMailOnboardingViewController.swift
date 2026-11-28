import UIKit

/// 首次进入邮箱的授权引导：先登录 SeekMail 网页，再用登录会话一键创建 API Key。
/// 两种凭据缺一时仍可进入邮箱，缺的那项在用到时再提示。
final class SeekMailOnboardingViewController: UIViewController {
    /// 用户选择只用网页授权时记住，下次直接进邮件列表。
    enum Preference {
        private static let key = "seekMail.onboarding.skipKey"
        static var skippedKey: Bool {
            get { UserDefaults.standard.bool(forKey: key) }
            set { UserDefaults.standard.set(newValue, forKey: key) }
        }
    }

    /// App 日常需要的权限；写信和新建邮箱由用户选择。
    static let requiredScopes = ["mail:read", "mail:manage", "mailbox:read", "folder:read", "folder:write",
                                 "tag:read", "tag:write", "attachment:read", "storage:read"]

    var login: (() -> Void)?
    var pasteKey: (() -> Void)?
    var skip: (() -> Void)?
    /// 新 Key 已验证并保存后调用。
    var finished: (() -> Void)?

    private let keyStore: SeekMailAPIKeyStoring
    private let session = SeekMailSiteSession.shared
    private var account: String?
    private var checking = false
    private var creating = false
    private var checkTask: Task<Void, Never>?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let loginStep = StepView(number: 1)
    private let keyStep = StepView(number: 2)
    private let loginButton = UIButton(type: .system)
    private let createButton = UIButton(type: .system)
    private let sendSwitch = UISwitch()
    private let createMailboxSwitch = UISwitch()
    private let scopeStack = UIStackView()
    private let errorLabel = UILabel()
    private let pasteButton = UIButton(type: .system)
    private let skipButton = UIButton(type: .system)

    init(keyStore: SeekMailAPIKeyStoring) {
        self.keyStore = keyStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { checkTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "seek-mail-onboarding"
        setupLayout()
        NotificationCenter.default.addObserver(self, selector: #selector(fontChanged),
                                               name: AppTextSizeSettings.didChangeNotification, object: nil)
        render()
        refreshLogin()
    }

    @objc private func fontChanged() { applyFonts(); render() }

    /// 从网页授权返回后重新确认登录状态。
    func refreshLogin() {
        checkTask?.cancel()
        checking = true
        render()
        checkTask = Task { [weak self] in
            guard let self else { return }
            let profile = try? await session.request("user/profile") as? SeekMailSiteSession.Record
            guard !Task.isCancelled else { return }
            checking = false
            account = profile.map { ($0["username"] as? String) ?? SeekMailL10n.text("已登录") }
            render()
        }
    }

    // MARK: - 布局

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        let area = view.safeAreaLayoutGuide
        let readable = view.readableContentGuide
        let width = stack.widthAnchor.constraint(equalTo: readable.widthAnchor)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: area.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
            width
        ])

        let icon = UIImageView(image: UIImage(systemName: "at"))
        icon.tintColor = .systemBackground
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .bold)
        icon.backgroundColor = .label
        icon.layer.cornerRadius = 16
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64)])
        icon.isAccessibilityElement = false
        let title = UILabel()
        title.tag = 1
        title.text = SeekMailL10n.text("连接 SeekMail")
        title.accessibilityTraits = .header
        let subtitle = UILabel()
        subtitle.tag = 2
        subtitle.text = SeekMailL10n.text("两步完成，之后收发邮件、切换邮箱和管理都在 App 里完成。")
        subtitle.textColor = .secondaryLabel
        for label in [title, subtitle] {
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        let hero = UIStackView(arrangedSubviews: [icon, title, subtitle])
        hero.axis = .vertical
        hero.alignment = .center
        hero.spacing = 10
        hero.setCustomSpacing(16, after: icon)
        stack.addArrangedSubview(hero)
        stack.setCustomSpacing(24, after: hero)

        loginStep.title = SeekMailL10n.text("登录 SeekMail")
        loginStep.detail = SeekMailL10n.text("用 NodeSeek 账号授权。草稿、已发送、文件夹、转让和共享需要它。")
        configurePrimary(loginButton, title: SeekMailL10n.text("使用 NodeSeek 登录"), id: "seek-mail-onboarding-login") { [weak self] in
            self?.login?()
        }
        loginStep.body.addArrangedSubview(loginButton)
        stack.addArrangedSubview(loginStep)

        keyStep.title = SeekMailL10n.text("创建 API Key")
        scopeStack.axis = .vertical
        scopeStack.spacing = 4
        sendSwitch.isOn = true
        // App 主题是黑白，开关不用系统绿
        sendSwitch.onTintColor = .label
        createMailboxSwitch.onTintColor = .label
        sendSwitch.accessibilityIdentifier = "seek-mail-onboarding-scope-send"
        createMailboxSwitch.isOn = false
        createMailboxSwitch.accessibilityIdentifier = "seek-mail-onboarding-scope-create"
        scopeStack.addArrangedSubview(scopeRow(SeekMailL10n.text("读取、整理邮件和文件夹"), toggle: nil))
        scopeStack.addArrangedSubview(scopeRow(SeekMailL10n.text("写信和回复"), toggle: sendSwitch))
        scopeStack.addArrangedSubview(scopeRow(SeekMailL10n.text("新建邮箱（可能消耗星辰）"), toggle: createMailboxSwitch))
        keyStep.body.addArrangedSubview(scopeStack)
        configurePrimary(createButton, title: SeekMailL10n.text("创建并完成"), id: "seek-mail-onboarding-create") { [weak self] in
            self?.createKey()
        }
        keyStep.body.addArrangedSubview(createButton)
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.accessibilityIdentifier = "seek-mail-onboarding-error"
        keyStep.body.addArrangedSubview(errorLabel)
        stack.addArrangedSubview(keyStep)

        configureSecondary(pasteButton, title: SeekMailL10n.text("已有 Key？直接粘贴"), id: "seek-mail-onboarding-paste") { [weak self] in
            self?.pasteKey?()
        }
        configureSecondary(skipButton, title: SeekMailL10n.text("先跳过，只用网页授权"), id: "seek-mail-onboarding-skip") { [weak self] in
            Preference.skippedKey = true
            self?.skip?()
        }
        stack.addArrangedSubview(pasteButton)
        stack.addArrangedSubview(skipButton)
        applyFonts()
    }

    private func scopeRow(_ text: String, toggle: UISwitch?) -> UIView {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.tag = 3
        let row = UIStackView(arrangedSubviews: [label])
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        if let toggle {
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.accessibilityLabel = text
            row.addArrangedSubview(toggle)
        } else {
            let check = UIImageView(image: UIImage(systemName: "checkmark"))
            check.tintColor = .secondaryLabel
            check.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(check)
            row.accessibilityLabel = text
            row.isAccessibilityElement = true
        }
        return row
    }

    private func configurePrimary(_ button: UIButton, title: String, id: String, action: @escaping () -> Void) {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .capsule
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        button.configuration = configuration
        button.accessibilityIdentifier = id
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func configureSecondary(_ button: UIButton, title: String, id: String, action: @escaping () -> Void) {
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.title = title
        button.configuration = configuration
        button.accessibilityIdentifier = id
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func applyFonts() {
        func walk(_ view: UIView) {
            if let label = view as? UILabel {
                switch label.tag {
                case 1: label.font = SeekMailFont.of(.title1, weight: .bold)
                case 2: label.font = SeekMailFont.of(.subheadline)
                case 3: label.font = SeekMailFont.of(.subheadline)
                default: break
                }
            }
            view.subviews.forEach(walk)
        }
        walk(stack)
        errorLabel.font = SeekMailFont.of(.footnote)
        for button in [loginButton, createButton] {
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var next = attributes
                next.font = SeekMailFont.of(.body, weight: .semibold)
                return next
            }
        }
        for button in [pasteButton, skipButton] {
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var next = attributes
                next.font = SeekMailFont.of(.subheadline)
                return next
            }
        }
        loginStep.applyFonts()
        keyStep.applyFonts()
    }

    private func render() {
        let loggedIn = account != nil
        loginStep.state = loggedIn ? .done : .active
        loginStep.trailing = account
        loginStep.detailHidden = loggedIn
        loginButton.isHidden = loggedIn
        loginButton.configuration?.showsActivityIndicator = checking
        loginButton.isEnabled = !checking
        keyStep.state = loggedIn ? .active : .waiting
        keyStep.detail = loggedIn
            ? SeekMailL10n.text("Key 以「NodeSeek iOS」命名，只保存在本机钥匙串，可随时在设置或 seek.li 吊销。")
            : SeekMailL10n.text("登录后一键创建，用于收信、未读提醒和新建邮箱。")
        scopeStack.isHidden = !loggedIn
        createButton.isHidden = !loggedIn
        createButton.configuration?.showsActivityIndicator = creating
        createButton.isEnabled = !creating
        errorLabel.isHidden = errorLabel.text?.isEmpty ?? true
        skipButton.isHidden = !loggedIn
    }

    // MARK: - 创建 Key

    private func createKey() {
        guard !creating else { return }
        creating = true
        errorLabel.text = nil
        render()
        var scopes = Self.requiredScopes
        if sendSwitch.isOn { scopes.append("mail:send") }
        if createMailboxSwitch.isOn { scopes.append("mailbox:write") }
        Task { [weak self] in
            guard let self else { return }
            defer { creating = false; render() }
            var created: SeekMailSiteSession.Record?
            do {
                let value = try await session.request("api-keys", method: "POST",
                                                      body: ["name": SeekMailL10n.text("NodeSeek iOS"), "scopes": scopes])
                created = value as? SeekMailSiteSession.Record
                guard let raw = created?["key"] as? String else { throw URLError(.cannotParseResponse) }
                let key = SeekMailAPIKeyStore.normalized(raw)
                _ = try await SeekMailProvider<SeekMailAPI>(apiKey: { key }).mailboxes()
                guard keyStore.save(apiKey: key) else {
                    throw SeekMailSiteSession.Failure(message: SeekMailL10n.text("Key 已创建，但没能保存到本机钥匙串，请重试"))
                }
                finished?()
            } catch {
                // 没保存成功的 Key 用不上，删掉免得在网页里留下无主的 Key。
                if let id = created?.mailID { _ = try? await session.request("api-keys/\(id)", method: "DELETE") }
                errorLabel.text = (error as? SeekMailError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

/// 引导里的一步：左侧序号或对勾，右侧标题、说明和操作。
private final class StepView: UIView {
    enum State { case waiting, active, done }
    var title: String? { didSet { titleLabel.text = title } }
    var detail: String? { didSet { detailLabel.text = detail } }
    var trailing: String? { didSet { trailingLabel.text = trailing; trailingLabel.isHidden = trailing == nil } }
    var detailHidden = false { didSet { detailLabel.isHidden = detailHidden } }
    var state: State = .waiting { didSet { applyState() } }
    let body = UIStackView()
    private let number: Int
    private let badge = UILabel()
    private let titleLabel = UILabel()
    private let trailingLabel = UILabel()
    private let detailLabel = UILabel()

    init(number: Int) {
        self.number = number
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        badge.textAlignment = .center
        badge.layer.cornerRadius = 14
        badge.layer.borderWidth = 1.5
        badge.clipsToBounds = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 0
        trailingLabel.textColor = .secondaryLabel
        trailingLabel.isHidden = true
        trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        let heading = UIStackView(arrangedSubviews: [titleLabel, trailingLabel])
        heading.spacing = 8
        heading.alignment = .firstBaseline
        body.axis = .vertical
        body.spacing = 10
        body.addArrangedSubview(heading)
        body.addArrangedSubview(detailLabel)
        body.setCustomSpacing(4, after: heading)
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        addSubview(body)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            body.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
        applyFonts()
        applyState()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyFonts() {
        badge.font = SeekMailFont.system(14, weight: .semibold)
        titleLabel.font = SeekMailFont.of(.headline)
        trailingLabel.font = SeekMailFont.of(.footnote)
        detailLabel.font = SeekMailFont.of(.footnote)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyState()
    }

    private func applyState() {
        badge.text = state == .done ? "✓" : String(number)
        badge.backgroundColor = state == .done ? .label : .clear
        badge.textColor = state == .done ? .systemBackground : state == .waiting ? .secondaryLabel : .label
        badge.layer.borderColor = (state == .waiting ? UIColor.secondaryLabel : UIColor.label).resolvedColor(with: traitCollection).cgColor
        alpha = state == .waiting ? 0.6 : 1
        accessibilityElements = [titleLabel, trailingLabel, detailLabel] as [UIView] + Array(body.arrangedSubviews.dropFirst(2))
    }
}
