//
//  NotificationViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import SafariServices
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
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let segmentedControl = UISegmentedControl()
    private let errorView = UserContentErrorView(accessibilityIdentifier: "notification-error-view")
    private let loginPromptView = NotificationLoginPromptView()
    /// 加载失败时判断是否因为未登录；可注入，测试里不走网络
    private let isLoggedIn: @MainActor () async -> Bool
    private let loadingView = NotificationLoadingView()
    private let emptyLabel = UILabel()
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

    init(
        initialTab: NodeSeekNotificationTab = .atMe,
        client: NodeSeekNotificationClientProtocol? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        isLoggedIn: (@MainActor () async -> Bool)? = nil,
        directMessages: DirectMessageLoading? = nil
    ) {
        self.isLoggedIn = isLoggedIn ?? { await TabLayoutAccountGate.isLoggedIn() }
        self.selectedTab = initialTab
        self.client = client ?? NodeSeekNotificationClient()
        self.currentAccountStore = currentAccountStore
        self.directMessages = directMessages
        super.init(nibName: nil, bundle: nil)
        title = "通知"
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
        setupUI()
        updateStateTextSize()
        loadCurrentUserID()
        loadUnreadCount()
        loadSelectedTab(showLoading: true)
    }

    @objc private func appTextSizeDidChange() {
        updateStateTextSize()
        tableView.reloadData()
    }

    private func updateStateTextSize() {
        emptyLabel.font = AppTypography.font(.subheadline)
        loadingView.updateTextSize()
        loginPromptView.updateTextSize()
        errorView.updateTextSize()
    }

    /// 前台收到推送：正在显示时静默刷新计数和当前列表。其他分类的缓存作废，切过去时重新加载。
    /// 不在屏幕上时回到本页会经 viewWillAppear 刷新。
    @objc private func remoteNotificationDidArrive() {
        loadedTabs = loadedTabs.intersection([selectedTab])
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

    private func setupUI() {
        view.backgroundColor = UIColor.systemBackground
        configureNavigationItems()
        configureSegmentedControl()
        configureTableView()
        configureEmptyLabel()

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
        view.addSubview(tableView)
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

            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: segmentedContainer.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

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
        browserButton.accessibilityLabel = "在浏览器打开"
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

    private func configureTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = UIColor.systemBackground
        tableView.separatorColor = .separator
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 82
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(NotificationMentionCell.self, forCellReuseIdentifier: NotificationMentionCell.reuseIdentifier)
        tableView.register(NotificationMessageCell.self, forCellReuseIdentifier: NotificationMessageCell.reuseIdentifier)
        refreshControl.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
        tableView.refreshControl = refreshControl
    }

    private func configureEmptyLabel() {
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
    }

    private func loadCurrentUserID() {
        Task { [weak self] in
            guard let self else { return }
            currentUserID = await currentAccountStore.snapshot()?.account.nodeSeekUID
            if selectedTab == .message {
                tableView.reloadData()
            }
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
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                showError(UserFacingError.message(for: error, fallback: "通知加载失败，请稍后刷新。"), tab: tab, token: token)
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
        refreshControl.endRefreshing()
        displayMode = .content
        errorView.isHidden = true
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
            refreshControl.endRefreshing()
            if loggedIn {
                displayMode = .error
                errorView.messageLabel.text = message
            } else {
                displayMode = .loginRequired
            }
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
        switch displayMode {
        case .content:
            errorView.isHidden = true
            loginPromptView.isHidden = true
            loadingView.stopAnimating()
            tableView.backgroundView = currentRecordCount == 0 ? emptyBackgroundView() : nil
        case .loading:
            errorView.isHidden = true
            loginPromptView.isHidden = true
            loadingView.startAnimating()
            tableView.backgroundView = loadingView
        case .error:
            loadingView.stopAnimating()
            errorView.isHidden = false
            loginPromptView.isHidden = true
            tableView.backgroundView = nil
        case .loginRequired:
            loadingView.stopAnimating()
            errorView.isHidden = true
            loginPromptView.isHidden = false
            tableView.backgroundView = nil
        }
        // 标签和显示状态变化时，同步清除表格缓存的旧行数与预取状态。
        tableView.reloadData()
    }

    private func emptyBackgroundView() -> UIView {
        emptyLabel.text = emptyText(for: selectedTab)
        return emptyLabel
    }

    private func emptyText(for tab: NodeSeekNotificationTab) -> String {
        switch tab {
        case .atMe:
            return "没有@消息"
        case .reply:
            return "没有新的评论"
        case .message:
            return "没有私信"
        }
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

    private var currentRecordCount: Int {
        switch selectedTab {
        case .atMe:
            return atMeRecords.count
        case .reply:
            return replyRecords.count
        case .message:
            return messageRecords.count
        }
    }

    @objc private func tabChanged() {
        guard let tab = NodeSeekNotificationTab(rawValue: segmentedControl.selectedSegmentIndex),
              tab != selectedTab else {
            return
        }
        selectedTab = tab
        refreshControl.endRefreshing()
        updateMarkAllButton()
        if loadedTabs.contains(tab) {
            loadToken += 1
            displayMode = .content
            applyDisplayState()
        } else {
            loadSelectedTab(showLoading: true)
        }
    }

    @objc private func refreshTriggered() {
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
        BottomToast.show(NSLocalizedString("正在标记已读…", comment: ""), style: .progress, in: view)
        isMarkingAllRead = true
        updateMarkAllButton()
        Task { [weak self] in
            guard let self else { return }
            defer {
                isMarkingAllRead = false
                updateMarkAllButton()
            }
            let tabs = await tabsToMarkAllRead()
            var failedTabs: [(tab: NodeSeekNotificationTab, error: Error)] = []
            // 官网按分类提交；即使一类失败，仍继续处理剩余分类。
            for tab in tabs {
                do {
                    try await client.markAllViewed(tab: tab)
                    markAllLocally(tab: tab)
                } catch {
                    // 单个请求被取消只算这一类失败，其余分类照常提交，最后仍刷新计数。
                    failedTabs.append((tab, error))
                    AppLog.warning(.service, "\(NotificationReadTrace.label) 分类已读失败 tab=\(tab.title)")
                }
            }
            let cleared = await tabsClearedOnServer(after: failedTabs.map(\.tab)).cleared
            cleared.forEach { markAllLocally(tab: $0) }
            let failures = failedTabs.filter { !cleared.contains($0.tab) }.map { failure in
                String.localizedStringWithFormat(
                    NSLocalizedString("notification.markAll.failure", comment: ""),
                    NSLocalizedString(failure.tab.title, comment: "通知分类"),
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
    /// 查询失败或各分类都为 0 时提交全部分类，兜底服务端计数与列表不一致的情况。
    private func tabsToMarkAllRead() async -> [NodeSeekNotificationTab] {
        let allTabs = NodeSeekNotificationTab.allCases
        // 让点击前发出的未读数请求失效，避免旧结果晚到后覆盖已读结果。
        unreadCountToken += 1
        do {
            let serverCount = try await client.loadUnreadCount()
            let unreadTabs = allTabs.filter { serverCount.count(for: $0) > 0 || hasCachedUnreadRows(tab: $0) }
            let tabs = unreadTabs.isEmpty ? Array(allTabs) : unreadTabs
            AppLog.info(.service, "\(NotificationReadTrace.label) 全部已读分类 server={\(serverCount.debugSummary)}, tabs=\(tabs.map(\.title))")
            return tabs
        } catch {
            AppLog.warning(.service, "\(NotificationReadTrace.label) 未读数查询失败，提交全部分类: \(error.localizedDescription)")
            return Array(allTabs)
        }
    }

    private func hasCachedUnreadRows(tab: NodeSeekNotificationTab) -> Bool {
        guard loadedTabs.contains(tab) else { return false }
        switch tab {
        case .atMe: return atMeRecords.contains { !$0.isViewed }
        case .reply: return replyRecords.contains { !$0.isViewed }
        case .message: return messageRecords.contains { !$0.isViewed }
        }
    }

    private func markAllLocally(tab: NodeSeekNotificationTab) {
        switch tab {
        case .atMe: confirmedReadIDs[tab, default: []].formUnion(atMeRecords.map(\.id))
        case .reply: confirmedReadIDs[tab, default: []].formUnion(replyRecords.map(\.id))
        case .message: confirmedReadIDs[tab, default: []].formUnion(messageRecords.map(\.maxID))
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
            messageRecords = messageRecords.map { record in
                var updated = record
                updated.markViewed()
                return updated
            }
        }
        unreadCount.setCount(0, for: tab)
        updateSegmentTitles()
        updateMarkAllButton()
        if selectedTab == tab {
            tableView.reloadData()
        }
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
        if showFailure { BottomToast.show(NSLocalizedString("正在标记已读…", comment: ""), style: .progress, in: view) }
        NotificationReadTrace.$id.withValue(traceID) {
            Task { [weak self] in
                guard let self else { return }
                defer { submitIDs.forEach { self.pendingReadIDs[tab]?.remove($0) } }
                do {
                    try await client.markViewed(ids: submitIDs, tab: tab)
                    confirmedReadIDs[tab, default: []].formUnion(submitIDs)
                    submitIDs.forEach { markRecordLocally(id: $0, tab: tab) }
                    AppLog.info(.service, "\(NotificationReadTrace.label) 本地已读 records=\(submitIDs), after={\(unreadCount.debugSummary)}")
                    if showFailure { BottomToast.show("已标为已读", in: view) }
                    refreshUnreadCountAfterReadStateChange()
                } catch {
                    AppLog.warning(.service, "\(NotificationReadTrace.label) 单条已读失败，核对未读数")
                    let check = await tabsClearedOnServer(after: [tab])
                    if let serverCount = check.count { applyServerUnreadCount(serverCount) }
                    if check.cleared.contains(tab) {
                        // 整个分类已无未读，这几条必然已读，按成功处理。
                        confirmedReadIDs[tab, default: []].formUnion(submitIDs)
                        submitIDs.forEach { markRecordLocally(id: $0, tab: tab) }
                        if showFailure { BottomToast.show("已标为已读", in: view) }
                        markCurrentAccountNotificationStateStale()
                        return
                    }
                    if showFailure, !Task.isCancelled, !UserFacingError.isCancellation(error) {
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
        if selectedTab == tab {
            tableView.reloadData()
        }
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

    private func showErrorMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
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
        guard displayMode == .content else { return 0 }
        return currentRecordCount
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // 预取回调可能仍携带切换前的行号，不能直接访问当前标签的数组。
        guard displayMode == .content,
              indexPath.section == 0,
              indexPath.row >= 0,
              indexPath.row < currentRecordCount else {
            return UITableViewCell()
        }
        switch selectedTab {
        case .atMe:
            let record = atMeRecords[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: NotificationMentionCell.reuseIdentifier,
                for: indexPath
            ) as? NotificationMentionCell ?? NotificationMentionCell()
            cell.configure(
                record: record,
                tab: .atMe,
                timeText: NodeSeekNotificationDateParser.displayText(from: record.createdAt),
                onProfileTapped: { [weak self] in self?.openProfile(record) },
                onMarkReadTapped: { [weak self] in
                    self?.markRead(ids: [record.id], tab: .atMe, showFailure: true)
                }
            )
            return cell
        case .reply:
            let record = replyRecords[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: NotificationMentionCell.reuseIdentifier,
                for: indexPath
            ) as? NotificationMentionCell ?? NotificationMentionCell()
            cell.configure(
                record: record,
                tab: .reply,
                timeText: NodeSeekNotificationDateParser.displayText(from: record.createdAt),
                onProfileTapped: { [weak self] in self?.openProfile(record) },
                onMarkReadTapped: { [weak self] in
                    self?.markRead(ids: [record.id], tab: .reply, showFailure: true)
                }
            )
            return cell
        case .message:
            let record = messageRecords[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: NotificationMessageCell.reuseIdentifier,
                for: indexPath
            ) as? NotificationMessageCell ?? NotificationMessageCell()
            cell.configure(
                record: record,
                currentUserID: currentUserID,
                timeText: NodeSeekNotificationDateParser.displayText(from: record.createdAt)
            )
            return cell
        }
    }
}

extension NotificationViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard displayMode == .content else { return }
        switch selectedTab {
        case .atMe:
            guard atMeRecords.indices.contains(indexPath.row) else { return }
            openNotificationRecord(atMeRecords[indexPath.row], tab: .atMe)
        case .reply:
            guard replyRecords.indices.contains(indexPath.row) else { return }
            openNotificationRecord(replyRecords[indexPath.row], tab: .reply)
        case .message:
            guard messageRecords.indices.contains(indexPath.row) else { return }
            openMessageConversation(messageRecords[indexPath.row])
        }
    }
}

private final class NotificationLoadingView: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.systemBackground

        label.text = "加载中"
        label.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [indicator, label])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateTextSize() {
        label.font = AppTypography.font(.subheadline)
    }

    func startAnimating() {
        indicator.startAnimating()
    }

    func stopAnimating() {
        indicator.stopAnimating()
    }
}

/// 未登录时的通知页占位：说明 + 登录按钮。
private final class NotificationLoginPromptView: UIStackView {
    var onLogin: (() -> Void)?
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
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

        titleLabel.text = "登录后查看通知"
        titleLabel.textColor = ReadingColors.text

        messageLabel.text = "@我、回复和私信都需要登录"
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = "登录"
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 24)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = AppTypography.font(.body)
            return outgoing
        }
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
