//
//  NotificationViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import SafariServices
import TabStripKit
import UIKit

@MainActor
final class NotificationViewController: UIViewController {
    private enum DisplayMode {
        case content
        case loading
        case error
        case loginRequired
    }

    private let client: NodeSeekNotificationClientProtocol
    private let currentAccountStore: CurrentAccountStore
    private let pages = NodeSeekNotificationTab.allCases.map { NotificationListPage(tab: $0) }
    private lazy var pager = TabPager<NodeSeekNotificationTab> { [pages] tab in pages[tab.rawValue] }
    private let backGestureEdge = PagingBackGestureEdge()
    private var currentPage: NotificationListPage { pages[selectedTab.rawValue] }
    private let segmentedControl = UISegmentedControl()
    private let errorView = UserContentErrorView(accessibilityIdentifier: "notification-error-view")
    private let loginPromptView = NotificationLoginPromptView()
    /// 加载失败或标记已读前判断登录状态。
    private let isLoggedIn: @MainActor () async -> Bool
    private var browserButton: UIBarButtonItem?
    private var markAllButton: UIBarButtonItem?
    private var isMarkingAllRead = false
    private var pendingReadIDs: [NodeSeekNotificationTab: Set<Int>] = [:]
    /// 服务端已确认已读的记录。已读提交前发出的列表请求可能晚到，写入时据此保持已读，避免红点重现。
    private var confirmedReadIDs: [NodeSeekNotificationTab: Set<Int>] = [:]

    private var selectedTab: NodeSeekNotificationTab
    private var displayMode: DisplayMode = .content
    private var atMeRecords: [NodeSeekNotificationRecord] = []
    private var replyRecords: [NodeSeekNotificationRecord] = []
    private var messageRecords: [NodeSeekMessageConversationRecord] = []
    private var loadedTabs: Set<NodeSeekNotificationTab> = []
    private var unreadCount: NodeSeekNotificationUnreadCount = .zero
    private var currentUserID: Int?
    private var unreadCountToken = 0
    private var loadToken = 0
    private var hasAppeared = false
    private let directMessages: DirectMessageLoading?
    private let peerReadSettings: DirectMessagePeerReadSettings

