//
//  UserCollectionsViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import UIKit

@MainActor
final class UserCollectionsViewController: UIViewController {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let footerView = UserContentFooterView()
    private let errorView = UserContentErrorView(accessibilityIdentifier: "user-collections-error-view")
    private let emptyView = UserContentEmptyView(
        symbolName: "star",
        title: UserContentL10n.text("还没有收藏"),
        message: UserContentL10n.text("在帖子页点「收藏」，之后可以在这里找到。"),
        accessibilityIdentifier: "user-collections-empty-view"
    )
    private let client: NodeSeekUserContentClient
    private let collectionSubmitter: PostCollectionSubmitting
    private let currentAccountStore: CurrentAccountStore
    private var records: [UserCollectionRecord] = []
    private var displayMode: UserContentDisplayMode = .content
    private let targetUID: Int?
    private var uid: Int?
    private var nextPage = 2
    private var hasMorePages = true
    private var requestGeneration = 0
    private var isLoadingFirstPage = false
    private var isLoadingMore = false
    private let paginationButton = UIButton(type: .system)
    private let skeletonRowCount = 9
    /// 自动拉完整列表的页数上限，防止异常数据下无限请求。
    private static let maxAutoLoadPage = 100
    /// 只有自己的收藏能取消；看别人的收藏时不提供滑动操作。
    private var ownerSession: UUID?
    // 同一账号的其他收藏页也可能正在取消收藏；分页期间发生写入会改变后续页的偏移。
    private static var removalRevision: [Int: UUID] = [:]
    private static var activeRemovals: [Int: Int] = [:]
    private var snapshotLibrary: CollectionFolderLibrary?
    private var pageRevision: UUID?
    private var canRemove = false
    private var removingPostIDs: Set<Int> = []
    // 本轮刷新或分页返回的快照可能早于取消收藏成功的时间。
    private var removedSinceRefresh: Set<Int> = []
    var onSelectPost: ((PostSummary, Int, String?) -> Void)?

    // MARK: 本地分类
    private let folderStore: CollectionFolderStore
    /// 只有自己的收藏才加载分类。
    private var library: CollectionFolderLibrary?
    private var filter: CollectionFolderFilter = .all
    private var displayedRecords: [UserCollectionRecord] = []
    private let chipBar = CollectionFolderChipBar()
    private var tableTopToView: NSLayoutConstraint!
    private var tableTopToChips: NSLayoutConstraint!
    private let folderEmptyView = UserContentEmptyView(
        symbolName: "folder",
        title: "",
        message: UserContentL10n.text("在其他分类里左滑帖子，选择「移动」。"),
        accessibilityIdentifier: "collection-folder-empty-view"
    )
    /// 有分类时把站点列表拉完整，才能按分类筛选并清理网页端已取消的收藏。
    private var isLoadingAllPages = false
    private var pagingFailedSinceRefresh = false

