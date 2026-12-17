import SafariServices
import UIKit

final class DirectMessageViewController: UIViewController {
    static let conversationDidChange = Notification.Name("nodeSeekDirectMessageConversationDidChange")

    /// 正在屏幕上的会话，前台推送据此跳过当前对话的横幅。
    private static weak var visibleController: DirectMessageViewController?
    /// 发送按钮反色前景。按钮在玻璃效果里，.systemBackground 会被画成白色，深色模式下白底白箭头看不见。
    private static let submitForeground = UIColor(named: "InvertedLabel") ?? .systemBackground
    static var visibleConversation: (peer: Int, owner: Int?)? {
        visibleController.map { ($0.peerID, $0.ownerID) }
    }

    private nonisolated final class MessageLayout: Sendable {
        let content: String
        let isMarkdown: Int
        let appearance: DetailTextAppearance
        let blocks: [DetailLayoutBlock]
        let textOffset: CGFloat

        init(_ message: DirectMessage, appearance: DetailTextAppearance) {
            self.content = message.content
            self.isMarkdown = message.isMarkdown
            self.appearance = appearance
            self.blocks = DetailFloorRenderer().layoutMessage(message.content, markdown: message.isMarkdown != 0, appearance: appearance)
            self.textOffset = DirectMessageCell.textAlignmentOffset(in: blocks, pointSize: appearance.pointSize)
        }
    }

    let peerID: Int
    private let accountStore: CurrentAccountStore
    private let client: DirectMessageLoading
    private let notifications: NodeSeekNotificationClientProtocol
    private let drafts: DirectMessageDrafts
    private let isForeground: @MainActor () -> Bool
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let composer = UIView()
    private let composerFadeView = PostDetailReplyBarFadeView()
    private let glassContainer = UIVisualEffectView()
    private let inputGlass = UIVisualEffectView()
    private let input = UITextView()
    private let placeholder = UILabel()
    private let addImage = UIButton(type: .system)
    private let stickerButton = UIButton(type: .system)
    private lazy var stickerPanel: UIInputView = makeStickerPanel()
    private var stickerPanelHeight: NSLayoutConstraint?
    private let stickerCookieSession = NodeSeekCookieSession()
    /// 最近一次文字键盘的高度，表情面板按它对齐，切换时输入栏不跳动。
    private var typingKeyboardHeight: CGFloat?
    /// 每次切换输入方式递增，丢弃已过时的表情面板准备任务。
    private var inputSession = 0
    /// 表情图要用的网页 Cookie 已同步过；之后切换不再等待，面板立即出现。
    private var isStickerMediaPrepared = false
    /// 面板设定高度与系统实际摆放高度的差值，校正一次后各会话共用，切换时输入栏保持不动。
    private static var stickerPanelHeightAdjustment: CGFloat = 0
    private let submit = UIButton(type: .system)
    private let attachments = DirectMessageAttachmentStrip()
    private let attachmentSeparator = UIView()
    private let deliveryRow = UIStackView()
    private let deliveryIcon = UIImageView()
    private let deliverySpinner = UIActivityIndicatorView(style: .medium)
    private let deliveryLabel = UILabel()
    private var imageUploader: NewDiscussionImageUploader?
    private var imageBrowser: DetailPhotoBrowserPresenter?
    private let latest = UIButton(type: .system)
    private lazy var stateView = EmptyStateView(
        symbol: "bubble.left.and.bubble.right.fill", title: DirectMessageL10n.text("还没有私信"),
        action: UIAction(title: DirectMessageL10n.text("重试")) { [weak self] _ in self?.stateActionTapped() }
    )
    private let backgroundView = UIView()
    private let skeleton = DirectMessageSkeletonView.make()
    private let peerTitleButton = DirectMessagePeerTitleButton()
    private let contentAreaGuide = UILayoutGuide()
    private var keyboardDismiss: KeyboardDismissCoordinator?
    private var inputHeight: NSLayoutConstraint!
    private lazy var compactSubmitWidth = submit.widthAnchor.constraint(equalToConstant: 44)
    private var previousBackButton: (item: UINavigationItem, mode: UINavigationItem.BackButtonDisplayMode)?
    private var timeline = DirectMessageTimeline()
    private let messageLayouts: NSCache<NSNumber, MessageLayout> = {
        let cache = NSCache<NSNumber, MessageLayout>()
        cache.countLimit = 60
        return cache
    }()
    private var identity: DirectMessageIdentity?
    private var ownerID: Int?
    private var ownerName: String?
    private var peerName: String?
    private var isSessionVerified = false
    private var protectedAnchor: ScrollAnchor?
    private var draftKey: DirectMessageDrafts.Key? {
        guard isSessionVerified, let ownerID else { return nil }
        return DirectMessageDrafts.Key(owner: ownerID, peer: peerID)
    }
    private var loadTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var markTask: Task<Void, Never>?
    private var seenIDs: Set<Int> = []
    private var attemptedReadIDs: Set<Int> = []
    private var generation = 0
    /// 排版结果只在切号、登录失效时作废；离开页面只停网络刷新，排版和展开更早消息继续完成。
    private var layoutGeneration = 0
    private var refreshAgain = false
    /// 本次和排队中的刷新触发原因，调试版用来显示状态。
    private var currentTrigger: RefreshTrigger = .appear
    private var queuedTrigger: RefreshTrigger?
    #if DEBUG
    private let debugRefreshLabel = DirectMessageDebugRefreshLabel()
    #endif
    private var isVisible = false
    private var didLoadHistory = false
    private var loginRequired = false
    private var hasNewerMessages = false
    private var followsLatest = true
    private var previousListSize: CGSize = .zero
    private var previousBottomInset: CGFloat = 0
    private var applyingRows = false
    private var earlierTask: Task<Void, Never>?
    private var isLoadingEarlier = false
    private var layoutTask: Task<Void, Never>?
    private var pendingLayouts: [Int: DirectMessage] = [:]
    private var displayedPending: DirectMessageDrafts.PendingMessage?
    private var displayedSyncFailed = false
    private var isSyncingInput = false

