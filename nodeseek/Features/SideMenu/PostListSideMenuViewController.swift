//
//  PostListSideMenuViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/29.
//

import UIKit

@MainActor
final class PostListSideMenuViewController: UIViewController {
    private var sideMenuLeadingConstraint: NSLayoutConstraint?
    private var isSideMenuVisible = false
    var onLoginTapped: (() -> Void)?
    var onAccountProfileTapped: ((URL) -> Void)?
    var onNewDiscussionTapped: (() -> Void)?
    var onCheckInTapped: (() -> Void)?
    var onNotificationTapped: ((URL) -> Void)?
    var onRecentVisitedTapped: (() -> Void)?
    var onReadLaterTapped: (() -> Void)?
    var onHotListTapped: (() -> Void)?
    var onUserDiscussionsTapped: (() -> Void)?
    var onUserCommentsTapped: (() -> Void)?
    var onUserCollectionsTapped: (() -> Void)?
    var onSearchTapped: (() -> Void)?
    var onProbeTapped: (() -> Void)?
    var onMailTapped: (() -> Void)?
    var onSettingsTapped: (() -> Void)?
    private let accountController: PostListSideMenuAccountController
    private let notificationClient: NodeSeekNotificationClientProtocol
    private let readLaterSettings: ReadLaterSettings
    private lazy var recentAboveReadLater = recentVisitedButton.bottomAnchor.constraint(equalTo: readLaterButton.topAnchor, constant: -8)
    private lazy var recentAboveHotList = recentVisitedButton.bottomAnchor.constraint(equalTo: hotListButton.topAnchor, constant: -8)
    private let avatarLoader = AvatarImageLoader.shared
    private var notificationURL = NodeSeekSite.baseURL.appendingPathComponent("notification")
    private var notificationUnreadCount: NodeSeekNotificationUnreadCount?
    private var notificationUnreadRefreshTask: Task<Void, Never>?
    private var notificationUnreadCountObserver: NSObjectProtocol?