    /// 不传 uid 时取当前账号，供侧边栏「我的」入口使用
    init(
        uid: Int? = nil,
        title: String = "收藏",
        client: NodeSeekUserContentClient? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        collectionSubmitter: PostCollectionSubmitting? = nil,
        folderStore: CollectionFolderStore? = nil
    ) {
        self.folderStore = folderStore ?? CollectionFolderStore(directory: CollectionFolderStore.defaultDirectory())
        self.targetUID = uid
        self.client = client ?? NodeSeekUserContentClient()
        self.collectionSubmitter = collectionSubmitter ?? NodeSeekPostCollectionSubmitter()
        self.currentAccountStore = currentAccountStore
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        observeTextSizeChanges()
        if #available(iOS 27.1, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                self.updateEditingChrome()
            }
        }
        loadFirstPage()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
           isViewLoaded, displayMode == .content {
            tableView.reloadData()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard let uid, canRemove, displayMode == .content else { return }
        let latest = folderStore.load(uid: uid)
        if latest != library { libraryDidChange(latest) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setCollectionEditing(false)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        view.backgroundColor = .systemGroupedBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.estimatedRowHeight = 68
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(UserCollectionCell.self, forCellReuseIdentifier: "collection")
        tableView.register(UserCollectionSkeletonCell.self, forCellReuseIdentifier: "skeleton")
        paginationButton.configuration = .plain()
        paginationButton.frame.size.height = 56
        paginationButton.addAction(UIAction { [weak self] _ in self?.loadMoreIfNeeded() }, for: .touchUpInside)
        // 行是独立卡片，不用分隔线；顶部留白让第一张卡片不贴着导航栏
        tableView.separatorStyle = .none
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 6))
        tableView.tableFooterView = footerView
        tableView.backgroundColor = .systemGroupedBackground
        refreshControl.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
        tableView.refreshControl = refreshControl
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.allowsMultipleSelectionDuringEditing = true
        chipBar.translatesAutoresizingMaskIntoConstraints = false
        chipBar.isHidden = true
        chipBar.onSelect = { [weak self] filter in self?.selectFilter(filter) }
        errorView.onRetry = { [weak self] in
            self?.loadFirstPage()
        }

        view.addSubview(tableView)
        view.addSubview(errorView)
        view.addSubview(emptyView)
        view.addSubview(folderEmptyView)
        view.addSubview(chipBar)
        // 没有分类时表格照旧从顶部铺满；有分类时接在分类栏下方
        tableTopToView = tableView.topAnchor.constraint(equalTo: view.topAnchor)
        tableTopToChips = tableView.topAnchor.constraint(equalTo: chipBar.bottomAnchor)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            tableTopToView,
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            chipBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            chipBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            chipBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),

            folderEmptyView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            folderEmptyView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -24),
            folderEmptyView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 40),
            folderEmptyView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -40),

            errorView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            errorView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),

            emptyView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -24),
            emptyView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 40),
            emptyView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -40)
        ])
    }

    private func loadFirstPage() {
        guard !isLoadingFirstPage else { return }
        removedSinceRefresh.removeAll()
        requestGeneration += 1
        let generation = requestGeneration
        isLoadingMore = false
        isLoadingFirstPage = true
        hasMorePages = true
        isLoadingAllPages = false
        pagingFailedSinceRefresh = false
        nextPage = 2
        tableView.tableFooterView = footerView
        showSkeleton()

        Task { [weak self] in
            guard let self else { return }
            do {
                let uid = try await resolveUID()
                let session = await currentAccountStore.sessionID(for: uid)
                guard generation == requestGeneration else { return }
                pageRevision = Self.removalRevision[uid]
                snapshotLibrary = session == nil ? nil : folderStore.load(uid: uid)
                let loaded = try await client.loadCollections(page: 1, uid: uid)
                let currentSession = await currentAccountStore.sessionID(for: uid)
                guard generation == requestGeneration else { return }
                if self.uid != uid { removedSinceRefresh.removeAll() }
                self.uid = uid
                ownerSession = session
                canRemove = session != nil && session == currentSession
                loadLibrary(uid: uid)
                finishFirstPage(records: loaded)
            } catch {
                guard generation == requestGeneration else { return }
                showFirstPageError(error.localizedDescription)
            }
        }
    }

    private func loadMoreIfNeeded() {
        guard let uid else { return }
        guard !records.isEmpty, hasMorePages, !isLoadingMore, !isLoadingFirstPage else { return }
        isLoadingMore = true
        tableView.tableFooterView = footerView
        footerView.startAnimating()
        let generation = requestGeneration
        let page = nextPage
        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await client.loadCollections(page: page, uid: uid)
                guard generation == requestGeneration else { return }
                finishLoadMore(records: loaded, page: page)
            } catch {
                guard generation == requestGeneration else { return }
                isLoadingMore = false
                isLoadingAllPages = false
                pagingFailedSinceRefresh = true
                footerView.stopAnimating()
                paginationButton.configuration?.title = UserContentL10n.text("重试")
                tableView.tableFooterView = paginationButton
            }
        }
    }

    private func resolveUID() async throws -> Int {
        if let targetUID { return targetUID }
        guard let snapshot = await currentAccountStore.snapshot(),
              let uid = snapshot.account.nodeSeekUID else {
            throw UserContentViewError.missingUID
        }
        return uid
    }

    private func finishFirstPage(records loaded: [UserCollectionRecord]) {
        var knownIDs = removedSinceRefresh
        records = loaded.filter { knownIDs.insert($0.postID).inserted }
        displayMode = .content
        isLoadingFirstPage = false
        isLoadingMore = false
        hasMorePages = !records.isEmpty
        errorView.isHidden = true
        refreshControl.endRefreshing()
        footerView.stopAnimating()
        reloadDisplayedRecords()
        if records.isEmpty, !loaded.isEmpty {
            loadFirstPage()
            return
        }
        if !hasMorePages { reconcileIfComplete() }
        loadAllPagesIfNeeded()
    }

    private func finishLoadMore(records loaded: [UserCollectionRecord], page: Int) {
        isLoadingMore = false
        footerView.stopAnimating()
        guard !loaded.isEmpty else {
            hasMorePages = false
            isLoadingAllPages = false
            reconcileIfComplete()
            return
        }
        nextPage = page + 1
        let oldCount = records.count
        var knownIDs = removedSinceRefresh.union(records.map(\.postID))
        records.append(contentsOf: loaded.filter { knownIDs.insert($0.postID).inserted })
        let newCount = records.count
        guard newCount > oldCount else {
            isLoadingAllPages = false
            pagingFailedSinceRefresh = true
            paginationButton.configuration?.title = UserContentL10n.text("加载更多")
            tableView.tableFooterView = paginationButton
            return
        }
        if filter == .all {
            appendDisplayedRows(from: oldCount, to: newCount)
        } else if !filter.usesLocalRecords {
            reloadDisplayedRecords()
        }
        if isLoadingAllPages {
            if page < Self.maxAutoLoadPage {
                loadMoreIfNeeded()
            } else {
                isLoadingAllPages = false
                paginationButton.configuration?.title = UserContentL10n.text("加载更多")
                tableView.tableFooterView = paginationButton
            }
        }
    }

    private func appendDisplayedRows(from oldCount: Int, to newCount: Int) {
        guard newCount > oldCount else { return }
        displayedRecords = records
        // 离屏或编辑中直接同步当前数据，避免行数与数据源不一致。
        guard tableView.window != nil, !tableView.isEditing else {
            tableView.reloadData()
            return
        }
        let indexPaths = (oldCount..<newCount).map { IndexPath(row: $0, section: 0) }
        tableView.insertRows(at: indexPaths, with: .none)
    }

    private func showSkeleton() {
        displayMode = .skeleton
        records = []
        displayedRecords = []
        folderEmptyView.isHidden = true
        errorView.isHidden = true
        emptyView.isHidden = true
        footerView.stopAnimating()
        tableView.reloadData()
    }

    private func showFirstPageError(_ message: String) {
        displayMode = .firstPageError
        records = []
        displayedRecords = []
        folderEmptyView.isHidden = true
        isLoadingFirstPage = false
        isLoadingMore = false
        refreshControl.endRefreshing()
        footerView.stopAnimating()
        errorView.messageLabel.text = message
        errorView.isHidden = false
        emptyView.isHidden = true
        tableView.reloadData()
    }

    @objc private func refreshTriggered() {
        guard !isLoadingFirstPage else { return }
        loadFirstPage()
    }

    private func observeTextSizeChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange(_:)),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
    }

    @objc private func appTextSizeDidChange(_ notification: Notification) {
        guard displayMode == .content else { return }
        tableView.reloadData()
    }

    /// 取消收藏成功后，从站点列表、本地分类和当前界面移除。
    private func applyRemoval(of postIDs: Set<Int>) {
        removedSinceRefresh.formUnion(postIDs)
        _ = updateLibrary { $0.removePosts(postIDs) }
        guard displayMode == .content else { return }
        records.removeAll { postIDs.contains($0.postID) }
        let rows = displayedRecords.indices.filter { postIDs.contains(displayedRecords[$0].postID) }
        displayedRecords.removeAll { postIDs.contains($0.postID) }
        if tableView.window == nil || rows.isEmpty {
            tableView.reloadData()
        } else {
            tableView.deleteRows(at: rows.map { IndexPath(row: $0, section: 0) }, with: .automatic)
        }
        updateChipBar()
        updateEmptyState()
        updateEditingChrome()
        if records.isEmpty, hasMorePages { loadFirstPage() }
    }

    private func openRecord(_ record: UserCollectionRecord) {
        let post = UserContentPostSummaryFactory.postSummary(id: record.postID, title: record.title)
        onSelectPost?(post, 1, nil)
    }
}