    init(
        peerID: Int,
        name: String?,
        identity: DirectMessageIdentity? = nil,
        accountStore: CurrentAccountStore = .shared,
        client: DirectMessageLoading? = nil,
        notifications: NodeSeekNotificationClientProtocol? = nil,
        drafts: DirectMessageDrafts? = nil,
        isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.peerID = peerID
        self.accountStore = accountStore
        self.client = client ?? DirectMessageClient(accountStore: accountStore)
        self.notifications = notifications ?? NodeSeekNotificationClient()
        self.drafts = drafts ?? .shared
        self.isForeground = isForeground
        self.identity = identity
        ownerID = identity?.userID
        peerName = name?.isEmpty == false ? name : nil
        super.init(nibName: nil, bundle: nil)
        title = DirectMessageL10n.text("私信")
        navigationItem.largeTitleDisplayMode = .never
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configureBackButton(from previous: UIViewController) {
        let item = previous.navigationItem
        let previousTitle = item.backButtonTitle ?? item.title ?? previous.title
        guard previousTitle == (peerName ?? title), item.backButtonDisplayMode != .minimal else { return }
        previousBackButton = (item, item.backButtonDisplayMode)
        item.backButtonDisplayMode = .minimal
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureMenu()
        configureList()
        configureComposer()
        configureState()
        configureObservers()
        #if DEBUG
        debugRefreshLabel.install(in: view)
        #endif
        updateSessionVisibility()
        updateDraft()
    }

    private func configureMenu() {
        peerTitleButton.addTarget(self, action: #selector(openPeerProfile), for: .touchUpInside)
        let refreshAction = UIAction(title: DirectMessageL10n.text("刷新"), image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.refresh(.manual, afterCurrent: true)
        }
        let webAction = UIAction(title: DirectMessageL10n.text("访问原网页"), image: UIImage(systemName: "globe")) { [weak self] _ in
            guard let self, isSessionVerified else { return }
            let url = NodeSeekNotificationURLBuilder.webURL(fragment: "/message?mode=talk&to=\(peerID)")
            navigationController?.pushViewController(NodeSeekWebViewController(url: url), animated: true)
        }
        let moreSymbol: String
        if #available(iOS 26.0, *) {
            moreSymbol = "ellipsis"
        } else {
            moreSymbol = "ellipsis.circle"
        }
        menuActions = [refreshAction, webAction]
        let more = UIBarButtonItem(image: UIImage(systemName: moreSymbol), menu: makeMoreMenu())
        more.accessibilityLabel = DirectMessageL10n.text("更多")
        more.accessibilityIdentifier = "direct-message-more"
        navigationItem.rightBarButtonItem = more
    }

    private var menuActions: [UIAction] = []

    private func makeMoreMenu() -> UIMenu {
        let current = DirectMessageRefreshInterval.seconds()
        let options = DirectMessageRefreshInterval.options.map { seconds in
            let action = UIAction(title: String.localizedStringWithFormat(DirectMessageL10n.text("每 %lld 秒"), seconds),
                                  state: seconds == current ? .on : .off) { [weak self] _ in
                self?.changeRefreshInterval(to: seconds)
            }
            if seconds == DirectMessageRefreshInterval.webDefault, #available(iOS 16.0, *) {
                action.subtitle = DirectMessageL10n.text("默认，与网页端一致")
            }
            return action
        }
        let rules = UIMenu(title: DirectMessageL10n.text("网页端每 10 秒自动刷新一次，默认与网页端一致。私有部署 ns-apns 并开启推送后，收到这位用户的私信推送会立即刷新。"),
                           options: .displayInline, children: options)
        let interval = UIMenu(title: DirectMessageL10n.text("自动刷新"),
                              image: UIImage(systemName: "timer"), children: [rules])
        if #available(iOS 16.0, *) {
            interval.subtitle = String.localizedStringWithFormat(DirectMessageL10n.text("每 %lld 秒"), current)
        }
        var children: [UIMenuElement] = menuActions
        children.insert(interval, at: min(1, children.count))
        return UIMenu(children: children)
    }

    private func changeRefreshInterval(to seconds: Int) {
        DirectMessageRefreshInterval.set(seconds)
        navigationItem.rightBarButtonItem?.menu = makeMoreMenu()
        // 正在等待下一轮时按新间隔重新计时。
        guard pollTask != nil else { return }
        pollTask?.cancel()
        pollTask = nil
        schedulePoll()
    }

    @objc private func openPeerProfile() {
        guard isSessionVerified else { return }
        navigationController?.pushViewController(UserProfileViewController(uid: peerID), animated: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        Self.visibleController = self
        refresh(.appear)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if Self.visibleController === self { Self.visibleController = nil }
        isVisible = false
        stopRefreshing()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isMovingFromParent || navigationController?.viewControllers.contains(self) != true else { return }
        if let previousBackButton {
            previousBackButton.item.backButtonDisplayMode = previousBackButton.mode
            self.previousBackButton = nil
        }
        cancelImageUploads()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateInputHeight()
        updateInputGlassCornerRadius()
        let bottomInsetChanged = updateListBottomInset()
        let size = tableView.bounds.size
        let sizeChanged = previousListSize != size
        guard sizeChanged || bottomInsetChanged else { return }
        let widthChanged = abs(previousListSize.width - size.width) >= 1
        previousListSize = size
        if widthChanged && didLoadHistory && !applyingRows {
            let anchor = scrollAnchor()
            Task { [weak self] in
                guard let self, tableView.bounds.width == size.width else { return }
                await prepareLayouts(for: Array(timeline.visibleMessages.suffix(30)))
                guard isSessionVerified, tableView.bounds.width == size.width else { return }
                reloadRows(anchor: anchor, stickToBottom: followsLatest)
            }
            return
        }
        guard followsLatest, !applyingRows else { return }
        // 等表格完成本次尺寸或底部内边距变化，避免 UIKit 用旧行高重置刚定位的偏移量。
        let expectedInset = tableView.adjustedContentInset.bottom
        DispatchQueue.main.async { [weak self] in
            guard let self, tableView.bounds.size == size,
                  abs(tableView.adjustedContentInset.bottom - expectedInset) < 1,
                  followsLatest, !tableView.isTracking, !tableView.isDecelerating else { return }
            tableView.layoutIfNeeded()
            scrollToLatest()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            skeleton.setNeedsDisplay()
            updateLegacyGlassChrome()
        }
    }

    private func configureList() {
        view.backgroundColor = .systemBackground
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.accessibilityIdentifier = "direct-message-list"
        tableView.backgroundColor = .clear
        tableView.backgroundView = backgroundView
        tableView.separatorStyle = .none
        tableView.contentInsetAdjustmentBehavior = .automatic
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        tableView.keyboardDismissMode = .interactive
        tableView.alwaysBounceVertical = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(DirectMessageCell.self, forCellReuseIdentifier: "message")
        tableView.register(DirectMessageEarlierCell.self, forCellReuseIdentifier: "earlier")
        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl
        view.addSubview(tableView)

        skeleton.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(skeleton)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            skeleton.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            skeleton.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            skeleton.topAnchor.constraint(equalTo: safe.topAnchor),
            skeleton.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor)
        ])
    }

    private func configureComposer() {
        view.addSubview(composerFadeView)
        composer.translatesAutoresizingMaskIntoConstraints = false
        composer.backgroundColor = .clear
        view.addSubview(composer)

        if #available(iOS 26.0, *) {
            // 系统滚动边缘效果：气泡滚到输入栏下方时柔和模糊淡出，强化液态玻璃通透感。
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = tableView
            interaction.edge = .bottom
            composer.addInteraction(interaction)
            composerFadeView.isEnabled = false
            composerFadeView.isHidden = true

            let containerEffect = UIGlassContainerEffect()
            containerEffect.spacing = 8
            glassContainer.effect = containerEffect
        } else {
            composerFadeView.isEnabled = true
            composerFadeView.isHidden = false
        }
        glassContainer.translatesAutoresizingMaskIntoConstraints = false
        composer.addSubview(glassContainer)

        if #available(iOS 26.0, *) {
            inputGlass.effect = UIGlassEffect(style: .regular)
        } else {
            inputGlass.effect = UIBlurEffect(style: .systemChromeMaterial)
            inputGlass.layer.borderWidth = 0.5
        }
        inputGlass.layer.cornerRadius = 22
        inputGlass.layer.cornerCurve = .continuous
        inputGlass.clipsToBounds = true
        inputGlass.translatesAutoresizingMaskIntoConstraints = false

        input.backgroundColor = .clear
        input.textColor = .label
        input.accessibilityIdentifier = "direct-message-input"
        input.accessibilityLabel = DirectMessageL10n.text("输入私信")
        input.returnKeyType = .default
        input.delegate = self
        input.textContainerInset = UIEdgeInsets(top: 11, left: 2, bottom: 11, right: 2)
        input.font = DirectMessageCell.font(.body)
        inputHeight = input.heightAnchor.constraint(equalToConstant: 44)
        inputHeight.isActive = true

        placeholder.text = DirectMessageL10n.text("输入私信")
        placeholder.font = input.font
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.isUserInteractionEnabled = false
        input.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: input.frameLayoutGuide.leadingAnchor, constant: 7),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: input.frameLayoutGuide.trailingAnchor, constant: -6),
            placeholder.topAnchor.constraint(equalTo: input.frameLayoutGuide.topAnchor, constant: 11)
        ])

        addImage.accessibilityIdentifier = "direct-message-add-image"
        addImage.accessibilityLabel = DirectMessageL10n.text("添加图片")
        addImage.translatesAutoresizingMaskIntoConstraints = false
        addImage.widthAnchor.constraint(equalToConstant: 44).isActive = true
        addImage.heightAnchor.constraint(equalToConstant: 44).isActive = true
        addImage.addTarget(self, action: #selector(startImageInsertion), for: .touchUpInside)
        configureAddImageButton(hasError: false)

        submit.accessibilityIdentifier = "direct-message-submit"
        submit.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        submit.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        submit.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        submit.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        submit.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        attachmentSeparator.backgroundColor = .clear
        attachmentSeparator.isHidden = true
        attachmentSeparator.translatesAutoresizingMaskIntoConstraints = false
        let hairline = UIView()
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.28)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        attachmentSeparator.addSubview(hairline)
        NSLayoutConstraint.activate([
            attachmentSeparator.heightAnchor.constraint(equalToConstant: 1),
            hairline.leadingAnchor.constraint(equalTo: attachmentSeparator.leadingAnchor, constant: 14),
            hairline.trailingAnchor.constraint(equalTo: attachmentSeparator.trailingAnchor, constant: -14),
            hairline.centerYAnchor.constraint(equalTo: attachmentSeparator.centerYAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5)
        ])

        deliveryIcon.contentMode = .scaleAspectFit
        deliveryIcon.setContentHuggingPriority(.required, for: .horizontal)
        deliveryIcon.translatesAutoresizingMaskIntoConstraints = false
        deliveryIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        deliveryIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        deliverySpinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        deliverySpinner.hidesWhenStopped = true
        deliverySpinner.setContentHuggingPriority(.required, for: .horizontal)

        deliveryLabel.numberOfLines = 0
        deliveryLabel.font = DirectMessageCell.font(.footnote, weight: .medium)
        deliveryLabel.accessibilityIdentifier = "direct-message-delivery-status"

        deliveryRow.axis = .horizontal
        deliveryRow.alignment = .center
        deliveryRow.spacing = 6
        deliveryRow.isLayoutMarginsRelativeArrangement = true
        deliveryRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 14)
        deliveryRow.addArrangedSubview(deliveryIcon)
        deliveryRow.addArrangedSubview(deliverySpinner)
        deliveryRow.addArrangedSubview(deliveryLabel)
        deliveryRow.isHidden = true

        stickerButton.accessibilityIdentifier = "direct-message-sticker"
        stickerButton.translatesAutoresizingMaskIntoConstraints = false
        stickerButton.setContentHuggingPriority(.required, for: .horizontal)
        stickerButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        stickerButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        stickerButton.addTarget(self, action: #selector(toggleStickerPanel), for: .touchUpInside)
        configureStickerButton()

        // 表情面板打开时点输入框回到文字键盘；不拦截原有的点按与选择。
        let returnToKeyboard = UITapGestureRecognizer(target: self, action: #selector(inputTappedWhileStickers))
        returnToKeyboard.cancelsTouchesInView = false
        returnToKeyboard.delegate = self
        input.addGestureRecognizer(returnToKeyboard)

        let inputRow = UIStackView(arrangedSubviews: [input, stickerButton, submit])
        inputRow.axis = .horizontal
        inputRow.alignment = .bottom
        inputRow.spacing = 2
        inputRow.isLayoutMarginsRelativeArrangement = true
        inputRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 0)

        attachments.onPreview = { [weak self] in self?.previewAttachment($0) }
        attachments.onRemove = { [weak self] in self?.removeAttachment($0) }

        let capsuleStack = UIStackView(arrangedSubviews: [attachments, attachmentSeparator, deliveryRow, inputRow])
        capsuleStack.axis = .vertical
        capsuleStack.spacing = 0
        capsuleStack.translatesAutoresizingMaskIntoConstraints = false
        inputGlass.contentView.addSubview(capsuleStack)

        let composerRow = UIStackView(arrangedSubviews: [addImage, inputGlass])
        composerRow.axis = .horizontal
        composerRow.alignment = .bottom
        composerRow.spacing = 8
        composerRow.translatesAutoresizingMaskIntoConstraints = false
        glassContainer.contentView.addSubview(composerRow)

        latest.translatesAutoresizingMaskIntoConstraints = false
        latest.accessibilityIdentifier = "direct-message-latest"
        var latestConfig = PostDetailReplyBarStyle.glassConfiguration()
        latestConfig.image = UIImage(systemName: "arrow.down")
        latestConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        latestConfig.imagePadding = 6
        latestConfig.baseForegroundColor = .label
        latestConfig.title = DirectMessageL10n.text("最新消息")
        latestConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        latestConfig.setTitleFont(DirectMessageCell.font(.footnote, weight: .semibold))
        latest.configuration = latestConfig
        latest.addTarget(self, action: #selector(latestTapped), for: .touchUpInside)
        latest.isHidden = true
        view.addSubview(latest)

        let safe = view.safeAreaLayoutGuide
        view.addLayoutGuide(contentAreaGuide)
        NSLayoutConstraint.activate([
            contentAreaGuide.topAnchor.constraint(equalTo: safe.topAnchor),
            contentAreaGuide.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            contentAreaGuide.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            contentAreaGuide.bottomAnchor.constraint(equalTo: composer.topAnchor),

            composerFadeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composerFadeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composerFadeView.topAnchor.constraint(equalTo: composer.topAnchor, constant: -24),
            composerFadeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            composer.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            glassContainer.leadingAnchor.constraint(equalTo: composer.leadingAnchor, constant: 12),
            glassContainer.trailingAnchor.constraint(equalTo: composer.trailingAnchor, constant: -12),
            glassContainer.topAnchor.constraint(equalTo: composer.topAnchor, constant: 6),
            glassContainer.bottomAnchor.constraint(equalTo: composer.bottomAnchor, constant: -8),

            composerRow.leadingAnchor.constraint(equalTo: glassContainer.contentView.leadingAnchor),
            composerRow.trailingAnchor.constraint(equalTo: glassContainer.contentView.trailingAnchor),
            composerRow.topAnchor.constraint(equalTo: glassContainer.contentView.topAnchor),
            composerRow.bottomAnchor.constraint(equalTo: glassContainer.contentView.bottomAnchor),

            capsuleStack.leadingAnchor.constraint(equalTo: inputGlass.contentView.leadingAnchor),
            capsuleStack.trailingAnchor.constraint(equalTo: inputGlass.contentView.trailingAnchor),
            capsuleStack.topAnchor.constraint(equalTo: inputGlass.contentView.topAnchor),
            capsuleStack.bottomAnchor.constraint(equalTo: inputGlass.contentView.bottomAnchor),

            latest.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            latest.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            latest.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
        updateLegacyGlassChrome()
    }

    private func configureAddImageButton(hasError: Bool) {
        var config = PostDetailReplyBarStyle.glassConfiguration()
        config.image = UIImage(systemName: hasError ? "exclamationmark.circle.fill" : "photo")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        config.baseForegroundColor = hasError ? .systemRed : .label
        config.contentInsets = .zero
        addImage.configuration = config
    }

    private func updateInputGlassCornerRadius() {
        let height = inputGlass.bounds.height
        guard height > 0 else { return }
        let radius = min(height / 2, 22)
        if abs(inputGlass.layer.cornerRadius - radius) > 0.5 {
            inputGlass.layer.cornerRadius = radius
        }
    }

    private func updateLegacyGlassChrome() {
        if #unavailable(iOS 26.0) {
            inputGlass.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).resolvedColor(with: traitCollection).cgColor
        }
    }

    @discardableResult
    private func updateListBottomInset() -> Bool {
        let occupiedBottom: CGFloat = composer.isHidden ? 0 : max(0, tableView.frame.maxY - composer.frame.minY)
        let extraBottom = max(0, occupiedBottom - tableView.safeAreaInsets.bottom) + 10
        guard abs(tableView.contentInset.bottom - extraBottom) > 0.5 else { return false }
        tableView.contentInset.bottom = extraBottom
        tableView.verticalScrollIndicatorInsets.bottom = extraBottom
        let newAdjusted = tableView.adjustedContentInset.bottom
        let changed = abs(previousBottomInset - newAdjusted) > 0.5
        previousBottomInset = newAdjusted
        return changed
    }

    private func configureState() {
        stateView.titleLabel?.accessibilityIdentifier = "direct-message-state-message"
        stateView.button?.accessibilityIdentifier = "direct-message-state-action"
        stateView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.leadingAnchor.constraint(equalTo: contentAreaGuide.leadingAnchor),
            stateView.trailingAnchor.constraint(equalTo: contentAreaGuide.trailingAnchor),
            stateView.topAnchor.constraint(equalTo: contentAreaGuide.topAnchor),
            stateView.bottomAnchor.constraint(equalTo: contentAreaGuide.bottomAnchor)
        ])
        keyboardDismiss = KeyboardDismissCoordinator(rootView: view, backgrounds: [
            view, composer, tableView, backgroundView, stateView
        ])
        showState(nil, action: nil, isLoading: true)
    }

    private func configureObservers() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(remoteNotificationArrived(_:)), name: .nodeSeekRemoteNotificationDidArrive, object: nil)
        center.addObserver(self, selector: #selector(accountDidChange), name: .nodeSeekAccountSessionDidChange, object: nil)
        center.addObserver(self, selector: #selector(updateDraft), name: DirectMessageDrafts.didChange, object: drafts)
        center.addObserver(self, selector: #selector(updateTextStyle), name: AppTextSizeSettings.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    @objc private func updateTextStyle() {
        guard isViewLoaded else { return }
        skeleton.setNeedsDisplay()
        let anchor = scrollAnchor()
        let stickToBottom = followsLatest
        input.font = DirectMessageCell.font(.body)
        placeholder.font = input.font
        deliveryLabel.font = DirectMessageCell.font(.footnote, weight: .medium)
        latest.configuration?.setTitleFont(DirectMessageCell.font(.footnote, weight: .semibold))
        peerTitleButton.updateTypography()
        updateDraft()
        Task { [weak self] in
            guard let self else { return }
            await prepareLayouts(for: visibleRowsToLayout())
            if isSessionVerified { reloadRows(anchor: anchor, stickToBottom: stickToBottom) }
        }
    }

    private var canRefresh: Bool {
        isVisible && view.window != nil && isForeground()
    }

    @objc private func pullToRefresh() {
        refresh(.pull)
    }

    @objc private func didBecomeActive() {
        refresh(.foreground)
    }

    /// 只有发给当前会话的私信推送才立即刷新；认不出发送人的私信推送也刷新一次，其他推送交给定时刷新。
    @objc private func remoteNotificationArrived(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let target = PushNotificationRoute.directMessageTarget(from: userInfo) else { return }
        switch target {
        case let .peer(id) where id != peerID:
            showDebugRefresh("忽略推送：来自 UID \(id)")
        case .peer:
            refresh(.push, afterCurrent: true)
        case .unknownPeer:
            refresh(.pushUnknownPeer, afterCurrent: true)
        }
    }

    @objc private func willResignActive() {
        stopRefreshing()
    }

    @objc private func accountDidChange() {
        cancelSessionWork()
        hideUnverifiedConversation()
        loginRequired = false
        if presentedViewController != nil { dismiss(animated: false) }
        if isVisible { refresh(.account) }
    }

    private func stopRefreshing() {
        generation += 1
        loadTask?.cancel()
        markTask?.cancel()
        pollTask?.cancel()
        loadTask = nil
        markTask = nil
        pollTask = nil
        refreshAgain = false
        queuedTrigger = nil
    }

    /// 会话归属变了：除了停刷新，还要丢掉旧会话的排版和展开任务。
    private func cancelSessionWork() {
        stopRefreshing()
        layoutGeneration += 1
        earlierTask?.cancel()
        layoutTask?.cancel()
        earlierTask = nil
        isLoadingEarlier = false
        layoutTask = nil
        pendingLayouts.removeAll()
    }

    private func refresh(_ trigger: RefreshTrigger, afterCurrent: Bool = false) {
        guard canRefresh else { return }
        if loadTask != nil {
            refreshAgain = refreshAgain || afterCurrent
            if afterCurrent { queuedTrigger = trigger }
            showDebugRefresh(afterCurrent
                ? "刷新中 · \(currentTrigger.debugName)，完成后再刷新（\(trigger.debugName)）"
                : "刷新中 · \(currentTrigger.debugName)，已合并\(trigger.debugName)")
            return
        }
        pollTask?.cancel()
        pollTask = nil
        currentTrigger = trigger
        showDebugRefresh("刷新中 · \(trigger.debugName)", isLoading: true)
        if !didLoadHistory && !loginRequired { showState(nil, action: nil, isLoading: true) }
        let token = generation
        loadTask = Task { [weak self] in await self?.loadHistory(generation: token) }
    }

    private func loadHistory(generation token: Int) async {
        let trigger = currentTrigger
        let startedAt = Date()
        var debugOutcome = "已中止"
        AppLog.info(.service, "私信会话加载开始 peer=\(peerID), trigger=\(trigger.debugName), loaded=\(didLoadHistory)")
        defer {
            AppLog.info(.service, "私信会话加载结束 peer=\(peerID), trigger=\(trigger.debugName), outcome=\(debugOutcome), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            if token == generation {
                showDebugRefresh("\(debugOutcome) · \(trigger.debugName) · \(Self.debugTime()) · 间隔 \(DirectMessageRefreshInterval.seconds())s")
                loadTask = nil
                tableView.refreshControl?.endRefreshing()
                if refreshAgain {
                    refreshAgain = false
                    let next = queuedTrigger ?? .queued
                    queuedTrigger = nil
                    refresh(next)
                } else {
                    schedulePoll()
                }
            }
        }
        let current = await accountStore.directMessageIdentity()
        guard token == generation, canRefresh, !AccountSwitchCoordinator.shared.isTransitioning else { return }
        guard let current else {
            requireLogin()
            return
        }
        guard current.userID == (ownerID ?? current.userID) else {
            closeForAccountChange()
            return
        }
        if current != identity {
            identity = current
            ownerID = current.userID
            seenIDs.removeAll()
            attemptedReadIDs.removeAll()
        }
        guard !loginRequired else { return }
        let key = DirectMessageDrafts.Key(owner: current.userID, peer: peerID)
        // 发送完成前已发出的 GET 不能用于确认该次发送。
        let startingDelivery = drafts[key].delivery
        do {
            let requestStartedAt = Date()
            let history = try await client.load(peerID: peerID, as: current)
            AppLog.info(.service, "私信会话接口返回 peer=\(peerID), messages=\(history.messages.count), requestMs=\(AppLog.elapsedMilliseconds(since: requestStartedAt)), totalMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            let account = await accountStore.snapshot()?.account
            guard await accountStore.directMessageIdentity() == current, generation == token, canRefresh,
                  !AccountSwitchCoordinator.shared.isTransitioning else { return }
            var candidate = timeline
            candidate.merge(history.messages)
            await prepareLayouts(for: Array(candidate.visibleMessages.suffix(30)))
            guard await accountStore.directMessageIdentity() == current, generation == token, canRefresh,
                  !AccountSwitchCoordinator.shared.isTransitioning else { return }
            if account?.nodeSeekUID == current.userID { ownerName = account?.displayName }
            isSessionVerified = true
            debugOutcome = "已刷新 \(history.messages.count) 条"
            applyHistory(history)
            drafts.finishHistoryCheck(key, startingAt: startingDelivery, succeeded: true)
            markRead(in: history.messages, as: current)
        } catch {
            guard await accountStore.directMessageIdentity() == current, generation == token, canRefresh,
                  !Task.isCancelled, !AccountSwitchCoordinator.shared.isTransitioning else { return }
            debugOutcome = "刷新失败"
            AppLog.warning(.service, "私信会话加载失败 peer=\(peerID), trigger=\(trigger.debugName), error=\(Self.logDescription(of: error)), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            if let failure = error as? DirectMessageError, failure == .loginRequired || failure == .sessionChanged {
                requireLogin()
            } else {
                drafts.finishHistoryCheck(key, startingAt: startingDelivery, succeeded: false)
                if !didLoadHistory || !isSessionVerified {
                    showState(DirectMessageL10n.text("私信加载失败"), action: DirectMessageL10n.text("重试"), icon: "wifi.exclamationmark")
                }
            }
        }
    }

    /// 日志只记错误类型和代码，不记响应正文。
    private static func logDescription(of error: Error) -> String {
        if let failure = error as? DirectMessageError { return "\(failure)" }
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code))"
    }

    /// 调试版在页面顶部显示刷新状态，正式版不做任何事。
    private func showDebugRefresh(_ text: @autoclosure () -> String, isLoading: Bool = false) {
        #if DEBUG
        debugRefreshLabel.show(text(), isLoading: isLoading)
        #endif
    }

    private static func debugTime() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    private func schedulePoll() {
        guard canRefresh, !loginRequired else { return }
        // 失败后也按同样间隔重试，和网页端一致。
        let delay = UInt64(DirectMessageRefreshInterval.seconds())
        pollTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
            self?.refresh(.timer)
        }
    }

    private func applyHistory(_ history: DirectMessageHistory) {
        if !history.peer.name.isEmpty { peerName = history.peer.name }
        let wasHidden = tableView.isHidden
        updateSessionVisibility()
        let previous = timeline.visibleMessages
        let hadEarlier = timeline.hasEarlier
        let atBottom = !didLoadHistory || followsLatest
        let anchor = scrollAnchor() ?? protectedAnchor
        protectedAnchor = nil
        timeline.merge(history.messages)
        let incoming = timeline.visibleMessages
        didLoadHistory = true
        if !atBottom, let old = previous.last?.id, let new = incoming.last?.id, new > old {
            hasNewerMessages = true
        }
        // 已读字段变化不影响气泡布局。
        let contentChanged = !previous.elementsEqual(incoming) {
            $0.id == $1.id && $0.content == $1.content && $0.isMarkdown == $1.isMarkdown
        }
        if wasHidden || contentChanged || hadEarlier != timeline.hasEarlier {
            reloadRows(anchor: anchor, stickToBottom: atBottom)
        }
        setLatestVisible(hasNewerMessages, animated: true)
        let isEmpty = incoming.isEmpty && pendingRowMessage == nil
        showEmptyConversation(isEmpty)
        updateDraft()
    }

    private func markRead(in messages: [DirectMessage], as identity: DirectMessageIdentity) {
        let confirmed = Set(messages.lazy.filter { $0.viewed != 0 }.map(\.id)).intersection(attemptedReadIDs)
        if !confirmed.isEmpty {
            attemptedReadIDs.subtract(confirmed)
            seenIDs.formUnion(confirmed)
            publishConversationChange(read: true)
        }
        guard canRefresh, markTask == nil else { return }
        let ids = Set(messages.filter { $0.id > 0 && $0.receiverID == identity.userID && $0.viewed == 0 }.map(\.id))
            .subtracting(seenIDs)
        guard !ids.isEmpty else { return }
        let token = generation
        markTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == token { markTask = nil }
            }
            guard await accountStore.directMessageIdentity() == identity, canRefresh, generation == token,
                  !AccountSwitchCoordinator.shared.isTransitioning else { return }
            attemptedReadIDs.formUnion(ids)
            do {
                try await notifications.markViewed(ids: ids.sorted(), tab: .message)
                guard await accountStore.directMessageIdentity() == identity else { return }
                if generation == token {
                    attemptedReadIDs.subtract(ids)
                    seenIDs.formUnion(ids)
                }
                publishConversationChange(read: true)
            } catch {
                // 后续刷新用服务端的 viewed 判断是否还需要提交。
            }
        }
    }

    private func publishConversationChange(read: Bool) {
        if read {
            NotificationCenter.default.post(name: .nodeSeekNotificationReadStateDidChange, object: nil)
        }
        NotificationCenter.default.post(name: Self.conversationDidChange, object: nil)
    }

    private func requireLogin() {
        cancelSessionWork()
        tableView.refreshControl?.endRefreshing()
        loginRequired = true
        hideUnverifiedConversation()
        showState(DirectMessageL10n.text("登录状态已失效，请重新登录。"),
                  action: DirectMessageL10n.text("重新登录"),
                  icon: "person.crop.circle.badge.exclamationmark")
    }

    private func hideUnverifiedConversation() {
        if isSessionVerified { protectedAnchor = scrollAnchor() }
        isSessionVerified = false
        displayedPending = nil
        displayedSyncFailed = false
        input.resignFirstResponder()
        isSyncingInput = true
        input.text = ""
        isSyncingInput = false
        cancelImageUploads()
        imageUploader = nil
        imageBrowser = nil
        updateSessionVisibility()
        tableView.reloadData()
        updateDraft()
    }

    private func updateSessionVisibility() {
        let resolvedName = isSessionVerified ? peerName : nil
        title = resolvedName ?? DirectMessageL10n.text("私信")
        if let resolvedName {
            peerTitleButton.configure(memberID: peerID, name: resolvedName)
            navigationItem.titleView = peerTitleButton
        } else {
            navigationItem.titleView = nil
        }
        navigationItem.rightBarButtonItem?.isEnabled = isSessionVerified
        composer.isHidden = !isSessionVerified
        if composerFadeView.isEnabled {
            composerFadeView.isHidden = !isSessionVerified
        }
        tableView.isHidden = !isSessionVerified && didLoadHistory
        setLatestVisible(isSessionVerified && hasNewerMessages, animated: false)
        _ = updateListBottomInset()
    }

    private func setLatestVisible(_ visible: Bool, animated: Bool) {
        guard latest.isHidden == visible else { return }
        guard animated, view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            latest.alpha = visible ? 1 : 0
            latest.transform = .identity
            latest.isHidden = !visible
            return
        }
        if visible {
            latest.alpha = 0
            latest.transform = CGAffineTransform(translationX: 0, y: 8).scaledBy(x: 0.94, y: 0.94)
            latest.isHidden = false
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.latest.alpha = 1
                self.latest.transform = .identity
            }
        } else {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseIn]) {
                self.latest.alpha = 0
                self.latest.transform = CGAffineTransform(translationX: 0, y: 6).scaledBy(x: 0.95, y: 0.95)
            } completion: { _ in
                if !self.hasNewerMessages || !self.isSessionVerified {
                    self.latest.isHidden = true
                    self.latest.transform = .identity
                }
            }
        }
    }

    private func closeForAccountChange() {
        cancelSessionWork()
        hideUnverifiedConversation()
        if let navigationController, navigationController.topViewController === self,
           navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: false)
        } else {
            showState(DirectMessageL10n.text("会话账号已切换"), action: nil, icon: "person.2.slash")
        }
    }

    private func showEmptyConversation(_ isEmpty: Bool) {
        showState(isEmpty ? DirectMessageL10n.text("还没有私信") : nil,
                  action: nil, icon: "bubble.left.and.bubble.right.fill")
    }

    private func showState(_ text: String?, action: String?, icon: String? = nil, isLoading: Bool = false) {
        stateView.isHidden = text == nil
        skeleton.isHidden = !isLoading
        guard let text, let icon else {
            stateView.button?.isHidden = true
            return
        }
        stateView.update(symbol: icon, title: text, actionTitle: action)
    }

    private func stateActionTapped() {
        guard loginRequired else {
            refresh(.retry)
            return
        }
        hideUnverifiedConversation()
        LoginWebViewController.open(from: self) { [weak self] in
            self?.loginRequired = false
            self?.refresh(.login, afterCurrent: true)
        }
    }

    @objc private func updateDraft() {
        guard isViewLoaded else { return }
        let draft = draftKey.map { drafts[$0] } ?? DirectMessageDrafts.Draft()
        let hidesTextWhileSending = draft.delivery == .sending && draft.pendingMessage != nil
        let desiredInputText = hidesTextWhileSending ? "" : draft.text
        if input.markedTextRange == nil, input.text != desiredInputText {
            isSyncingInput = true
            input.text = desiredInputText
            isSyncingInput = false
        }
        input.isEditable = isSessionVerified && !loginRequired
        addImage.isEnabled = input.isEditable
        stickerButton.isEnabled = input.isEditable
        configureAddImageButton(hasError: hasFailedUploads)
        let visibleAttachments = hidesTextWhileSending ? [] : draft.attachments
        attachments.render(visibleAttachments)
        attachmentSeparator.isHidden = visibleAttachments.isEmpty
        placeholder.isHidden = !input.text.isEmpty

        let nextPending = isSessionVerified ? draft.pendingMessage : nil
        let nextSyncFailed = draft.delivery == .awaitingSync && draft.syncFailed
        if displayedPending != nextPending || displayedSyncFailed != nextSyncFailed {
            let pendingAppeared = displayedPending == nil && nextPending != nil
            displayedPending = nextPending
            displayedSyncFailed = nextSyncFailed
            if didLoadHistory && isSessionVerified {
                let isEmpty = timeline.visibleMessages.isEmpty && pendingRowMessage == nil
                showEmptyConversation(isEmpty)
                reloadRows(anchor: scrollAnchor(), stickToBottom: pendingAppeared || followsLatest)
            }
        }

        let canEnableSubmit = canSubmit(draft)
        submit.isEnabled = canEnableSubmit

        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        config.setTitleFont(DirectMessageCell.font(.footnote, weight: .semibold))

        let label: String
        var statusIconName: String?
        var statusSpinning = false
        deliveryLabel.textColor = .secondaryLabel
        switch draft.delivery {
        case .idle:
            label = DirectMessageL10n.text("发送")
            config.image = UIImage(systemName: "arrow.up")
            config.baseBackgroundColor = canEnableSubmit ? .label : .tertiarySystemFill
            config.baseForegroundColor = canEnableSubmit ? Self.submitForeground : .tertiaryLabel
            deliveryLabel.text = nil
        case .sending:
            // 发送中 Loading 显示在消息气泡左侧，输入框保持安静不跳动。
            label = DirectMessageL10n.text("发送中")
            config.image = UIImage(systemName: "arrow.up")
            config.baseBackgroundColor = .tertiarySystemFill
            config.baseForegroundColor = .tertiaryLabel
            deliveryLabel.text = nil
        case .awaitingSync:
            if draft.syncFailed {
                label = DirectMessageL10n.text("刷新")
                config.image = UIImage(systemName: "arrow.clockwise")
                config.baseBackgroundColor = .label
                config.baseForegroundColor = Self.submitForeground
                statusIconName = "arrow.triangle.2.circlepath"
                deliveryLabel.text = DirectMessageL10n.text("已发送，待同步")
            } else {
                // 已发送等待历史刷新时 Loading 显示在气泡左侧，避免输入栏上下跳动。
                label = DirectMessageL10n.text("发送中")
                config.image = UIImage(systemName: "arrow.up")
                config.baseBackgroundColor = .tertiarySystemFill
                config.baseForegroundColor = .tertiaryLabel
                deliveryLabel.text = nil
            }
        case .checking:
            label = DirectMessageL10n.text("正在核对发送结果")
            config.image = UIImage(systemName: "arrow.up")
            config.baseBackgroundColor = .tertiarySystemFill
            config.baseForegroundColor = .tertiaryLabel
            deliveryLabel.text = nil
        case .failed(let message):
            label = DirectMessageL10n.text("重试")
            config.title = label
            config.baseBackgroundColor = .systemRed
            config.baseForegroundColor = .white
            statusIconName = "exclamationmark.circle.fill"
            deliveryLabel.text = message
            deliveryLabel.textColor = .systemRed
        case .unconfirmed:
            label = DirectMessageL10n.text("重试")
            config.title = label
            config.baseBackgroundColor = .systemRed
            config.baseForegroundColor = .white
            statusIconName = "exclamationmark.circle.fill"
            deliveryLabel.text = DirectMessageL10n.text("发送结果未确认，请核对会话。")
            deliveryLabel.textColor = .systemRed
        }
        if hasFailedUploads && !draft.delivery.waitsForHistory {
            statusIconName = "exclamationmark.circle.fill"
            statusSpinning = false
            deliveryLabel.text = DirectMessageL10n.text("图片上传失败")
            deliveryLabel.textColor = .systemRed
        } else if isUploadingImages && !draft.delivery.waitsForHistory {
            statusIconName = nil
            statusSpinning = true
            deliveryLabel.text = DirectMessageL10n.text("图片上传中…")
            deliveryLabel.textColor = .secondaryLabel
        }

        if config.title == nil {
            config.contentInsets = .zero
            config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5)
        } else {
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 4, bottom: 5, trailing: 4)
        }

        let hasDeliveryText = deliveryLabel.text != nil
        deliveryRow.isHidden = !hasDeliveryText
        deliveryLabel.isHidden = !hasDeliveryText
        if statusSpinning && hasDeliveryText {
            deliveryIcon.isHidden = true
            deliverySpinner.isHidden = false
            deliverySpinner.startAnimating()
        } else if let statusIconName, hasDeliveryText {
            deliverySpinner.stopAnimating()
            deliverySpinner.isHidden = true
            deliveryIcon.image = UIImage(systemName: statusIconName)
            deliveryIcon.tintColor = deliveryLabel.textColor
            deliveryIcon.isHidden = false
        } else {
            deliverySpinner.stopAnimating()
            deliverySpinner.isHidden = true
            deliveryIcon.isHidden = true
        }

        submit.configuration = config
        compactSubmitWidth.isActive = config.title == nil
        submit.accessibilityLabel = label
        updateInputHeight()
    }

    private func updateInputHeight() {
        guard input.bounds.width > 0, let inputHeight else { return }
        let measured = ceil(input.sizeThatFits(CGSize(width: input.bounds.width, height: .greatestFiniteMagnitude)).height)
        let minimum = max(44, ceil((input.font?.lineHeight ?? 20) + input.textContainerInset.top + input.textContainerInset.bottom))
        let limit = max(minimum, max(96, min(170, view.bounds.height * 0.22)))
        let height = min(max(measured, minimum), limit)
        if abs(inputHeight.constant - height) > 0.5 { inputHeight.constant = height }
        let shouldScroll = measured > limit
        if input.isScrollEnabled != shouldScroll { input.isScrollEnabled = shouldScroll }
    }

    @objc private func sendTapped() {
        guard submit.isEnabled, let key = draftKey, let identity, canRefresh else { return }
        if drafts[key].delivery == .awaitingSync {
            refresh(.sendSync, afterCurrent: true)
        } else if drafts[key].delivery == .unconfirmed {
            let alert = UIAlertController(title: DirectMessageL10n.text("发送结果未确认，请核对会话。"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: AccountsL10n.text("取消"), style: .cancel))
            alert.addAction(UIAlertAction(title: DirectMessageL10n.text("仍然重试"), style: .default) { [weak self] _ in
                self?.send(key: key, as: identity)
            })
            alert.view.tintColor = .label
            present(alert, animated: true)
        } else {
            send(key: key, as: identity)
        }
    }

    private func send(key: DirectMessageDrafts.Key, as identity: DirectMessageIdentity) {
        guard draftKey == key, self.identity == identity, canRefresh, !isUploadingImages, !hasFailedUploads else { return }
        guard let submission = drafts.beginSending(key) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let client = self.client
        let drafts = self.drafts
        let accountStore = self.accountStore
        Task { [weak self] in
            do {
                try await client.send(submission.content, to: key.peer, as: identity)
                drafts.finishSending(key, submission: submission, delivery: .awaitingSync)
                guard await accountStore.directMessageIdentity() == identity else { return }
                NotificationCenter.default.post(name: Self.conversationDidChange, object: nil)
                self?.refresh(.sent, afterCurrent: true)
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                let failure = error as? DirectMessageError
                switch failure {
                case .unconfirmed:
                    drafts.finishSending(key, submission: submission, delivery: .checking)
                    self?.refresh(.sendSync, afterCurrent: true)
                case .loginRequired, .sessionChanged:
                    drafts.finishSending(key, submission: submission, delivery: .failed(DirectMessageL10n.text("发送失败")))
                    if await accountStore.directMessageIdentity() == identity, self?.identity == identity {
                        self?.requireLogin()
                    }
                case .rejected(let message):
                    drafts.finishSending(key, submission: submission, delivery: .failed(message ?? DirectMessageL10n.text("发送失败")))
                default:
                    drafts.finishSending(key, submission: submission, delivery: .failed(DirectMessageL10n.text("发送失败")))
                }
            }
        }
    }
}