    init(
        initialTab: NodeSeekNotificationTab = .atMe,
        client: NodeSeekNotificationClientProtocol? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        isLoggedIn: (@MainActor () async -> Bool)? = nil,
        directMessages: DirectMessageLoading? = nil,
        peerReadSettings: DirectMessagePeerReadSettings = .shared
    ) {
        self.isLoggedIn = isLoggedIn ?? { await TabLayoutAccountGate.isLoggedIn() }
        self.selectedTab = initialTab
        self.client = client ?? NodeSeekNotificationClient()
        self.currentAccountStore = currentAccountStore
        self.directMessages = directMessages
        self.peerReadSettings = peerReadSettings
        super.init(nibName: nil, bundle: nil)
        title = AppL10n.text("通知")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remoteNotificationDidArrive),
            name: .nodeSeekRemoteNotificationDidArrive,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(messageConversationDidChange),
            name: DirectMessageViewController.conversationDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(peerReadSettingDidChange),
            name: DirectMessagePeerReadSettings.didChangeNotification,
            object: peerReadSettings
        )
        setupUI()
        updateStateTextSize()
        loadCurrentUserID()
        loadUnreadCount()
        loadSelectedTab(showLoading: true)
    }

    @objc private func appTextSizeDidChange() {
        updateStateTextSize()
        pages.forEach { $0.updateTextSize() }
    }

    private func updateStateTextSize() {
        loginPromptView.updateTextSize()
        errorView.updateTextSize()
    }

    /// 前台收到推送：正在显示时静默刷新计数和当前列表。其他分类的缓存作废，切过去时重新加载。
    /// 不在屏幕上时回到本页会经 viewWillAppear 刷新。
    @objc private func remoteNotificationDidArrive() {
        let invalidatedTabs = loadedTabs.subtracting([selectedTab])
        loadedTabs.subtract(invalidatedTabs)
        invalidatedTabs.forEach(renderList)
        guard isViewLoaded, view.window != nil else { return }
        AppLog.info(.service, "[通知已读] 前台收到推送，刷新通知 selected=\(selectedTab.title)")
        loadUnreadCount()
        loadSelectedTab(showLoading: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 首次出现已在 viewDidLoad 加载；之后每次回到本页（切 Tab、从详情返回）都静默刷新
        guard hasAppeared else {
            hasAppeared = true
            return
        }
        loadCurrentUserID()
        loadUnreadCount()
        loadSelectedTab(showLoading: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let navigationController, navigationController.topViewController === self,
              navigationController.viewControllers.count > 1 else { return }
        backGestureEdge.install(over: pager.view)
    }

    private func setupUI() {
        view.backgroundColor = UIColor.systemBackground
        configureNavigationItems()
        configureSegmentedControl()
        for page in pages {
            page.tableView.dataSource = self
            page.tableView.delegate = self
            page.refreshControl.addTarget(self, action: #selector(refreshTriggered(_:)), for: .valueChanged)
        }
        pager.onSelectionChanged = { [weak self] tab in self?.selectTab(tab) }

        errorView.onRetry = { [weak self] in
            self?.loadUnreadCount()
            self?.loadSelectedTab(showLoading: true)
        }

        loginPromptView.onLogin = { [weak self] in
            self?.showLogin()
        }

        let segmentedContainer = UIView()
        segmentedContainer.translatesAutoresizingMaskIntoConstraints = false
        segmentedContainer.backgroundColor = UIColor.systemBackground
        segmentedContainer.addSubview(segmentedControl)

        view.addSubview(segmentedContainer)
        addChild(pager)
        pager.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.setPages(NodeSeekNotificationTab.allCases, selected: selectedTab)
        view.addSubview(errorView)
        view.addSubview(loginPromptView)

        NSLayoutConstraint.activate([
            segmentedContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            segmentedContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            segmentedContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            segmentedContainer.heightAnchor.constraint(equalToConstant: 52),

            // 分段控件贴安全区：iPhone Duo 外屏状态栏和导航栏竖排在侧边。
            segmentedControl.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            segmentedControl.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            segmentedControl.centerYAnchor.constraint(equalTo: segmentedContainer.centerYAnchor),

            pager.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            pager.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            pager.view.topAnchor.constraint(equalTo: segmentedContainer.bottomAnchor),
            pager.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            errorView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            errorView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),

            loginPromptView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            loginPromptView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            loginPromptView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            loginPromptView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32)
        ])

        applyDisplayState()
    }

    private func configureNavigationItems() {
        let browserButton = UIBarButtonItem(
            image: UIImage(systemName: "safari"),
            style: .plain,
            target: self,
            action: #selector(openInBrowserTapped)
        )
        browserButton.accessibilityLabel = AppL10n.text("在浏览器打开")
        self.browserButton = browserButton

        let markAllButton = UIBarButtonItem(
            image: UIImage(systemName: "envelope.open"),
            style: .plain,
            target: self,
            action: #selector(markAllReadTapped)
        )
        markAllButton.accessibilityLabel = NSLocalizedString("全部标为已读", comment: "")
        self.markAllButton = markAllButton

        navigationItem.rightBarButtonItems = [markAllButton, browserButton]
        updateMarkAllButton()
    }

    private func configureSegmentedControl() {
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        for (index, tab) in NodeSeekNotificationTab.allCases.enumerated() {
            segmentedControl.insertSegment(withTitle: tab.title, at: index, animated: false)
        }
        segmentedControl.selectedSegmentIndex = selectedTab.rawValue
        segmentedControl.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        updateSegmentTitles()
    }

    private func loadCurrentUserID() {
        Task { [weak self] in
            guard let self else { return }
            currentUserID = await currentAccountStore.snapshot()?.account.nodeSeekUID
            pages[NodeSeekNotificationTab.message.rawValue].tableView.reloadData()
        }
    }

    private func loadUnreadCount(
        publishUpdate: Bool = true,
        postReadStateChangeOnFailure: Bool = false
    ) {
        unreadCountToken += 1
        let token = unreadCountToken
        Task { [weak self] in
            guard let self else { return }
            await refreshUnreadCount(
                token: token,
                publishUpdate: publishUpdate,
                postReadStateChangeOnFailure: postReadStateChangeOnFailure
            )
        }
    }

    private func refreshUnreadCount(
        token: Int,
        publishUpdate: Bool,
        postReadStateChangeOnFailure: Bool
    ) async {
        do {
            let loadedUnreadCount = try await client.loadUnreadCount()
            guard token == unreadCountToken else { return }
            applyServerUnreadCount(loadedUnreadCount, publishUpdate: publishUpdate)
        } catch {
            guard token == unreadCountToken else { return }
            if postReadStateChangeOnFailure {
                postNotificationReadStateChange()
            }
            AppLog.warning(.service, "\(NotificationReadTrace.label) 未读数刷新失败: \(error.localizedDescription)")
            if error as? NodeSeekNotificationClientError == .sessionExpired { showLoginRequired(showToast: false) }
        }
    }

    private func applyServerUnreadCount(_ loadedUnreadCount: NodeSeekNotificationUnreadCount, publishUpdate: Bool = true) {
        AppLog.info(.service, "\(NotificationReadTrace.label) 应用未读数 selected=\(selectedTab.title), local={\(unreadCount.debugSummary)}, server={\(loadedUnreadCount.debugSummary)}")
        unreadCount = loadedUnreadCount
        updateSegmentTitles()
        updateMarkAllButton()
        if publishUpdate {
            NodeSeekNotificationUnreadCountEvent.post(loadedUnreadCount)
        }
    }

    /// 提交报错不代表服务端没处理（例如 WebKit 拿不到脚本返回值），先查一次未读数再决定是否提示。
    /// 返回服务端已无未读的分类；查询失败时返回空集，按失败提示原错误。
    private func tabsClearedOnServer(after failedTabs: [NodeSeekNotificationTab]) async -> (cleared: Set<NodeSeekNotificationTab>, count: NodeSeekNotificationUnreadCount?) {
        guard !failedTabs.isEmpty else { return ([], nil) }
        unreadCountToken += 1
        let token = unreadCountToken
        do {
            let serverCount = try await client.loadUnreadCount()
            let cleared = Set(failedTabs.filter { serverCount.count(for: $0) == 0 })
            AppLog.info(.service, "\(NotificationReadTrace.label) 失败后核对未读数 failed=\(failedTabs.map(\.title)), cleared=\(cleared.map(\.title)), server={\(serverCount.debugSummary)}")
            // 期间有更新的未读数请求时，只用来判断是否清零，不覆盖界面计数。
            return (cleared, token == unreadCountToken ? serverCount : nil)
        } catch {
            AppLog.warning(.service, "\(NotificationReadTrace.label) 失败后核对未读数失败: \(error.localizedDescription)")
            return ([], nil)
        }
    }

    private func refreshUnreadCountAfterReadStateChange() {
        markCurrentAccountNotificationStateStale()
        loadUnreadCount(
            publishUpdate: true,
            postReadStateChangeOnFailure: true
        )
    }

    private func loadSelectedTab(showLoading: Bool) {
        let tab = selectedTab
        loadToken += 1
        let token = loadToken
        if showLoading, loadedTabs.contains(tab) == false {
            displayMode = .loading
            applyDisplayState()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                switch tab {
                case .atMe:
                    let records = try await client.loadAtMe()
                    guard token == loadToken, tab == selectedTab else { return }
                    atMeRecords = keepingConfirmedReads(records, tab: tab)
                case .reply:
                    let records = try await client.loadReplies()
                    guard token == loadToken, tab == selectedTab else { return }
                    replyRecords = keepingConfirmedReads(records, tab: tab)
                case .message:
                    let records = try await client.loadMessageConversations()
                    guard token == loadToken, tab == selectedTab else { return }
                    let confirmed = confirmedReadIDs[.message, default: []]
                    messageRecords = records.map { record in
                        var updated = record
                        if confirmed.contains(record.maxID) { updated.markViewed() }
                        return updated
                    }
                }
                loadedTabs.insert(tab)
                finishLoading(tab: tab, token: token)
            } catch NodeSeekNotificationClientError.sessionExpired {
                guard token == loadToken, tab == selectedTab else { return }
                showLoginRequired(showToast: false)
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                showError(UserFacingError.message(for: error, fallback: AppL10n.text("通知加载失败，请稍后刷新。")), tab: tab, token: token)
            }
        }
    }

    private func keepingConfirmedReads(
        _ records: [NodeSeekNotificationRecord],
        tab: NodeSeekNotificationTab
    ) -> [NodeSeekNotificationRecord] {
        let confirmed = confirmedReadIDs[tab, default: []]
        guard !confirmed.isEmpty else { return records }
        return records.map { record in
            var updated = record
            if confirmed.contains(record.id) { updated.markViewed() }
            return updated
        }
    }

    private func finishLoading(tab: NodeSeekNotificationTab, token: Int) {
        guard token == loadToken, tab == selectedTab else { return }
        currentPage.refreshControl.endRefreshing()
        displayMode = .content
        applyDisplayState()
        updateMarkAllButton()
    }

    private func showError(_ message: String, tab: NodeSeekNotificationTab, token: Int) {
        guard token == loadToken, tab == selectedTab else { return }
        // 未登录时接口只会返回 500 之类的错误，改为提示登录，避免看起来像故障
        Task { [weak self] in
            guard let self else { return }
            let loggedIn = await isLoggedIn()
            guard token == loadToken, tab == selectedTab else { return }
            guard loggedIn else {
                showLoginRequired(expired: false, showToast: false)
                return
            }
            currentPage.refreshControl.endRefreshing()
            displayMode = .error
            errorView.messageLabel.text = message
            applyDisplayState()
        }
    }

    private func showLogin() {
        LoginWebViewController.open(from: self) { [weak self] in
            // 本页在导航栈里时返回会经 viewWillAppear 刷新；弹出的情况在这里补一次
            guard let self, self.navigationController == nil else { return }
            self.loadUnreadCount()
            self.loadSelectedTab(showLoading: true)
        }
    }

    private func applyDisplayState() {
        updateStatusViews()
        renderList(selectedTab)
    }

    private func updateStatusViews() {
        errorView.isHidden = displayMode != .error
        loginPromptView.isHidden = displayMode != .loginRequired
    }

    private func renderList(_ tab: NodeSeekNotificationTab) {
        let page = pages[tab.rawValue]
        let isLoading = tab == selectedTab && displayMode == .loading
        let isEmpty = showsContent(for: tab) && recordCount(for: tab) == 0
        page.render(isLoading: isLoading, isEmpty: isEmpty)
    }

    private func showsContent(for tab: NodeSeekNotificationTab) -> Bool {
        tab == selectedTab ? displayMode == .content : loadedTabs.contains(tab)
    }

    private func canInteract(with tab: NodeSeekNotificationTab) -> Bool {
        tab == selectedTab && displayMode == .content && !pager.isTransitioning
    }

    private func tab(for tableView: UITableView) -> NodeSeekNotificationTab? {
        pages.first { $0.tableView === tableView }?.notificationTab
    }

    private func updateSegmentTitles() {
        for tab in NodeSeekNotificationTab.allCases {
            let count = unreadCount.count(for: tab)
            let title = count > 0 ? "\(tab.title) \(count)" : tab.title
            segmentedControl.setTitle(title, forSegmentAt: tab.rawValue)
        }
    }

    private func updateMarkAllButton() {
        // 本地未读数可能与服务端不同步，始终允许点击，只在提交中防止重复触发。
        markAllButton?.isEnabled = !isMarkingAllRead
    }

    private func recordCount(for tab: NodeSeekNotificationTab) -> Int {
        switch tab {
        case .atMe:
            return atMeRecords.count
        case .reply:
            return replyRecords.count
        case .message:
            return messageRecords.count
        }
    }

    @objc private func tabChanged() {
        // 横滑预览期间忽略点击，避免手势取消后跳到其他分类并加载消息。
        guard !pager.isTransitioning, let tab = NodeSeekNotificationTab(rawValue: segmentedControl.selectedSegmentIndex) else {
            segmentedControl.selectedSegmentIndex = selectedTab.rawValue
            return
        }
        pager.select(tab, animated: false)
    }

    private func selectTab(_ tab: NodeSeekNotificationTab) {
        let previousTab = selectedTab
        currentPage.refreshControl.endRefreshing()
        selectedTab = tab
        segmentedControl.selectedSegmentIndex = tab.rawValue
        if displayMode != .content {
            renderList(previousTab)
        }
        updateMarkAllButton()
        if loadedTabs.contains(tab) {
            loadToken += 1
            displayMode = .content
            updateStatusViews()
        } else {
            loadSelectedTab(showLoading: true)
        }
    }

    @objc private func refreshTriggered(_ sender: UIRefreshControl) {
        guard sender === currentPage.refreshControl else { return }
        loadUnreadCount()
        loadSelectedTab(showLoading: false)
    }

    @objc private func openInBrowserTapped() {
        openWebURL(selectedTab.webURL)
    }

    @objc private func markAllReadTapped() {
        NotificationReadTrace.$id.withValue(UUID().uuidString) {
            AppLog.info(.service, "\(NotificationReadTrace.label) 点击全部已读 scope=所有分类, selected=\(selectedTab.title), busy=\(isMarkingAllRead), before={\(unreadCount.debugSummary)}")
            markAllRead()
        }
    }

    private func markAllRead() {
        guard !isMarkingAllRead else { return }
        isMarkingAllRead = true
        updateMarkAllButton()
        Task { [weak self] in
            guard let self else { return }
            defer {
                isMarkingAllRead = false
                updateMarkAllButton()
            }
            guard let session = await currentAccountStore.sessionID else { return }
            guard await canMarkRead() else { return }
            BottomToast.show(NSLocalizedString("正在标记已读…", comment: ""), style: .progress, in: view)
            guard let tabs = await tabsToMarkAllRead() else {
                guard await currentAccountStore.sessionID == session else { return }
                showLoginRequired()
                return
            }
            var failedTabs: [(tab: NodeSeekNotificationTab, error: Error)] = []
            // 列表可能在预查或上一类提交期间才返回登录失效。
            for tab in tabs {
                guard await currentAccountStore.sessionID == session else {
                    AppLog.info(.service, "\(NotificationReadTrace.label) 账号已切换，停止全部已读")
                    return
                }
                guard displayMode != .loginRequired else { return }
                do {
                    try await client.markAllViewed(tab: tab)
                    markAllLocally(tab: tab)
                } catch NodeSeekNotificationClientError.sessionExpired {
                    guard await currentAccountStore.sessionID == session else { return }
                    showLoginRequired()
                    return
                } catch {
                    // 单个请求被取消只算这一类失败，其余分类照常提交，最后仍刷新计数。
                    failedTabs.append((tab, error))
                    AppLog.warning(.service, "\(NotificationReadTrace.label) 分类已读失败 tab=\(tab.title)")
                }
            }
            guard await currentAccountStore.sessionID == session else { return }
            let cleared = await tabsClearedOnServer(after: failedTabs.map(\.tab)).cleared
            cleared.forEach { markAllLocally(tab: $0) }
            let failures = failedTabs.filter { !cleared.contains($0.tab) }.map { failure in
                String.localizedStringWithFormat(
                    NSLocalizedString("notification.markAll.failure", comment: ""),
                    failure.tab.title,
                    NotificationMarkViewedFailureMessage.toast(for: failure.error)
                )
            }
            AppLog.info(.service, "\(NotificationReadTrace.label) 全部已读提交完成 failed=\(failures.count), local={\(unreadCount.debugSummary)}")
            if failures.isEmpty {
                BottomToast.show(NSLocalizedString("已全部标为已读", comment: ""), in: view)
            } else {
                BottomToast.show(failures.joined(separator: "\n"), style: .failure, in: view, duration: 8)
            }
            refreshUnreadCountAfterReadStateChange()
        }
    }

    /// 以点击时的服务端未读数决定提交哪些分类，本地计数可能已过期。
    /// 本地列表仍有未读行的分类也提交，否则切回该分类还会看到红点。
    /// 登录失效时返回 nil，其他查询失败或各分类都为 0 时仍提交全部分类。
    private func tabsToMarkAllRead() async -> [NodeSeekNotificationTab]? {
        let allTabs = NodeSeekNotificationTab.allCases
        // 让点击前发出的未读数请求失效，避免旧结果晚到后覆盖已读结果。
        unreadCountToken += 1
        do {
            let serverCount = try await client.loadUnreadCount()
            let unreadTabs = allTabs.filter { serverCount.count(for: $0) > 0 || hasCachedUnreadRows(tab: $0) }
            let tabs = unreadTabs.isEmpty ? Array(allTabs) : unreadTabs
            AppLog.info(.service, "\(NotificationReadTrace.label) 全部已读分类 server={\(serverCount.debugSummary)}, tabs=\(tabs.map(\.title))")
            return tabs
        } catch NodeSeekNotificationClientError.sessionExpired {
            return nil
        } catch {
            AppLog.warning(.service, "\(NotificationReadTrace.label) 未读数查询失败，提交全部分类: \(error.localizedDescription)")
            return Array(allTabs)
        }
    }

    private func canMarkRead() async -> Bool {
        guard displayMode != .loginRequired, await isLoggedIn() else {
            showLoginRequired(expired: false)
            return false
        }
        return displayMode != .loginRequired
    }

    private func showLoginRequired(expired: Bool = true, showToast: Bool = true) {
        AppLog.warning(.service, "\(NotificationReadTrace.label) 通知需要登录")
        loadToken += 1
        loadedTabs.removeAll()
        currentPage.refreshControl.endRefreshing()
        let message = expired ? NodeSeekNotificationClientError.sessionExpired.localizedDescription
            : NSLocalizedString("Sign in to NS Connect first.", comment: "")
        if expired || displayMode != .loginRequired { loginPromptView.messageLabel.text = message }
        displayMode = .loginRequired
        applyDisplayState()
        if showToast { BottomToast.show(message, style: .failure, in: view) }
    }

    private func hasCachedUnreadRows(tab: NodeSeekNotificationTab) -> Bool {
        guard loadedTabs.contains(tab) else { return false }
        switch tab {
        case .atMe: return atMeRecords.contains { !$0.isViewed }
        case .reply: return replyRecords.contains { !$0.isViewed }
        case .message: return messageRecords.contains { $0.isUnread(for: currentUserID) }
        }
    }

    private func markAllLocally(tab: NodeSeekNotificationTab) {
        switch tab {
        case .atMe: confirmedReadIDs[tab, default: []].formUnion(atMeRecords.map(\.id))
        case .reply: confirmedReadIDs[tab, default: []].formUnion(replyRecords.map(\.id))
        case .message:
            // 全部已读只清我收到的私信；最后一条是我发的会话保留对方的阅读状态，否则刷新后「对方未读」也回不来。
            let currentUserID = currentUserID
            confirmedReadIDs[tab, default: []].formUnion(
                messageRecords.filter { $0.isUnread(for: currentUserID) }.map(\.maxID)
            )
        }
        switch tab {
        case .atMe:
            atMeRecords = atMeRecords.map { record in
                var updated = record
                updated.markViewed()
                return updated
            }
        case .reply:
            replyRecords = replyRecords.map { record in
                var updated = record
                updated.markViewed()
                return updated
            }
        case .message:
            let currentUserID = currentUserID
            messageRecords = messageRecords.map { record in
                var updated = record
                if record.isUnread(for: currentUserID) { updated.markViewed() }
                return updated
            }
        }
        unreadCount.setCount(0, for: tab)
        updateSegmentTitles()
        updateMarkAllButton()
        pages[tab.rawValue].tableView.reloadData()
    }

    private func markRead(
        ids: [Int],
        tab: NodeSeekNotificationTab,
        showFailure: Bool
    ) {
        let previousUnreadCount = unreadCount
        let traceID = UUID().uuidString
        let source = showFailure ? "行内按钮" : "打开通知"
        AppLog.info(.service, "[通知已读] trace=\(traceID) \(source) tab=\(tab.title), records=\(ids), before={\(previousUnreadCount.debugSummary)}")
        // 只提交尚未在途的记录，避免同一条重复提交。
        let submitIDs = ids.filter { pendingReadIDs[tab, default: []].insert($0).inserted }
        guard !submitIDs.isEmpty else {
            AppLog.info(.service, "[通知已读] trace=\(traceID) 跳过重复提交")
            return
        }
        NotificationReadTrace.$id.withValue(traceID) {
            Task { [weak self] in
                guard let self else { return }
                defer { submitIDs.forEach { self.pendingReadIDs[tab]?.remove($0) } }
                guard await canMarkRead() else { return }
                if showFailure { BottomToast.show(NSLocalizedString("正在标记已读…", comment: ""), style: .progress, in: view) }
                do {
                    try await client.markViewed(ids: submitIDs, tab: tab)
                    confirmedReadIDs[tab, default: []].formUnion(submitIDs)
                    submitIDs.forEach { markRecordLocally(id: $0, tab: tab) }
                    AppLog.info(.service, "\(NotificationReadTrace.label) 本地已读 records=\(submitIDs), after={\(unreadCount.debugSummary)}")
                    if showFailure { BottomToast.show(AppL10n.text("已标为已读"), in: view) }
                    refreshUnreadCountAfterReadStateChange()
                } catch NodeSeekNotificationClientError.sessionExpired {
                    showLoginRequired()
                } catch {
                    AppLog.warning(.service, "\(NotificationReadTrace.label) 单条已读失败，核对未读数")
                    let check = await tabsClearedOnServer(after: [tab])
                    if let serverCount = check.count { applyServerUnreadCount(serverCount) }
                    if check.cleared.contains(tab) {
                        // 整个分类已无未读，这几条必然已读，按成功处理。
                        confirmedReadIDs[tab, default: []].formUnion(submitIDs)
                        submitIDs.forEach { markRecordLocally(id: $0, tab: tab) }
                        if showFailure { BottomToast.show(AppL10n.text("已标为已读"), in: view) }
                        markCurrentAccountNotificationStateStale()
                        return
                    }
                    // 网页重试后仍被中断时，手动标记已读需要提示失败。
                    if showFailure, !Task.isCancelled, !(error is CancellationError) {
                        BottomToast.show(NotificationMarkViewedFailureMessage.toast(for: error), style: .failure, in: view, duration: 8)
                    }
                }
            }
        }
    }

    private func markRecordLocally(id: Int, tab: NodeSeekNotificationTab) {
        switch tab {
        case .atMe:
            guard let index = atMeRecords.firstIndex(where: { $0.id == id }),
                  atMeRecords[index].isViewed == false else {
                return
            }
            atMeRecords[index].markViewed()
        case .reply:
            guard let index = replyRecords.firstIndex(where: { $0.id == id }),
                  replyRecords[index].isViewed == false else {
                return
            }
            replyRecords[index].markViewed()
        case .message:
            guard let index = messageRecords.firstIndex(where: { $0.maxID == id }),
                  messageRecords[index].isViewed == false else {
                return
            }
            messageRecords[index].markViewed()
        }

        unreadCount.decrement(for: tab)
        updateSegmentTitles()
        updateMarkAllButton()
        pages[tab.rawValue].tableView.reloadData()
    }

    private func openNotificationRecord(_ record: NodeSeekNotificationRecord, tab: NodeSeekNotificationTab) {
        let ids = unreadRecordIDs(samePostAs: record, tab: tab)
        if ids.isEmpty {
            AppLog.info(.service, "[通知已读] 同帖没有未读记录，跳过提交 tab=\(tab.title), record=\(record.id), local={\(unreadCount.debugSummary)}")
        } else {
            markRead(ids: ids, tab: tab, showFailure: false)
        }
        markPairedRecordsRead(for: record, from: tab)
        let detailViewController = PostDetailRouter.createModule(
            post: record.postSummary,
            page: record.commentPage,
            initialAnchorID: record.anchorID
        )
        navigationController?.pushViewController(detailViewController, animated: true)
    }

    private func openProfile(_ record: NodeSeekNotificationRecord) {
        navigationController?.pushViewController(
            UserProfileRouter.makeViewController(profileURL: record.profileURL),
            animated: true
        )
    }

    /// 打开帖子即读到了同帖里的所有 @ 或回复，同帖的未读通知一并标为已读。
    /// 点开的这条即使已读，也要收集同帖其他未读。
    private func unreadRecordIDs(samePostAs record: NodeSeekNotificationRecord, tab: NodeSeekNotificationTab) -> [Int] {
        let records: [NodeSeekNotificationRecord]
        switch tab {
        case .atMe: records = atMeRecords
        case .reply: records = replyRecords
        case .message: return record.isViewed ? [] : [record.id]
        }
        let others = records.filter { $0.postID == record.postID && $0.id != record.id && !$0.isViewed }.map(\.id)
        return (record.isViewed ? [] : [record.id]) + others
    }

    /// 同一条评论可能同时产生「@我」和「回复主题」两条通知，打开其中一条即读到了这条评论，另一条一并标为已读。
    /// 另一分类可能还没加载过，有未读时现查一次列表，只匹配同一评论，同帖其他楼层保持未读。
    private func markPairedRecordsRead(for record: NodeSeekNotificationRecord, from tab: NodeSeekNotificationTab) {
        let pairedTab: NodeSeekNotificationTab
        switch tab {
        case .atMe: pairedTab = .reply
        case .reply: pairedTab = .atMe
        case .message: return
        }
        guard unreadCount.count(for: pairedTab) > 0 || hasCachedUnreadRows(tab: pairedTab) else { return }
        Task { [weak self] in
            guard let self else { return }
            let records: [NodeSeekNotificationRecord]
            do {
                records = pairedTab == .atMe ? try await client.loadAtMe() : try await client.loadReplies()
            } catch {
                AppLog.warning(.service, "[通知已读] 查询配对通知失败 tab=\(pairedTab.title), post=\(record.postID), comment=\(record.commentID): \(error.localizedDescription)")
                return
            }
            let ids = records
                .filter { $0.postID == record.postID && $0.commentID == record.commentID && !$0.isViewed }
                .map(\.id)
                .filter { confirmedReadIDs[pairedTab, default: []].contains($0) == false }
            guard !ids.isEmpty else { return }
            AppLog.info(.service, "[通知已读] 同评论配对通知 from=\(tab.title), to=\(pairedTab.title), comment=\(record.commentID), records=\(ids)")
            markRead(ids: ids, tab: pairedTab, showFailure: false)
        }
    }

    private func openMessageConversation(_ record: NodeSeekMessageConversationRecord) {
        Task { [weak self] in
            guard let self, DirectMessageRouter.activeNavigation(from: self) != nil else { return }
            guard let identity = await currentAccountStore.directMessageIdentity() else {
                showLogin()
                return
            }
            guard record.senderID == identity.userID || record.receiverID == identity.userID else { return }
            DirectMessageRouter.open(
                peerID: record.participantID(currentUserID: identity.userID),
                name: record.participantName(currentUserID: identity.userID),
                from: self,
                identity: identity,
                accountStore: currentAccountStore,
                notifications: client,
                client: directMessages
            )
        }
    }

    @objc private func peerReadSettingDidChange() {
        guard isViewLoaded else { return }
        pages[NodeSeekNotificationTab.message.rawValue].tableView.reloadData()
    }

    @objc private func messageConversationDidChange() {
        guard DirectMessageRouter.activeNavigation(from: self) != nil, isViewLoaded, view.window != nil else { return }
        loadUnreadCount()
        if selectedTab == .message { loadSelectedTab(showLoading: false) }
    }

    private func openWebURL(_ url: URL) {
        if NodeSeekSite.isNodeSeekHost(url) {
            let viewController = NodeSeekWebViewController(url: url)
            navigationController?.pushViewController(viewController, animated: true)
            return
        }
        present(SFSafariViewController(url: url), animated: true)
    }

    private func postNotificationReadStateChange() {
        NotificationCenter.default.post(name: .nodeSeekNotificationReadStateDidChange, object: nil)
    }

    private func markCurrentAccountNotificationStateStale() {
        Task { [currentAccountStore] in
            await currentAccountStore.markStale()
        }
    }
}