extension UserCollectionsViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch displayMode {
        case .content:
            return displayedRecords.count
        case .skeleton:
            return skeletonRowCount
        case .firstPageError:
            return 0
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard displayMode == .content else {
            return tableView.dequeueReusableCell(withIdentifier: "skeleton", for: indexPath)
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "collection", for: indexPath) as! UserCollectionCell
        let record = displayedRecords[indexPath.row]
        cell.configure(record, folderName: CollectionFolderPresentation.folderName(for: record.postID, filter: filter, library: library))
        return cell
    }
}

extension UserCollectionsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard displayMode == .content, displayedRecords.indices.contains(indexPath.row) else { return }
        if tableView.isEditing {
            updateEditingChrome()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        openRecord(displayedRecords[indexPath.row])
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if tableView.isEditing { updateEditingChrome() }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard displayMode == .content, !filter.usesLocalRecords, indexPath.row >= displayedRecords.count - 4,
              tableView.tableFooterView !== paginationButton else { return }
        loadMoreIfNeeded()
    }

    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        filter.allowsReorder && displayMode == .content
    }

    func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        guard case .folder(let id) = filter else { return }
        let moving = displayedRecords[source.row].postID
        let target = displayedRecords[destination.row].postID
        _ = updateLibrary { latest in
            let order = latest.entries(in: id).map(\.postID)
            guard let from = order.firstIndex(of: moving), let to = order.firstIndex(of: target) else { return }
            latest.moveEntry(in: id, from: from, to: to)
        }
        reloadDisplayedRecords()
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard canRemove, library?.hasFolders == true, !tableView.isEditing,
              displayMode == .content, displayedRecords.indices.contains(indexPath.row) else { return nil }
        let record = displayedRecords[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: UserContentL10n.text("移至分类"), image: UIImage(systemName: "folder")) { _ in
                    self?.presentFolderPicker(for: [record])
                }
            ])
        }
    }

    /// 左滑取消收藏，接口确认后再移除这一行。
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let uid, canRemove, displayMode == .content, !tableView.isEditing,
              displayedRecords.indices.contains(indexPath.row) else { return nil }
        let record = displayedRecords[indexPath.row]
        let action = UIContextualAction(style: .destructive, title: UserContentL10n.text("取消收藏")) { [weak self] _, _, done in
            // 先收起滑动按钮，结果由加载提示反馈，不让按钮停在原处等接口
            done(false)
            guard self?.uid == uid else { return }
            self?.removeRecords([record])
        }
        action.image = UIImage(systemName: "star.slash")
        var actions = [action]
        if library?.hasFolders == true {
            let move = UIContextualAction(style: .normal, title: UserContentL10n.text("移动")) { [weak self] _, _, done in
                done(true)
                self?.presentFolderPicker(for: [record])
            }
            move.image = UIImage(systemName: "folder")
            move.backgroundColor = .systemGray
            actions.append(move)
        }
        // 从右往左依次是取消收藏、移动
        let configuration = UISwipeActionsConfiguration(actions: actions)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