extension DirectMessageViewController {
    private var hasFailedUploads: Bool { imageUploader?.failedJobs.isEmpty == false }

    private var isUploadingImages: Bool { (imageUploader?.activeCount ?? 0) > 0 }

    /// 发送按钮可用：待同步时可点「重试同步」，否则需要有可发内容、不在输入法组字中、图片都已上传成功。
    private func canSubmit(_ draft: DirectMessageDrafts.Draft?) -> Bool {
        guard !loginRequired, didLoadHistory, let draft else { return false }
        return draft.delivery == .awaitingSync ||
            (draft.canSend && input.markedTextRange == nil && !isUploadingImages && !hasFailedUploads)
    }

    private func updateSubmitAvailability() {
        let draft = draftKey.map { drafts[$0] }
        let enabled = canSubmit(draft)
        submit.isEnabled = enabled
        if draft?.delivery == .idle || draft == nil, var config = submit.configuration {
            config.baseBackgroundColor = enabled ? .label : .tertiarySystemFill
            config.baseForegroundColor = enabled ? Self.submitForeground : .tertiaryLabel
            submit.configuration = config
        }
    }

    @discardableResult
    private func saveInput() -> Bool {
        guard !isSyncingInput, input.markedTextRange == nil, let key = draftKey,
              drafts[key].delivery != .sending else { return false }
        return drafts.edit(input.text, for: key)
    }