    private static let defaultAvatarImage: UIImage? = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 48, weight: .regular)
        return UIImage(systemName: "person.crop.circle.fill", withConfiguration: configuration)
    }()

    private let backdropView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.22)
        view.alpha = 0
        view.isHidden = true
        view.accessibilityIdentifier = "post-list-side-menu-backdrop"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let sideMenuView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.systemBackground
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.14
        view.layer.shadowRadius = 18
        view.layer.shadowOffset = CGSize(width: 4, height: 0)
        view.accessibilityIdentifier = "post-list-side-menu"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let avatarImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = PostListSideMenuViewController.defaultAvatarImage
        imageView.tintColor = .tertiaryLabel
        imageView.backgroundColor = .secondarySystemBackground
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = SideMenuLayout.avatarSize / 2
        imageView.isUserInteractionEnabled = true
        imageView.accessibilityIdentifier = "post-list-side-menu-avatar"
        imageView.accessibilityLabel = AppL10n.text("用户头像")
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let nameLabel: UILabel = {
        let label = UILabel()
        label.text = AppL10n.text("未登录")
        label.textColor = ReadingColors.text
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.accessibilityIdentifier = "post-list-side-menu-name-label"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let statsLabel: UILabel = {
        let label = UILabel()
        label.text = AppL10n.text("登录后同步账号信息")
        label.textColor = .secondaryLabel
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.accessibilityIdentifier = "post-list-side-menu-stats-label"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let accountHeaderButton: UIButton = {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.accessibilityIdentifier = "post-list-side-menu-account-header-button"
        button.accessibilityLabel = AppL10n.text("登录账号")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let switchAccountButton = AccountSwitchIconButton(
        accessibilityIdentifier: "post-list-side-menu-switch-account-button"
    )

    private let extensionEntryStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fill
        stackView.spacing = 8
        stackView.isHidden = true
        stackView.accessibilityIdentifier = "post-list-side-menu-extension-entry-stack"
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    private let postsEntryButton: UIButton = {
        let button = PostListSideMenuViewController.makeExtensionEntryButton(label: AppL10n.text("帖子"), systemImageName: "list.bullet")
        button.accessibilityIdentifier = "post-list-side-menu-extension-posts-button"
        return button
    }()

    private let commentsEntryButton: UIButton = {
        let button = PostListSideMenuViewController.makeExtensionEntryButton(label: AppL10n.text("评论"), systemImageName: "bubble.left")
        button.accessibilityIdentifier = "post-list-side-menu-extension-comments-button"
        return button
    }()

    private let favoritesEntryButton: UIButton = {
        let button = PostListSideMenuViewController.makeExtensionEntryButton(label: AppL10n.text("收藏"), systemImageName: "bookmark")
        button.accessibilityIdentifier = "post-list-side-menu-extension-favorites-button"
        return button
    }()

    /// 按钮多于一屏时可以滚动，平时贴底显示。
    private let menuScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
        scrollView.accessibilityIdentifier = "post-list-side-menu-scroll-view"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private let settingsButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("设置"), systemImageName: "gearshape")
        button.accessibilityIdentifier = "post-list-side-menu-settings-button"
        return button
    }()

    private let probeButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("探针"), systemImageName: "server.rack")
        button.accessibilityIdentifier = "post-list-side-menu-probe-button"
        return button
    }()

    private let mailButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: SeekMailL10n.text("邮箱"), systemImageName: "envelope")
        button.accessibilityIdentifier = "post-list-side-menu-mail-button"
        return button
    }()

    private let recentVisitedButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("最近浏览"), systemImageName: "clock.arrow.circlepath")
        button.accessibilityIdentifier = "post-list-side-menu-recent-visited-button"
        return button
    }()

    private let readLaterButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("稍后阅读"), systemImageName: "eyeglasses")
        button.accessibilityIdentifier = "post-list-side-menu-read-later-button"
        return button
    }()

    private let hotListButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: HotListL10n.text("热榜"), systemImageName: "flame")
        button.accessibilityIdentifier = "post-list-side-menu-hot-list-button"
        return button
    }()

    private let searchButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("搜一搜"), systemImageName: "magnifyingglass")
        button.accessibilityIdentifier = "post-list-side-menu-search-button"
        return button
    }()

    private let newDiscussionButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("发帖"), systemImageName: "square.and.pencil")
        button.accessibilityIdentifier = "post-list-side-menu-new-discussion-button"
        return button
    }()

    private let checkInButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("签到"), systemImageName: "checkmark.seal")
        button.accessibilityIdentifier = "post-list-side-menu-check-in-button"
        return button
    }()

    private let notificationButton: UIButton = {
        let button = PostListSideMenuViewController.makeMenuButton(title: AppL10n.text("通知"), systemImageName: "bell")
        button.accessibilityIdentifier = "post-list-side-menu-notification-button"
        return button
    }()

    init(
        currentAccountStore: CurrentAccountStore = .shared,
        accountRefresher: (any CurrentAccountRefreshing)? = nil,
        refreshMaxAge: TimeInterval = 60,
        notificationClient: NodeSeekNotificationClientProtocol? = nil,
        readLaterSettings: ReadLaterSettings? = nil
    ) {
        self.readLaterSettings = readLaterSettings ?? .shared
        self.notificationClient = notificationClient ?? NodeSeekNotificationClient()
        self.accountController = PostListSideMenuAccountController(
            currentAccountStore: currentAccountStore,
            accountRefresher: accountRefresher,
            refreshMaxAge: refreshMaxAge
        )
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let notificationUnreadCountObserver {
            NotificationCenter.default.removeObserver(notificationUnreadCountObserver)
        }
        notificationUnreadRefreshTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        updateReadLaterVisibility()
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateReadLaterVisibility),
            name: ReadLaterSettings.didChangeNotification, object: nil
        )
        updateTextSize()
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateTextSize),
            name: AppTextSizeSettings.didChangeNotification, object: nil
        )
        configureAccountController()
        observeNotificationUnreadCount()
        accountController.start()
        NotificationCenter.default.addObserver(
            self, selector: #selector(applyMailUnreadCount),
            name: SeekMailUnreadMonitor.didChangeNotification, object: nil
        )
        SeekMailUnreadMonitor.shared.start()
        applyMailUnreadCount()
    }

    /// 和通知一样有未读时图标变红，标题后面带上未读数。
    @objc private func applyMailUnreadCount() {
        let badge = SeekMailUnreadMonitor.badgeText(SeekMailUnreadMonitor.shared.totalUnread)
        var configuration = mailButton.configuration
        configuration?.title = badge.map { SeekMailL10n.format("邮箱 %@", $0) } ?? SeekMailL10n.text("邮箱")
        let iconColor: UIColor = badge == nil ? .label : .systemRed
        configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in iconColor }
        mailButton.configuration = configuration
        mailButton.accessibilityValue = badge.map { AppL10n.format("%@ 封未读", $0) }
    }

    /// 稍后阅读关闭时收起这一行，上下两行直接相接，不留空位。
    @objc private func updateReadLaterVisibility() {
        let isEnabled = readLaterSettings.isEnabled
        readLaterButton.isHidden = !isEnabled
        NSLayoutConstraint.deactivate([isEnabled ? recentAboveHotList : recentAboveReadLater])
        NSLayoutConstraint.activate([isEnabled ? recentAboveReadLater : recentAboveHotList])
    }

    /// 侧栏常驻首页，从侧栏进入设置改字号后返回需立即生效。
    @objc private func updateTextSize() {
        nameLabel.font = AppTypography.font(.headline)
        statsLabel.font = AppTypography.font(.footnote)
        // 按钮标题字体在配置转换里读取当前字号，这里只需触发重新配置。
        [
            switchAccountButton, postsEntryButton, commentsEntryButton, favoritesEntryButton,
            newDiscussionButton, checkInButton, notificationButton, searchButton,
            recentVisitedButton, readLaterButton, hotListButton, probeButton, mailButton, settingsButton
        ].forEach { $0.setNeedsUpdateConfiguration() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        avatarImageView.layer.cornerRadius = avatarImageView.bounds.width / 2
    }

    private static func makeMenuButton(title: String, systemImageName: String) -> UIButton {
        let button = UIButton(type: .system)
        let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: systemImageName, withConfiguration: symbolConfiguration)
            .map { fixedWidthMenuIcon($0) }
        configuration.imagePadding = 10
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        configuration.title = title
        configuration.setTitleFont(AppTypography.font(.body))
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// 菜单图标宽度不一，文字会跟着错位；统一画进固定宽度的画布里居中，让各行文字左边缘对齐。
    private static let menuIconWidth: CGFloat = 28

    private static func fixedWidthMenuIcon(_ image: UIImage) -> UIImage {
        let size = CGSize(width: menuIconWidth, height: image.size.height)
        // 眼镜这类图标比画布宽，等比缩小后再居中，否则会把文字往右顶。
        let scale = min(1, menuIconWidth / image.size.width)
        let iconSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rendered = UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(
                x: (size.width - iconSize.width) / 2, y: (size.height - iconSize.height) / 2,
                width: iconSize.width, height: iconSize.height
            ))
        }
        // 保持模板渲染，未读时变红等着色逻辑照常生效
        return rendered.withRenderingMode(.alwaysTemplate)
    }

    private static func makeExtensionEntryButton(label: String, systemImageName: String) -> UIButton {
        let button = UIButton(type: .system)
        let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: systemImageName, withConfiguration: symbolConfiguration)
        configuration.imagePadding = 2
        configuration.imagePlacement = .leading
        configuration.title = label
        configuration.setTitleFont(AppTypography.font(.caption2))
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
        button.configuration = configuration
        button.backgroundColor = .clear
        button.accessibilityLabel = label
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    func show(animated: Bool) {
        accountController.refreshIfNeeded()
        refreshNotificationUnreadCount()
        setVisible(true, animated: animated)
    }

    func hide(animated: Bool) {
        setVisible(false, animated: animated)
    }

    private func renderAccount(_ account: AccountResponse) {
        nameLabel.text = account.isLoggedIn ? account.displayName : AppL10n.text("未登录")
        statsLabel.text = account.isLoggedIn
            ? account.stats.prefix(3).joined(separator: " · ")
            : AppL10n.text("登录后同步账号信息")
        accountHeaderButton.accessibilityLabel = account.isLoggedIn ? AppL10n.text("账号信息") : AppL10n.text("登录账号")
        accountHeaderButton.isEnabled = !account.isLoggedIn || account.profileURL != nil
        switchAccountButton.isHidden = !AccountSwitchIconButton.shouldShow(
            isLoggedIn: account.isLoggedIn,
            hasSavedAccounts: AccountsModule.hasSavedAccounts
        )
        setExtensionEntriesVisible(account.isLoggedIn)
        notificationURL = account.notification?.url ?? NodeSeekSite.baseURL.appendingPathComponent("notification")
        if account.isLoggedIn == false {
            notificationUnreadCount = .zero
        }
        applyNotificationColor()

        if account.isLoggedIn {
            ImageLoad.url(account.avatarURL)
                .toAvatar(requestID: account.profileURL?.lastPathComponent ?? account.displayName)
                .into(avatarImageView)
        } else {
            avatarLoader.cancel(on: avatarImageView)
            avatarImageView.image = Self.defaultAvatarImage
            avatarImageView.tintColor = .tertiaryLabel
        }
    }

    private func refreshNotificationUnreadCount() {
        guard isViewLoaded, view.window != nil else { return }
        notificationUnreadRefreshTask?.cancel()
        notificationUnreadRefreshTask = Task { [weak self] in
            guard let self else { return }
            do {
                let unreadCount = try await notificationClient.loadUnreadCount()
                guard Task.isCancelled == false else { return }
                notificationUnreadRefreshTask = nil
                notificationUnreadCount = unreadCount
                applyNotificationColor()
                NodeSeekNotificationUnreadCountEvent.post(unreadCount)
            } catch {
                guard Task.isCancelled == false else { return }
                // 保留最近一次成功获取的状态，避免网络错误清掉未读提示。
                AppLog.debug(.account, "侧边栏通知未读数加载失败: \(error.localizedDescription)")
            }
        }
    }

    private func observeNotificationUnreadCount() {
        guard notificationUnreadCountObserver == nil else { return }
        notificationUnreadCountObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationUnreadCountDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let unreadCount = NodeSeekNotificationUnreadCountEvent.unreadCount(from: notification) else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.notificationUnreadRefreshTask?.cancel()
                self.notificationUnreadCount = unreadCount
                self.applyNotificationColor()
            }
        }
    }

    private func configureAccountController() {
        accountController.canRefresh = { [weak self] in
            self?.view.window != nil
        }
        accountController.isSideMenuVisible = { [weak self] in
            self?.isSideMenuVisible == true
        }
        accountController.onAccountChanged = { [weak self] account in
            self?.renderAccount(account)
        }
    }

    private func setupUI() {
        view.backgroundColor = .clear
        view.isHidden = true
        backdropView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backdropTapped)))
        accountHeaderButton.addTarget(self, action: #selector(accountHeaderTapped), for: .touchUpInside)
        switchAccountButton.addTarget(self, action: #selector(switchAccountButtonTapped), for: .touchUpInside)
        settingsButton.addTarget(self, action: #selector(settingsButtonTapped), for: .touchUpInside)
        newDiscussionButton.addTarget(self, action: #selector(newDiscussionButtonTapped), for: .touchUpInside)
        checkInButton.addTarget(self, action: #selector(checkInButtonTapped), for: .touchUpInside)
        notificationButton.addTarget(self, action: #selector(notificationButtonTapped), for: .touchUpInside)
        recentVisitedButton.addTarget(self, action: #selector(recentVisitedButtonTapped), for: .touchUpInside)
        readLaterButton.addTarget(self, action: #selector(readLaterButtonTapped), for: .touchUpInside)
        hotListButton.addTarget(self, action: #selector(hotListButtonTapped), for: .touchUpInside)
        probeButton.addTarget(self, action: #selector(probeButtonTapped), for: .touchUpInside)
        mailButton.addTarget(self, action: #selector(mailButtonTapped), for: .touchUpInside)
        searchButton.addTarget(self, action: #selector(searchButtonTapped), for: .touchUpInside)
        postsEntryButton.addTarget(self, action: #selector(postsEntryButtonTapped), for: .touchUpInside)
        commentsEntryButton.addTarget(self, action: #selector(commentsEntryButtonTapped), for: .touchUpInside)
        favoritesEntryButton.addTarget(self, action: #selector(favoritesEntryButtonTapped), for: .touchUpInside)

        view.addSubview(backdropView)
        view.addSubview(sideMenuView)
        sideMenuView.addSubview(avatarImageView)
        sideMenuView.addSubview(nameLabel)
        sideMenuView.addSubview(statsLabel)
        sideMenuView.addSubview(accountHeaderButton)
        sideMenuView.addSubview(switchAccountButton)
        sideMenuView.addSubview(extensionEntryStackView)
        extensionEntryStackView.addArrangedSubview(postsEntryButton)
        extensionEntryStackView.addArrangedSubview(commentsEntryButton)
        extensionEntryStackView.addArrangedSubview(favoritesEntryButton)
        sideMenuView.addSubview(menuScrollView)
        menuScrollView.addSubview(newDiscussionButton)
        menuScrollView.addSubview(checkInButton)
        menuScrollView.addSubview(notificationButton)
        menuScrollView.addSubview(searchButton)
        menuScrollView.addSubview(recentVisitedButton)
        menuScrollView.addSubview(readLaterButton)
        menuScrollView.addSubview(hotListButton)
        menuScrollView.addSubview(probeButton)
        menuScrollView.addSubview(mailButton)
        menuScrollView.addSubview(settingsButton)

        let sideMenuLeadingConstraint = sideMenuView.leadingAnchor.constraint(
            equalTo: view.leadingAnchor,
            constant: -SideMenuLayout.width
        )
        self.sideMenuLeadingConstraint = sideMenuLeadingConstraint
        // 入口行默认与昵称左对齐；大字号下放不下时整行左移，而不是超出侧栏或压缩成省略号。
        let extensionEntryLeadingConstraint = extensionEntryStackView.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor)
        extensionEntryLeadingConstraint.priority = UILayoutPriority(700)

        // 小屏放不下全部按钮时先压缩按钮高度，压到最低仍放不下才滚动。
        let fitsOneScreen = menuScrollView.contentLayoutGuide.heightAnchor.constraint(
            equalTo: menuScrollView.frameLayoutGuide.heightAnchor
        )
        fitsOneScreen.priority = UILayoutPriority(800)
        // 空间不够时让菜单滚动，不能反过来压扁上方的账号信息。
        [nameLabel, statsLabel].forEach { $0.setContentCompressionResistancePriority(.required, for: .vertical) }

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            sideMenuLeadingConstraint,
            sideMenuView.topAnchor.constraint(equalTo: view.topAnchor),
            sideMenuView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sideMenuView.widthAnchor.constraint(equalToConstant: SideMenuLayout.width),

            avatarImageView.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            avatarImageView.topAnchor.constraint(equalTo: sideMenuView.safeAreaLayoutGuide.topAnchor, constant: 28),
            avatarImageView.widthAnchor.constraint(equalToConstant: SideMenuLayout.avatarSize),
            avatarImageView.heightAnchor.constraint(equalToConstant: SideMenuLayout.avatarSize),

            nameLabel.leadingAnchor.constraint(equalTo: avatarImageView.trailingAnchor, constant: 14),
            nameLabel.trailingAnchor.constraint(equalTo: switchAccountButton.leadingAnchor, constant: -12),
            nameLabel.topAnchor.constraint(equalTo: avatarImageView.topAnchor, constant: 8),

            switchAccountButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            switchAccountButton.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            statsLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            statsLabel.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            statsLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 6),

            accountHeaderButton.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            accountHeaderButton.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            accountHeaderButton.topAnchor.constraint(equalTo: avatarImageView.topAnchor, constant: -8),
            accountHeaderButton.bottomAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: 8),

            extensionEntryLeadingConstraint,
            extensionEntryStackView.leadingAnchor.constraint(greaterThanOrEqualTo: avatarImageView.leadingAnchor),
            extensionEntryStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: sideMenuView.trailingAnchor,
                constant: -SideMenuLayout.horizontalInset
            ),
            extensionEntryStackView.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 4),
            extensionEntryStackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),

            postsEntryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            commentsEntryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            favoritesEntryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),

            settingsButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            settingsButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            settingsButton.bottomAnchor.constraint(equalTo: menuScrollView.contentLayoutGuide.bottomAnchor),
            Self.menuButtonHeight(settingsButton),

            probeButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            probeButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            probeButton.bottomAnchor.constraint(equalTo: mailButton.topAnchor, constant: -8),
            Self.menuButtonHeight(probeButton),

            mailButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            mailButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            mailButton.bottomAnchor.constraint(equalTo: settingsButton.topAnchor, constant: -8),
            Self.menuButtonHeight(mailButton),

            recentVisitedButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            recentVisitedButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            Self.menuButtonHeight(recentVisitedButton),

            readLaterButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            readLaterButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            readLaterButton.bottomAnchor.constraint(equalTo: hotListButton.topAnchor, constant: -8),
            Self.menuButtonHeight(readLaterButton),

            hotListButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            hotListButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            hotListButton.bottomAnchor.constraint(equalTo: probeButton.topAnchor, constant: -8),
            Self.menuButtonHeight(hotListButton),

            searchButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            searchButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            searchButton.bottomAnchor.constraint(equalTo: recentVisitedButton.topAnchor, constant: -8),
            Self.menuButtonHeight(searchButton),

            notificationButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            notificationButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            notificationButton.bottomAnchor.constraint(equalTo: searchButton.topAnchor, constant: -8),
            Self.menuButtonHeight(notificationButton),

            checkInButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            checkInButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            checkInButton.bottomAnchor.constraint(equalTo: notificationButton.topAnchor, constant: -8),
            Self.menuButtonHeight(checkInButton),

            newDiscussionButton.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor, constant: SideMenuLayout.horizontalInset),
            newDiscussionButton.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor, constant: -SideMenuLayout.horizontalInset),
            newDiscussionButton.bottomAnchor.constraint(equalTo: checkInButton.topAnchor, constant: -8),
            Self.menuButtonHeight(newDiscussionButton),

            newDiscussionButton.topAnchor.constraint(greaterThanOrEqualTo: menuScrollView.contentLayoutGuide.topAnchor),

            menuScrollView.leadingAnchor.constraint(equalTo: sideMenuView.leadingAnchor),
            menuScrollView.trailingAnchor.constraint(equalTo: sideMenuView.trailingAnchor),
            menuScrollView.topAnchor.constraint(equalTo: extensionEntryStackView.bottomAnchor, constant: 12),
            menuScrollView.bottomAnchor.constraint(equalTo: sideMenuView.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            menuScrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: menuScrollView.frameLayoutGuide.widthAnchor),
            menuScrollView.contentLayoutGuide.heightAnchor.constraint(greaterThanOrEqualTo: menuScrollView.frameLayoutGuide.heightAnchor),
            fitsOneScreen
        ])
    }

    /// 菜单按钮默认 48pt 高，空间不足时最低压到 40pt。
    private static func menuButtonHeight(_ button: UIButton) -> NSLayoutConstraint {
        let preferred = button.heightAnchor.constraint(equalToConstant: 48)
        preferred.priority = .defaultHigh
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return preferred
    }

    private func setExtensionEntriesVisible(_ isVisible: Bool) {
        extensionEntryStackView.isHidden = !isVisible
        postsEntryButton.isHidden = !isVisible
        commentsEntryButton.isHidden = !isVisible
        favoritesEntryButton.isHidden = !isVisible
    }

    private func applyNotificationColor() {
        var configuration = notificationButton.configuration
        let iconColor: UIColor = (notificationUnreadCount?.all ?? 0) > 0 ? .systemRed : .label
        configuration?.baseForegroundColor = .label
        configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in iconColor }
        notificationButton.configuration = configuration
    }

    @objc private func backdropTapped() {
        hide(animated: true)
    }

    @objc private func accountHeaderTapped() {
        if accountController.isLoggedIn {
            guard let profileURL = accountController.profileURL else { return }
            hide(animated: true)
            onAccountProfileTapped?(profileURL)
            return
        }

        hide(animated: true)
        onLoginTapped?()
    }

    @objc private func settingsButtonTapped() {
        hide(animated: true)
        onSettingsTapped?()
    }

    @objc private func newDiscussionButtonTapped() {
        AppLog.info(.postList, "侧边栏发帖按钮点击: isLoggedIn=\(accountController.isLoggedIn)")
        hide(animated: true)
        if accountController.isLoggedIn {
            AppLog.info(.postList, "侧边栏发帖按钮通过登录状态，触发新发帖")
            onNewDiscussionTapped?()
        } else {
            AppLog.warning(.postList, "侧边栏发帖按钮未登录，触发登录")
            onLoginTapped?()
        }
    }

    @objc private func checkInButtonTapped() {
        hide(animated: true)
        if accountController.isLoggedIn {
            onCheckInTapped?()
        } else {
            onLoginTapped?()
        }
    }

    @objc private func notificationButtonTapped() {
        hide(animated: true)
        onNotificationTapped?(notificationURL)
    }

    @objc private func recentVisitedButtonTapped() {
        hide(animated: true)
        onRecentVisitedTapped?()
    }

    @objc private func readLaterButtonTapped() {
        hide(animated: true)
        onReadLaterTapped?()
    }

    @objc private func hotListButtonTapped() {
        hide(animated: true)
        onHotListTapped?()
    }

    @objc private func probeButtonTapped() {
        hide(animated: true)
        onProbeTapped?()
    }

    @objc private func mailButtonTapped() {
        hide(animated: true)
        onMailTapped?()
    }

    @objc private func searchButtonTapped() {
        hide(animated: true)
        onSearchTapped?()
    }

    @objc private func postsEntryButtonTapped() {
        hide(animated: true)
        onUserDiscussionsTapped?()
    }

    @objc private func commentsEntryButtonTapped() {
        hide(animated: true)
        onUserCommentsTapped?()
    }

    @objc private func favoritesEntryButtonTapped() {
        hide(animated: true)
        onUserCollectionsTapped?()
    }

    @objc private func switchAccountButtonTapped() {
        hide(animated: true)
        let presenter = parent ?? self
        AccountsModule.presentAccountSwitcher(from: presenter)
    }

    private func setVisible(_ visible: Bool, animated: Bool) {
        guard visible != isSideMenuVisible else { return }
        isSideMenuVisible = visible
        if visible {
            view.isHidden = false
            backdropView.isHidden = false
        }

        sideMenuLeadingConstraint?.constant = visible ? 0 : -SideMenuLayout.width
        let animations = { [weak self] in
            self?.backdropView.alpha = visible ? 1 : 0
            self?.view.layoutIfNeeded()
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            guard let self else { return }
            self.view.isHidden = !self.isSideMenuVisible
            self.backdropView.isHidden = !self.isSideMenuVisible
        }

        let shouldAnimate = animated && UIView.areAnimationsEnabled
        guard shouldAnimate else {
            animations()
            completion(true)
            return
        }
        UIView.animate(
            withDuration: 0.25,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
            animations: animations,
            completion: completion
        )
    }
}

private enum SideMenuLayout {
    static let width: CGFloat = 286
    static let horizontalInset: CGFloat = 22
    static let avatarSize: CGFloat = 72
}