// MARK: - 本地分类

extension UserCollectionsViewController {
    private func loadLibrary(uid: Int) {
        guard canRemove else {
            library = nil
            filter = .all
            updateNavigationItems()
            return
        }
        if library?.uid != uid { filter = .all }
        library = folderStore.load(uid: uid)
        updateNavigationItems()
    }

    @discardableResult
    private func updateLibrary(_ change: (inout CollectionFolderLibrary) throws -> Void) -> CollectionFolderLibrary? {
        guard let uid, canRemove else { return nil }
        do {
            let updated = try folderStore.update(uid: uid, change)
            library = updated
            return updated
        } catch {
            BottomToast.show(UserContentL10n.text("分类保存失败，请稍后再试。"), style: .failure, in: view, duration: 3)
            return nil
        }
    }

    /// 分类数据变化后统一刷新：分类栏、当前筛选、导航按钮和空态。
    private func libraryDidChange(_ updated: CollectionFolderLibrary) {
        library = updated
        filter = CollectionFolderPresentation.validated(filter, library: library)
        updateNavigationItems()
        reloadDisplayedRecords()
        loadAllPagesIfNeeded()
    }

    private func reloadDisplayedRecords() {
        filter = CollectionFolderPresentation.validated(filter, library: library)
        displayedRecords = displayMode == .content
            ? CollectionFolderPresentation.records(for: filter, siteRecords: records, library: library)
            : []
        updateChipBar()
        tableView.reloadData()
        updateEmptyState()
        updateEditingChrome()
    }