    @objc private func startImageInsertion() {
        guard input.isEditable, let key = draftKey, presentedViewController == nil else { return }
        // 不主动收起键盘：选图弹窗关闭后系统会把焦点还给输入框，打字中途插图不用再点一次输入框。
        let uploader: NewDiscussionImageUploader
        if let imageUploader {
            uploader = imageUploader
        } else {
            uploader = NewDiscussionImageUploader()
            uploader.presentingViewController = self
            uploader.sourceView = addImage
            uploader.onEnqueue = { [weak self] job in
                guard let self else { return }
                let thumbnail = ImageRenderer.downsampledImage(data: job.data, maxPixelSize: 512)
                drafts.addAttachment(.init(id: job.id, thumbnail: thumbnail, state: .uploading), for: key)
            }
            uploader.onSuccess = { [weak self] job, url in
                guard let self else { return }
                if let thumbnail = drafts[key].attachments.first(where: { $0.id == job.id })?.thumbnail {
                    DirectMessageImageLoader.seedThumbnail(thumbnail, for: url)
                }
                drafts.updateAttachment(job.id, state: .ready(url), for: key)
            }
            uploader.onFailure = { [weak self] job, _ in
                self?.drafts.updateAttachment(job.id, state: .failed, for: key)
            }
            uploader.onCountChange = { [weak self] _ in self?.updateDraft() }
            imageUploader = uploader
        }
        if uploader.failedJobs.isEmpty {
            uploader.start()
        } else {
            let alert = UIAlertController(title: DirectMessageL10n.text("图片上传失败"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: AccountsL10n.text("取消"), style: .cancel))
            alert.addAction(UIAlertAction(title: DirectMessageL10n.text("忽略失败图片"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                let ids = uploader.failedJobs.map(\.id)
                uploader.discardFailed()
                ids.forEach { self.drafts.removeAttachment($0, from: key) }
            })
            alert.addAction(UIAlertAction(title: DirectMessageL10n.text("重试"), style: .default) { [weak self] _ in
                self?.imageUploader?.retryFailed()
            })
            alert.view.tintColor = .label
            present(alert, animated: true)
        }
    }

    private func cancelImageUploads() {
        guard let imageUploader else { return }
        imageUploader.cancelAll()
        if let ownerID { drafts.removeUnfinishedAttachments(from: .init(owner: ownerID, peer: peerID)) }
    }

    private func removeAttachment(_ id: String) {
        guard let key = draftKey else { return }
        drafts.removeAttachment(id, from: key)
        imageUploader?.removeJob(id: id)
    }

    private func previewAttachment(_ id: String) {
        guard presentedViewController == nil, let key = draftKey,
              let attachment = drafts[key].attachments.first(where: { $0.id == id }) else { return }
        if let url = attachment.url {
            showImage(url)
        } else if let thumbnail = attachment.thumbnail {
            let browser = DetailPhotoBrowserPresenter(localImage: thumbnail)
            imageBrowser = browser
            browser.present(from: self, initialIndex: 0)
        }
    }

    private func showImage(_ url: URL) {
        guard isSessionVerified, presentedViewController == nil else { return }
        let browser = DetailPhotoBrowserPresenter(imageURLs: [url], loadRemotePhoto: DirectMessageImageLoader.photo)
        imageBrowser = browser
        browser.present(from: self, initialIndex: 0)
    }
}

// MARK: - 表情面板

extension DirectMessageViewController: UIGestureRecognizerDelegate {
    private func makeStickerPanel() -> UIInputView {
        let panel = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 300), inputViewStyle: .keyboard)
        panel.allowsSelfSizing = true
        let picker = NodeSeekStickerPickerView()
        picker.onSelectSticker = { [weak self] item in self?.insertSticker(item.token) }
        // 回复区的贴纸视图默认隐藏、带卡片底色；放进键盘面板时直接显示并融入键盘背景。
        picker.isHidden = false
        picker.backgroundColor = .clear
        picker.layer.cornerRadius = 0
        picker.accessibilityIdentifier = "direct-message-sticker-panel"
        panel.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: panel.topAnchor),
            picker.leadingAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.trailingAnchor),
            picker.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor)
        ])
        let height = panel.heightAnchor.constraint(equalToConstant: stickerPanelTargetHeight)
        height.isActive = true
        stickerPanelHeight = height
        return panel
    }

    /// 与文字键盘等高；还没见过键盘时先用常见高度。
    private var stickerPanelTargetHeight: CGFloat {
        max(216, (typingKeyboardHeight ?? 300) + Self.stickerPanelHeightAdjustment)
    }

    private var isShowingStickers: Bool {
        input.inputView != nil && input.inputView === stickerPanel
    }

    private func configureStickerButton(animated: Bool = false) {
        guard animated else {
            applyStickerButtonConfiguration()
            return
        }
        // 图标和面板同时切换，淡入淡出比直接跳变更连贯。
        UIView.transition(with: stickerButton, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.applyStickerButtonConfiguration()
        }
    }

    private func applyStickerButtonConfiguration() {
        var config = UIButton.Configuration.plain()
        let showing = isShowingStickers
        config.image = UIImage(systemName: showing ? "keyboard" : "face.smiling")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        stickerButton.configuration = config
        stickerButton.accessibilityLabel = showing ? DirectMessageL10n.text("文字键盘") : DirectMessageL10n.text("表情")
    }

    @objc private func toggleStickerPanel() {
        guard input.isEditable else { return }
        if isShowingStickers {
            switchInput(to: nil)
            return
        }
        guard !isStickerMediaPrepared else {
            showStickerPanel()
            return
        }
        inputSession += 1
        let session = inputSession
        Task { [weak self] in
            guard let self else { return }
            // 表情图走站内地址，先同步网页 Cookie，避免被 Cloudflare 拦下显示成文字。
            await stickerCookieSession.prepareMediaRequest()
            isStickerMediaPrepared = true
            guard session == inputSession, view.window != nil, input.isEditable else { return }
            showStickerPanel()
        }
    }

    private func showStickerPanel() {
        stickerPanelHeight?.constant = stickerPanelTargetHeight
        switchInput(to: stickerPanel)
    }

    private func switchInput(to inputView: UIView?) {
        inputSession += 1
        input.inputView = inputView
        configureStickerButton(animated: true)
        if input.isFirstResponder {
            input.reloadInputViews()
        } else {
            input.becomeFirstResponder()
        }
    }

    @objc private func inputTappedWhileStickers() {
        guard isShowingStickers, input.isFirstResponder else { return }
        switchInput(to: nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private func insertSticker(_ token: String) {
        guard input.isEditable, input.markedTextRange == nil,
              draftKey.map({ drafts[$0].delivery != .sending }) ?? true else { return }
        let selection = input.selectedRange
        let result = StickerTokenInsertion.inserting(token: token, into: input.text, selectedRange: selection)
        let replacement = (result.text as NSString).substring(
            with: NSRange(location: selection.location, length: result.selectedRange.location - selection.location)
        )
        // 走系统输入通道插入，撤销、草稿保存和高度更新都沿用打字的路径。
        input.insertText(replacement)
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard input.isFirstResponder,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = view.window else { return }
        let height = window.bounds.maxY - window.convert(frame, from: nil).minY
        // 外接键盘或收起时只剩很窄的条，不拿来对齐。
        guard height > 150 else { return }
        if input.inputView == nil {
            typingKeyboardHeight = height
        } else if isShowingStickers, let typingKeyboardHeight, abs(typingKeyboardHeight - height) > 0.5 {
            // 系统摆放面板时可能另加底部安全区；记下差值并校正一次，之后切换输入栏不再上下跳。
            // 差值限定在合理范围，目标高度不再变化时停止，避免反复重载输入视图。
            Self.stickerPanelHeightAdjustment = min(100, max(-100, Self.stickerPanelHeightAdjustment + typingKeyboardHeight - height))
            guard let constraint = stickerPanelHeight, abs(constraint.constant - stickerPanelTargetHeight) > 0.5 else { return }
            constraint.constant = stickerPanelTargetHeight
            input.reloadInputViews()
        }
    }
}

extension DirectMessageViewController: UITextViewDelegate {
    func textViewDidEndEditing(_ textView: UITextView) {
        inputSession += 1
        if textView.inputView != nil {
            textView.inputView = nil
            configureStickerButton()
        }
        saveInput()
    }

    /// 发送中输入框显示为空且草稿不接收修改，此时输入的文字会在发送结束时被覆盖，所以先拦下。
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let key = draftKey else { return true }
        return drafts[key].delivery != .sending
    }

    func textViewDidChange(_ textView: UITextView) {
        if !saveInput() {
            placeholder.isHidden = !input.text.isEmpty
            updateSubmitAvailability()
            updateInputHeight()
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if textView.isFirstResponder { saveInput() }
        updateSubmitAvailability()
    }
}

extension DirectMessageViewController: UITableViewDataSource, UITableViewDelegate {
    private var earlierRowCount: Int { timeline.hasEarlier ? 1 : 0 }

    private var minScrollOffsetY: CGFloat {
        -tableView.adjustedContentInset.top
    }

    private var maxScrollOffsetY: CGFloat {
        max(minScrollOffsetY, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
    }

    private var isAtBottom: Bool {
        tableView.contentOffset.y >= maxScrollOffsetY - 30
    }

    private struct ScrollAnchor {
        let messageID: Int
        let offset: CGFloat
    }

    private func scrollAnchor() -> ScrollAnchor? {
        let messages = timeline.visibleMessages
        for row in tableView.indexPathsForVisibleRows?.sorted() ?? [] {
            let offset = row.row - earlierRowCount
            guard offset >= 0, offset < messages.count else { continue }
            let message = messages[messages.startIndex + offset]
            return ScrollAnchor(messageID: message.id, offset: tableView.contentOffset.y - tableView.rectForRow(at: row).minY)
        }
        return nil
    }

    private func reloadRows(anchor: ScrollAnchor?, stickToBottom: Bool) {
        applyingRows = true
        defer { applyingRows = false }
        tableView.reloadData()
        tableView.layoutIfNeeded()
        if stickToBottom {
            scrollToLatest()
        } else if let anchor {
            restore(anchor)
        }
    }

    private func restore(_ anchor: ScrollAnchor) {
        let messages = timeline.visibleMessages
        guard let index = messages.firstIndex(where: { $0.id == anchor.messageID }) else { return }
        let row = IndexPath(row: index - messages.startIndex + earlierRowCount, section: 0)
        if tableView.cellForRow(at: row) == nil {
            tableView.scrollToRow(at: row, at: .top, animated: false)
        }
        // 滚动会把附近的预计行高替换成实际行高，按排版后的锚点迭代修正偏移直到收敛。
        for _ in 0..<12 {
            tableView.layoutIfNeeded()
            let y = min(max(minScrollOffsetY, tableView.rectForRow(at: row).minY + anchor.offset), maxScrollOffsetY)
            if abs(tableView.contentOffset.y - y) < 0.5 { break }
            tableView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        }
        tableView.layoutIfNeeded()
    }

    private func scrollToLatest(animated: Bool = false) {
        let count = tableView.numberOfRows(inSection: 0)
        guard count > 0, tableView.bounds.height > 0 else { return }
        followsLatest = true
        tableView.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: animated)
        if !animated {
            tableView.layoutIfNeeded()
            let targetY = maxScrollOffsetY
            if abs(tableView.contentOffset.y - targetY) > 0.5 {
                tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            }
        }
        hasNewerMessages = false
        setLatestVisible(false, animated: animated)
    }

    @objc private func latestTapped() {
        UISelectionFeedbackGenerator().selectionChanged()
        scrollToLatest(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !applyingRows, scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        loadEarlierIfNearTop()
        followsLatest = isAtBottom
        guard followsLatest else { return }
        hasNewerMessages = false
        setLatestVisible(false, animated: true)
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        followsLatest = false
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        loadEarlier()
    }

    /// 用户往上翻到接近顶部时自动展开更早的消息，不用再点按钮。
    private func loadEarlierIfNearTop() {
        guard earlierRowCount > 0, earlierTask == nil else { return }
        let top = -tableView.adjustedContentInset.top
        // 提前约一屏的三分之一开始准备，滑到顶时更早的消息已经接上
        guard tableView.contentOffset.y <= top + max(tableView.bounds.height / 3, 200) else { return }
        loadEarlier()
    }

    private var pendingRowMessage: DirectMessage? {
        guard isSessionVerified, let ownerID, let displayedPending else { return nil }
        return DirectMessage(
            id: -1,
            senderID: ownerID,
            receiverID: peerID,
            content: displayedPending.content,
            createdAt: displayedPending.createdAt,
            viewed: 1,
            isMarkdown: 1
        )
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard isSessionVerified else { return 0 }
        return timeline.visibleMessages.count + earlierRowCount + (pendingRowMessage == nil ? 0 : 1)
    }

    private var messageAppearance: DetailTextAppearance {
        let width = tableView.bounds.width > 0
            ? tableView.bounds.width
            : max(0, view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right)
        return DirectMessageCell.appearance(listWidth: width, traits: traitCollection)
    }

    private func cachedLayout(for message: DirectMessage, appearance: DetailTextAppearance) -> MessageLayout? {
        let key = NSNumber(value: message.id)
        if let cached = messageLayouts.object(forKey: key), cached.appearance == appearance,
           cached.content == message.content, cached.isMarkdown == message.isMarkdown {
            return cached
        }
        return nil
    }

    private func visibleRowsToLayout() -> [DirectMessage] {
        let messages = timeline.visibleMessages
        return (tableView.indexPathsForVisibleRows ?? []).compactMap { row in
            let index = messages.startIndex + row.row - earlierRowCount
            return messages.indices.contains(index) ? messages[index] : nil
        }
    }

    private func prepareLayouts(for messages: [DirectMessage]) async {
        let appearance = messageAppearance
        let token = layoutGeneration
        let missing = messages.filter { cachedLayout(for: $0, appearance: appearance) == nil }
        guard !missing.isEmpty else { return }
        let worker = Task.detached(priority: .userInitiated) {
            var completed: [(Int, MessageLayout)] = []
            for message in missing {
                guard !Task.isCancelled else { break }
                completed.append((message.id, MessageLayout(message, appearance: appearance)))
            }
            return completed
        }
        let completed = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, token == layoutGeneration, appearance == messageAppearance else { return }
        for (id, layout) in completed { messageLayouts.setObject(layout, forKey: NSNumber(value: id)) }
    }

    private func requestLayout(for message: DirectMessage) {
        pendingLayouts[message.id] = message
        guard isSessionVerified, layoutTask == nil else { return }
        layoutTask = Task { [weak self] in
            guard let self else { return }
            while !pendingLayouts.isEmpty && !Task.isCancelled {
                let requested = pendingLayouts
                pendingLayouts.removeAll()
                await prepareLayouts(for: Array(requested.values))
                guard !Task.isCancelled, isSessionVerified else { return }
                let appearance = messageAppearance
                let needsRefresh = visibleRowsToLayout().contains {
                    requested[$0.id] != nil && self.cachedLayout(for: $0, appearance: appearance) != nil
                }
                if needsRefresh {
                    reloadRows(anchor: scrollAnchor(), stickToBottom: followsLatest)
                }
            }
            layoutTask = nil
        }
    }

    private func openLink(_ url: URL) {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return }
        if let uid = UserProfileRouter.nativeUID(for: url) {
            navigationController?.pushViewController(UserProfileViewController(uid: uid), animated: true)
        } else if let route = NodeSeekPostRouteResolver.route(for: url, baseURL: NodeSeekSite.baseURL) {
            let post = PostSummary(id: route.postID, title: "", url: route.url, authorName: "",
                                   nodeName: nil, replyCount: 0, lastActivityText: nil)
            let detail = PostDetailRouter.createModule(post: post, page: route.page, initialAnchorID: route.anchorID)
            navigationController?.pushViewController(detail, animated: true)
        } else {
            present(SFSafariViewController(url: url), animated: true)
        }
    }

    private func isSameGroup(_ first: DirectMessage, _ second: DirectMessage) -> Bool {
        first.senderID == second.senderID && abs(second.createdAt.timeIntervalSince(first.createdAt)) < 120
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if earlierRowCount > 0 && indexPath.row == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "earlier", for: indexPath) as? DirectMessageEarlierCell
                ?? DirectMessageEarlierCell(style: .default, reuseIdentifier: "earlier")
            cell.configure(loading: isLoadingEarlier)
            return cell
        }
        let messages = timeline.visibleMessages
        let messageOffset = indexPath.row - earlierRowCount
        if messageOffset == messages.count, let pending = pendingRowMessage,
           let cell = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath) as? DirectMessageCell {
            let previous = messages.last
            let showDate = previous == nil
                || pending.createdAt.timeIntervalSince(previous!.createdAt) > 10 * 60
            let isContinuation = !showDate && previous.map { isSameGroup($0, pending) } == true
            let senderName = ownerName ?? DirectMessageL10n.text("我")
            let appearance = messageAppearance
            let layout = cachedLayout(for: pending, appearance: appearance) ?? {
                let built = MessageLayout(pending, appearance: appearance)
                messageLayouts.setObject(built, forKey: NSNumber(value: pending.id))
                return built
            }()
            cell.configure(
                pending,
                fromCurrentUser: true,
                showDate: showDate,
                isContinuation: isContinuation,
                showAvatar: true,
                continuesBelow: false,
                sendingStatus: displayedSyncFailed ? .syncFailed : .sending,
                senderName: senderName,
                appearance: appearance,
                blocks: layout.blocks,
                textOffset: layout.textOffset,
                openURL: { [weak self] url in self?.openLink(url) },
                openImage: { [weak self] url in self?.showImage(url) },
                openSender: { [weak self] in
                    self?.navigationController?.pushViewController(UserProfileViewController(uid: pending.senderID), animated: true)
                },
                onRetrySync: { [weak self] in self?.refresh(.sendSync, afterCurrent: true) }
            )
            return cell
        }
        let index = messages.startIndex + messageOffset
        guard messages.indices.contains(index),
              let cell = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath) as? DirectMessageCell else {
            return UITableViewCell()
        }
        let message = messages[index]
        let showDate = index == timeline.messages.startIndex
            || message.createdAt.timeIntervalSince(timeline.messages[index - 1].createdAt) > 10 * 60
        let isContinuation = !showDate && index > timeline.messages.startIndex && isSameGroup(timeline.messages[index - 1], message)
        let nextMessage: DirectMessage? = index + 1 < messages.endIndex ? timeline.messages[index + 1] : pendingRowMessage
        let continuesBelow = nextMessage.map {
            isSameGroup(message, $0) && $0.createdAt.timeIntervalSince(message.createdAt) <= 10 * 60
        } ?? false
        let showAvatar = !continuesBelow
        let isOwnMessage = message.senderID == ownerID
        let senderName = isOwnMessage ? ownerName ?? DirectMessageL10n.text("我") : title ?? DirectMessageL10n.text("私信")
        let appearance = messageAppearance
        let layout = cachedLayout(for: message, appearance: appearance)
        if layout == nil { requestLayout(for: message) }
        cell.configure(message, fromCurrentUser: isOwnMessage, showDate: showDate, isContinuation: isContinuation,
                       showAvatar: showAvatar, continuesBelow: continuesBelow, senderName: senderName,
                       appearance: appearance, blocks: layout?.blocks ?? [],
                       textOffset: layout?.textOffset ?? 0,
                       openURL: { [weak self] url in self?.openLink(url) },
                       openImage: { [weak self] url in self?.showImage(url) },
                       openSender: { [weak self] in
                           self?.navigationController?.pushViewController(UserProfileViewController(uid: message.senderID), animated: true)
                       })
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if cell is DirectMessageCell { keyboardDismiss?.register(cell.contentView) }
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if cell is DirectMessageCell { keyboardDismiss?.unregister(cell.contentView) }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        // 保留点按，方便旁白用户和内容不满一屏、无法滚动时加载
        guard indexPath.row == 0 else { return }
        loadEarlier()
    }

    private func loadEarlier() {
        guard earlierRowCount > 0, earlierTask == nil, isSessionVerified else { return }
        let indexPath = IndexPath(row: 0, section: 0)
        let oldFirst = timeline.visibleMessages.first?.id
        var candidate = timeline
        candidate.showEarlier()
        let inserted = candidate.visibleMessages.count - timeline.visibleMessages.count
        guard inserted > 0 else { return }
        isLoadingEarlier = true
        (tableView.cellForRow(at: indexPath) as? DirectMessageEarlierCell)?.configure(loading: true)
        earlierTask = Task { [weak self] in
            guard let self else { return }
            await prepareLayouts(for: Array(candidate.visibleMessages.prefix(inserted)))
            guard !Task.isCancelled, isSessionVerified else { return }
            earlierTask = nil
            isLoadingEarlier = false
            guard timeline.visibleMessages.first?.id == oldFirst else { return }
            showEarlierRows()
        }
    }

    private func showEarlierRows() {
        let anchor = scrollAnchor()
        followsLatest = false
        let oldCount = timeline.visibleMessages.count
        timeline.showEarlier()
        let inserted = timeline.visibleMessages.count - oldCount
        guard inserted > 0 else { return }
        let rows = (earlierRowCount..<(earlierRowCount + inserted)).map { IndexPath(row: $0, section: 0) }
        applyingRows = true
        defer { applyingRows = false }
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            if earlierRowCount == 0 {
                tableView.deleteRows(at: [IndexPath(row: 0, section: 0)], with: .none)
            } else if let cell = tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? DirectMessageEarlierCell {
                cell.configure(loading: false)
            }
            tableView.insertRows(at: rows, with: .none)
            tableView.endUpdates()
            if let anchor { restore(anchor) }
        }
    }
}