extension NotificationViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let tab = tab(for: tableView), showsContent(for: tab) else { return 0 }
        return recordCount(for: tab)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // 预取回调可能仍携带切换或刷新前的行号。
        guard let tab = tab(for: tableView), showsContent(for: tab),
              indexPath.section == 0, (0..<recordCount(for: tab)).contains(indexPath.row) else {
            return UITableViewCell()
        }
        switch tab {
        case .atMe:
            return mentionCell(in: tableView, at: indexPath, record: atMeRecords[indexPath.row], tab: tab)
        case .reply:
            return mentionCell(in: tableView, at: indexPath, record: replyRecords[indexPath.row], tab: tab)
        case .message:
            let record = messageRecords[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: NotificationMessageCell.reuseIdentifier,
                for: indexPath
            ) as? NotificationMessageCell ?? NotificationMessageCell()
            cell.configure(
                record: record,
                currentUserID: currentUserID,
                timeText: NodeSeekNotificationDateParser.displayText(from: record.createdAt),
                showsPeerUnread: peerReadSettings.showsPeerUnread
            )
            return cell
        }
    }

    private func mentionCell(
        in tableView: UITableView, at indexPath: IndexPath,
        record: NodeSeekNotificationRecord, tab: NodeSeekNotificationTab
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: NotificationMentionCell.reuseIdentifier,
            for: indexPath
        ) as? NotificationMentionCell ?? NotificationMentionCell()
        cell.configure(
            record: record,
            tab: tab,
            timeText: NodeSeekNotificationDateParser.displayText(from: record.createdAt),
            onProfileTapped: { [weak self] in
                guard let self, self.canInteract(with: tab) else { return }
                self.openProfile(record)
            },
            onMarkReadTapped: { [weak self] in
                guard let self, self.canInteract(with: tab) else { return }
                self.markRead(ids: [record.id], tab: tab, showFailure: true)
            }
        )
        return cell
    }
}