    private func updateChipBar() {
        let showsChips = library?.hasFolders == true && displayMode != .firstPageError
        if chipBar.isHidden == showsChips {
            chipBar.isHidden = !showsChips
            tableTopToView.isActive = !showsChips
            tableTopToChips.isActive = showsChips
        }
        guard showsChips, let library else { return }
        let uncategorized = records.reduce(0) { $0 + (library.folderID(for: $1.postID) == nil ? 1 : 0) }
        var items = [
            CollectionFolderChipBar.Item(filter: .all, title: UserContentL10n.text("全部"), count: nil),
            // 站点列表还没拉完整时不显示未分类数量，避免数字跳动
            CollectionFolderChipBar.Item(filter: .uncategorized, title: UserContentL10n.text("未分类"), count: hasMorePages ? nil : uncategorized)
        ]
        items += library.activeFolders.map {
            CollectionFolderChipBar.Item(filter: .folder($0.id), title: $0.name, count: library.count(in: $0.id))
        }
        chipBar.update(items: items, selected: filter)
    }

    private func updateEmptyState() {
        guard displayMode == .content else {
            emptyView.isHidden = true
            folderEmptyView.isHidden = true
            return
        }
        let isEmpty = displayedRecords.isEmpty
        switch filter {
        case .all:
            emptyView.isHidden = !isEmpty || hasMorePages
            folderEmptyView.isHidden = true
        case .uncategorized:
            emptyView.isHidden = true
            folderEmptyView.update(title: UserContentL10n.text("没有未分类的帖子"), message: "")
            folderEmptyView.isHidden = !isEmpty || hasMorePages
        case .folder(let id):
            emptyView.isHidden = true
            let name = library?.folder(id: id)?.name ?? ""
            folderEmptyView.update(
                title: String(format: UserContentL10n.text("「%@」还没有帖子"), name),
                message: UserContentL10n.text("在其他分类里左滑帖子，选择「移动」。")
            )
            folderEmptyView.isHidden = !isEmpty
        }
    }

    func selectFilter(_ newFilter: CollectionFolderFilter) {
        guard !tableView.isEditing else { return }
        filter = newFilter
        reloadDisplayedRecords()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        if !newFilter.usesLocalRecords { loadAllPagesIfNeeded() }
    }

    private func loadAllPagesIfNeeded() {
        guard canRemove, library?.hasFolders == true, displayMode == .content,
              hasMorePages, nextPage <= Self.maxAutoLoadPage, !isLoadingFirstPage, !isLoadingMore, !pagingFailedSinceRefresh else { return }
        isLoadingAllPages = true
        loadMoreIfNeeded()
    }

    /// 站点列表完整拉完且中途没有失败时，才清理网页端已取消收藏的帖子。
    private func reconcileIfComplete() {
        guard canRemove, let uid, let library, library.hasFolders, !hasMorePages, !pagingFailedSinceRefresh,
              Self.activeRemovals[uid] == nil, pageRevision == Self.removalRevision[uid] else {
            updateChipBar()
            updateEmptyState()
            return
        }
        let posts = records.map { CollectionFolderPost(postID: $0.postID, title: $0.title) }
        if let updated = updateLibrary({ latest in
            if latest == snapshotLibrary { latest.reconcile(withCompleteList: posts) }
        }), updated != library {
            reloadDisplayedRecords()
        } else {
            updateChipBar()
            updateEmptyState()
        }
    }

    // MARK: 导航按钮

    private func syncTabControls() {
        if let tabs = parent as? MainTabBarController, tabs.selectedViewController === self {
            tabs.syncNavigationItemWithSelectedTab()
        }
    }

    private func updateNavigationItems() {
        defer { syncTabControls() }
        guard !tableView.isEditing else { return }
        guard canRemove, let library else {
            navigationItem.rightBarButtonItem = nil
            return
        }
        if library.hasFolders {
            let menu = UIMenu(children: [
                UIAction(title: UserContentL10n.text("编辑"), image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                    self?.setCollectionEditing(true)
                },
                UIAction(title: UserContentL10n.text("管理分类"), image: UIImage(systemName: "folder")) { [weak self] _ in
                    self?.presentFolderManager()
                }
            ])
            let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
            item.accessibilityLabel = UserContentL10n.text("更多")
            item.accessibilityIdentifier = "collection-folder-more"
            navigationItem.rightBarButtonItem = item
        } else {
            let item = UIBarButtonItem(image: UIImage(systemName: "folder.badge.plus"), primaryAction: UIAction { [weak self] _ in
                self?.presentFolderManager()
            })
            item.accessibilityLabel = UserContentL10n.text("管理分类")
            item.accessibilityIdentifier = "collection-folder-manage"
            navigationItem.rightBarButtonItem = item
        }
    }