/// 导航栏对方头像与昵称按钮，点击直达对方主页。
private final class DirectMessagePeerTitleButton: UIButton {
    private let avatarView = UIImageView()
    private let nameLabel = UILabel()
    private var loadedMemberID: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "direct-message-peer-title"
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = 13
        avatarView.layer.borderWidth = 0.5
        avatarView.backgroundColor = .tertiarySystemFill
        avatarView.isUserInteractionEnabled = false

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.numberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.isUserInteractionEnabled = false

        addSubview(avatarView)
        addSubview(nameLabel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            widthAnchor.constraint(lessThanOrEqualToConstant: 210),
            avatarView.leadingAnchor.constraint(equalTo: leadingAnchor),
            avatarView.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 26),
            avatarView.heightAnchor.constraint(equalToConstant: 26),
            nameLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateBorderColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }

    override var intrinsicContentSize: CGSize {
        let nameWidth = nameLabel.intrinsicContentSize.width
        return CGSize(width: min(210, 26 + 8 + nameWidth), height: 36)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateBorderColor()
        }
    }

    func configure(memberID: Int, name: String) {
        nameLabel.text = name
        updateTypography()
        accessibilityLabel = String(format: DetailListStrings.text("view-profile"), name)
        invalidateIntrinsicContentSize()
        guard loadedMemberID != memberID else { return }
        loadedMemberID = memberID
        avatarView.image = nil
        AvatarImageLoader.shared.loadAvatar(
            into: avatarView,
            postID: "dm-title-\(memberID)",
            avatarURL: NodeSeekNotificationURLBuilder.avatarURL(memberID: memberID)
        )
    }

    func updateTypography() {
        nameLabel.font = AppTypography.font(basePointSize: 16, weight: .semibold)
        invalidateIntrinsicContentSize()
    }

    private func updateBorderColor() {
        avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).resolvedColor(with: traitCollection).cgColor
    }
}