extension NotificationViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let tab = tab(for: tableView), canInteract(with: tab),
              indexPath.section == 0, (0..<recordCount(for: tab)).contains(indexPath.row) else { return }
        switch tab {
        case .atMe:
            openNotificationRecord(atMeRecords[indexPath.row], tab: tab)
        case .reply:
            openNotificationRecord(replyRecords[indexPath.row], tab: tab)
        case .message:
            openMessageConversation(messageRecords[indexPath.row])
        }
    }
}

/// 未登录时的通知页占位：说明 + 登录按钮。
private final class NotificationLoginPromptView: UIStackView {
    var onLogin: (() -> Void)?
    private let titleLabel = UILabel()
    let messageLabel = UILabel()
    private let loginButton = UIButton(configuration: .filled())

    init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 10
        isHidden = true
        accessibilityIdentifier = "notification-login-view"
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: "bell"))
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        iconView.tintColor = .tertiaryLabel

        titleLabel.text = AppL10n.text("登录后查看通知")
        titleLabel.textColor = ReadingColors.text

        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = AppL10n.text("登录")
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 24)
        configuration.setTitleFont(AppTypography.font(.body))
        loginButton.configuration = configuration
        loginButton.accessibilityIdentifier = "notification-login-button"
        loginButton.addTarget(self, action: #selector(loginTapped), for: .touchUpInside)

        addArrangedSubview(iconView)
        setCustomSpacing(14, after: iconView)
        addArrangedSubview(titleLabel)
        addArrangedSubview(messageLabel)
        setCustomSpacing(18, after: messageLabel)
        addArrangedSubview(loginButton)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateTextSize() {
        titleLabel.font = AppTypography.font(.headline)
        messageLabel.font = AppTypography.font(.subheadline)
        loginButton.setNeedsUpdateConfiguration()
    }

    @objc private func loginTapped() {
        onLogin?()
    }
}