    // MARK: 管理与移动

    private func presentFolderManager() {
        guard let library else { return }
        let manager = CollectionFolderManagerViewController(library: library) { [weak self] change in
            guard let self, uid == library.uid, let updated = updateLibrary(change) else { return nil }
            libraryDidChange(updated)
            return updated
        }
        presentSheet(manager)
    }

    private func presentFolderPicker(for selected: [UserCollectionRecord]) {
        guard let library, !selected.isEmpty else { return }
        let current = Set(selected.map { library.folderID(for: $0.postID) })
        let currentFolderID: String?? = current.count == 1 ? current.first : nil
        let picker = CollectionFolderPickerViewController(
            library: library,
            postCount: selected.count,
            currentFolderID: currentFolderID
        ) { [weak self] change in
            guard let self, uid == library.uid else { return nil }
            return updateLibrary(change)
        }
        picker.onPick = { [weak self] folderID in
            guard self?.uid == library.uid else { return }
            self?.move(selected, to: folderID)
        }
        presentSheet(picker)
    }

    func move(_ selected: [UserCollectionRecord], to folderID: String?) {
        let posts = selected.map { CollectionFolderPost(postID: $0.postID, title: $0.title) }
        guard let library = updateLibrary({ try $0.move(posts, to: folderID) }) else { return }
        setCollectionEditing(false)
        libraryDidChange(library)
        let name = folderID.flatMap { library.folder(id: $0)?.name } ?? UserContentL10n.text("未分类")
        BottomToast.show(String(format: UserContentL10n.text("已移至「%@」"), name), in: view)
    }

    private func presentSheet(_ root: UIViewController) {
        let navigation = UINavigationController(rootViewController: root)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(navigation, animated: true)
    }

    // MARK: 编辑模式

    private var selectedRecords: [UserCollectionRecord] {
        (tableView.indexPathsForSelectedRows ?? [])
            .map(\.row)
            .sorted()
            .compactMap { displayedRecords.indices.contains($0) ? displayedRecords[$0] : nil }
    }