/// 顶部「加载更早消息」轻胶囊行。
private final class DirectMessageEarlierCell: UITableViewCell {
    private let pill = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let titleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        accessibilityIdentifier = "direct-message-earlier"
        accessibilityTraits.insert(.button)

        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.backgroundColor = .secondarySystemBackground
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 0.5
        contentView.addSubview(pill)

        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        spinner.hidesWhenStopped = true

        titleLabel.text = DirectMessageL10n.text("加载更早消息")
        titleLabel.textColor = .secondaryLabel
        titleLabel.numberOfLines = 1

        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(stack)

        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            pill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 16),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -6)
        ])
        updateBorderColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.layer.cornerRadius = pill.bounds.height / 2
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateBorderColor()
        }
    }

    func configure(loading: Bool) {
        titleLabel.font = DirectMessageCell.font(.footnote, weight: .medium)
        titleLabel.text = DirectMessageL10n.text("加载更早消息")
        accessibilityLabel = titleLabel.text
        if loading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    private func updateBorderColor() {
        pill.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).resolvedColor(with: traitCollection).cgColor
    }
}

extension DirectMessageViewController {
    /// 刷新的触发来源，调试版显示在页面顶部，便于确认定时、推送等刷新是否真的触发。
    enum RefreshTrigger {
        case appear, foreground, timer, push, pushUnknownPeer, manual, pull, retry, login, sent, sendSync, account, queued