    func setCollectionEditing(_ editing: Bool) {
        guard tableView.isEditing != editing else { return }
        tableView.setEditing(editing, animated: true)
        chipBar.isSelectionEnabled = !editing
        tableView.refreshControl = editing ? nil : refreshControl
        navigationItem.hidesBackButton = editing
        if editing {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.setCollectionEditing(false)
            })
            navigationItem.rightBarButtonItem?.accessibilityIdentifier = "collection-edit-done"
            updateEditingChrome()
        } else {
            navigationController?.setToolbarHidden(true, animated: false)
            navigationItem.rightBarButtonItems = nil
            navigationItem.leftBarButtonItem = nil
            navigationItem.title = title
            toolbarItems = nil
            updateNavigationItems()
        }
    }

    private func updateEditingChrome() {
        guard tableView.isEditing else { return }
        let count = tableView.indexPathsForSelectedRows?.count ?? 0
        let allSelected = count > 0 && count == displayedRecords.count
        navigationItem.title = count == 0
            ? UserContentL10n.text("选择帖子")
            : String(format: UserContentL10n.text("已选择 %ld 项"), count)
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: allSelected ? UserContentL10n.text("取消全选") : UserContentL10n.text("全选"),
            primaryAction: UIAction { [weak self] _ in self?.toggleSelectAll() }
        )
        let move = UIAction(title: UserContentL10n.text("移至分类")) { [weak self] _ in
            guard let self else { return }
            presentFolderPicker(for: selectedRecords)
        }
        let remove = UIAction(title: UserContentL10n.text("取消收藏"), attributes: .destructive) { [weak self] _ in
            self?.confirmBatchRemoval()
        }
        if count == 0 {
            move.attributes.insert(.disabled)
            remove.attributes.insert(.disabled)
        }
        let done = navigationItem.rightBarButtonItems?.first
        if #available(iOS 27.1, *), traitCollection.verticalBarEdge != .unspecified {
            let menu = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [move, remove]))
            menu.accessibilityLabel = UserContentL10n.text("更多")
            menu.accessibilityIdentifier = "collection-edit-actions"
            navigationItem.rightBarButtonItems = [done, menu].compactMap { $0 }
            toolbarItems = nil
        } else {
            navigationItem.rightBarButtonItems = done.map { [$0] }
            let moveItem = UIBarButtonItem(primaryAction: move)
            moveItem.isEnabled = count > 0
            moveItem.accessibilityIdentifier = "collection-edit-move"
            let removeItem = UIBarButtonItem(primaryAction: remove)
            removeItem.isEnabled = count > 0
            removeItem.tintColor = .systemRed
            toolbarItems = [moveItem, .flexibleSpace(), removeItem]
        }
        navigationController?.setToolbarHidden(toolbarItems == nil, animated: false)
        syncTabControls()
    }

    private func toggleSelectAll() {
        let count = tableView.indexPathsForSelectedRows?.count ?? 0
        let selectAll = count < displayedRecords.count
        for row in displayedRecords.indices {
            let indexPath = IndexPath(row: row, section: 0)
            if selectAll {
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
            } else {
                tableView.deselectRow(at: indexPath, animated: false)
            }
        }
        updateEditingChrome()
    }

    private func confirmBatchRemoval() {
        let selected = selectedRecords
        guard !selected.isEmpty else { return }
        let alert = UIAlertController(
            title: String(format: UserContentL10n.text("取消收藏 %ld 篇帖子？"), selected.count),
            message: nil,
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消收藏"), style: .destructive) { [weak self] _ in
            self?.removeRecords(selected)
        })
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel))
        alert.popoverPresentationController?.barButtonItem = toolbarItems?.last ?? navigationItem.rightBarButtonItems?.last
        present(alert, animated: true)
    }

    /// 逐篇调用接口，避免并发请求触发站点限制；成功的先移除，失败的留在原处。
    func removeRecords(_ selected: [UserCollectionRecord]) {
        guard let ownerUID = uid, canRemove, let ownerSession else { return }
        setCollectionEditing(false)
        let progressToast = BottomToast.show(UserContentL10n.text("正在取消收藏…"), style: .progress, in: view, duration: 120)
        Task { [weak self] in
            guard let self else { return }
            Self.activeRemovals[ownerUID, default: 0] += 1
            Self.removalRevision[ownerUID] = UUID()
            var removed: Set<Int> = []
            var failure: Error?
            for record in selected where !removingPostIDs.contains(record.postID) {
                removingPostIDs.insert(record.postID)
                defer { removingPostIDs.remove(record.postID) }
                do {
                    guard await currentAccountStore.sessionID(for: ownerUID) == ownerSession else {
                        throw CancellationError()
                    }
                    _ = try await collectionSubmitter.removeFavorite(
                        postID: "\(record.postID)",
                        referer: NodeSeekSite.postURL(id: "\(record.postID)", page: 1),
                        expectedSession: ownerSession
                    )
                    removed.insert(record.postID)
                } catch {
                    failure = error
                    break
                }
            }
            BottomToast.dismiss(progressToast)
            Self.activeRemovals[ownerUID, default: 1] -= 1
            if Self.activeRemovals[ownerUID] == 0 { Self.activeRemovals[ownerUID] = nil }
            Self.removalRevision[ownerUID] = UUID()
            guard await currentAccountStore.sessionID(for: ownerUID) == ownerSession, uid == ownerUID else {
                if !removed.isEmpty { _ = try? folderStore.update(uid: ownerUID) { $0.removePosts(removed) } }
                return
            }
            if !removed.isEmpty {
                applyRemoval(of: removed)
                if library?.hasFolders == true && pageRevision != Self.removalRevision[ownerUID] {
                    loadFirstPage()
                }
            }
            if let failure, !UserFacingError.isCancellation(failure) {
                let message = UserFacingError.message(for: failure, fallback: UserContentL10n.text("操作未完成，请刷新后再试。"))
                BottomToast.show(message, style: .failure, in: view, duration: 3)
            } else if failure == nil {
                BottomToast.show(UserContentL10n.text("已取消收藏"), in: view)
            }
        }
    }
}