        var debugName: String {
            switch self {
            case .appear: "进入页面"
            case .foreground: "回到前台"
            case .timer: "定时"
            case .push: "推送"
            case .pushUnknownPeer: "推送（未识别发送人）"
            case .manual: "菜单刷新"
            case .pull: "下拉刷新"
            case .retry: "重试"
            case .login: "登录后"
            case .sent: "发送后"
            case .sendSync: "确认发送"
            case .account: "切换账号"
            case .queued: "排队"
            }
        }
    }
}

#if DEBUG
/// 仅调试版：页面顶部的刷新状态胶囊，不拦截点击。
private final class DirectMessageDebugRefreshLabel: UIView {
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    func install(in view: UIView) {
        isUserInteractionEnabled = false
        accessibilityIdentifier = "direct-message-debug-refresh"
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / UIScreen.main.scale
        layer.borderColor = UIColor.separator.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        label.font = AppTypography.monospacedDigitFont(basePointSize: 11, weight: .medium)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        spinner.color = .secondaryLabel
        spinner.hidesWhenStopped = true

        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        view.addSubview(self)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            topAnchor.constraint(equalTo: safe.topAnchor, constant: 4),
            centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -12)
        ])
    }

    func show(_ text: String, isLoading: Bool) {
        guard superview != nil else { return }
        superview?.bringSubviewToFront(self)
        isHidden = false
        label.text = text
        if isLoading { spinner.startAnimating() } else { spinner.stopAnimating() }
        // 每次状态变化闪一下，连续触发时也能看出来
        alpha = 0.4
        UIView.animate(withDuration: 0.25) { self.alpha = 1 }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = UIColor.separator.cgColor
    }
}
#endif
