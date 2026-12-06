//
//  UserCollectionsViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import UIKit

@MainActor
final class UserCollectionsViewController: UIViewController, TabReselectHandling {
    private let pager = UIPageViewController(
        transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 0]
    )
    private var currentPage = CollectionFolderPage(filter: .all)
    var tableView: UITableView { currentPage.table }
    private var contextBar: CollectionFolderContextBar { currentPage.contextBar }
    private var emptyView: UserContentEmptyView { currentPage.emptyView }
    private var folderEmptyView: UserContentEmptyView { currentPage.folderEmptyView }

    private let topChromeStack = UIStackView()
    private let tabStrip = CollectionFolderTabStrip()
    private let refreshControl = UIRefreshControl()
    private let footerView = UserContentFooterView()
    private let errorView = UserContentErrorView(accessibilityIdentifier: "user-collections-error-view")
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
    /// 普通进页顺带校对小收藏列表。大列表随浏览加载，主动刷新才扩大后台请求范围。
    private static let previewPageLimit = 4
    private static let refreshPageLimit = 100
    private var autoLoadPageLimit = 1
    /// 取消收藏后需要重取的旧页，取到这里之前没有新帖子也继续往后翻。
    private var overlapUntilPage = 0
    /// 首页刷新失败后，下次加载要先重建首页快照。
    private var restartsFromFirstPage = false
    /// 只有自己的收藏能取消；看别人的收藏时不提供长按管理操作。
    private var ownerSession: UUID?
    // 同一账号的其他收藏页也可能正在取消收藏；分页期间发生写入会改变后续页的偏移。
    private static var removalRevision: [Int: UUID] = [:]
    private static var activeRemovals: [Int: Int] = [:]
    private var snapshotLibrary: CollectionFolderLibrary?
    private var pageRevision: UUID?
    private var canRemove = false
    private var isRemovingRecord = false
    private var needsNextPageAfterRemoval = false
    // 本轮刷新或分页返回的快照可能早于取消收藏成功的时间。
    private var removedSinceRefresh: Set<Int> = []
    var onSelectPost: ((PostSummary, Int, String?) -> Void)?

    // MARK: 本地分类
    private let folderStore: CollectionFolderStore
    /// 只有自己的收藏才加载分类。
    private var library: CollectionFolderLibrary?
    private var filter: CollectionFolderFilter = .all
    private var displayedRecords: [UserCollectionRecord] {
        get { currentPage.rows }
        set {
            let availabilityChanged = currentPage.rows.isEmpty != newValue.isEmpty
            currentPage.rows = newValue
            if availabilityChanged { updateNavigationItems() }
            batchEditor?.update(records: newValue, scopeTitle: batchScopeTitle)
            updateImportPicker()
        }
    }
    private weak var importPicker: CollectionBatchEditViewController?
    private weak var batchEditor: CollectionBatchEditViewController?
    private let introDefaults: UserDefaults
    /// 有分类时把站点列表拉完整，才能按分类筛选并清理网页端已取消的收藏。
    private var isLoadingAllPages = false
    private var pagingFailedSinceRefresh = false

    // MARK: 左右滑动切换分类
    private var pagingFilters: [CollectionFolderFilter] = []
    private var isTurningPage = false
    private var hasLinkedPopGesture = false
    private var savedScrollOffsets: [CollectionFolderFilter: CGPoint] = [:]

    /// 不传 uid 时取当前账号，供侧边栏「我的」入口使用
    init(
        uid: Int? = nil,
        title: String = "收藏",
        client: NodeSeekUserContentClient? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        collectionSubmitter: PostCollectionSubmitting? = nil,
        folderStore: CollectionFolderStore? = nil,
        introDefaults: UserDefaults = .standard
    ) {
        self.introDefaults = introDefaults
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
        NotificationCenter.default.addObserver(self, selector: #selector(refreshCloudLibrary),
                                               name: CollectionFolderCloudSync.recordsChanged, object: nil)
        loadFirstPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        linkPopGestureIfNeeded()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
           isViewLoaded, displayMode == .content {
            tableView.reloadData()
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateTableHeader()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        currentPage.sizeHeaderToFit()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshCloudLibrary()
    }

    @objc private func refreshCloudLibrary() {
        guard let uid, canRemove, displayMode == .content, !tableView.isEditing,
              navigationController?.topViewController == self || navigationController == nil else { return }
        let latest = folderStore.load(uid: uid)
        guard latest != library else { return }
        library = latest
        cacheTitles(records)
        if let library { libraryDidChange(library) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setReordering(false)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func handleTabReselect() {
        guard isViewLoaded, !displayedRecords.isEmpty else { return }
        tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        tabStrip.isHidden = true
        tabStrip.onSelect = { [weak self] target in
            self?.selectFilter(target)
        }
        tabStrip.onRenameFolder = { [weak self] folderID in
            self?.presentRenameSheet(folderID: folderID)
        }
        tabStrip.onManageFolders = { [weak self] in
            self?.presentFolderManager()
        }
        tabStrip.onDeleteFolder = { [weak self] folderID in
            self?.confirmDeleteFolder(folderID: folderID)
        }

        addChild(pager)
        pager.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.delegate = self
        if let scroll = pager.view.subviews.compactMap({ $0 as? UIScrollView }).first {
            scroll.isDirectionalLockEnabled = true
            scroll.showsHorizontalScrollIndicator = false
        }
        activate(currentPage)
        pager.setViewControllers([currentPage], direction: .forward, animated: false)
        tableView.tableFooterView = footerView

        paginationButton.configuration = .plain()
        paginationButton.frame.size.height = 56
        paginationButton.addAction(UIAction { [weak self] _ in self?.loadMoreIfNeeded() }, for: .touchUpInside)

        refreshControl.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)

        errorView.onRetry = { [weak self] in
            self?.loadFirstPage()
        }

        topChromeStack.axis = .vertical
        topChromeStack.spacing = 0
        topChromeStack.addArrangedSubview(tabStrip)
        topChromeStack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topChromeStack)
        view.addSubview(errorView)

        NSLayoutConstraint.activate([
            topChromeStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            topChromeStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            topChromeStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),

            pager.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            pager.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            pager.view.topAnchor.constraint(equalTo: topChromeStack.bottomAnchor),
            pager.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            errorView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            errorView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32)
        ])
    }

    /// 推入导航栈时，屏幕左边缘优先交给系统侧滑返回，不和分类横滑抢手势。
    private func linkPopGestureIfNeeded() {
        guard !hasLinkedPopGesture,
              let popGesture = navigationController?.interactivePopGestureRecognizer else { return }
        guard let scroll = pager.view.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
        scroll.panGestureRecognizer.require(toFail: popGesture)
        hasLinkedPopGesture = true
    }

    private func loadFirstPage(preservesContent: Bool = false, fullRefresh: Bool = false) {
        guard !isLoadingFirstPage else { return }
        let previousHasMorePages = hasMorePages
        restartsFromFirstPage = false
        overlapUntilPage = 0
        removedSinceRefresh.removeAll()
        requestGeneration += 1
        let generation = requestGeneration
        isLoadingMore = false
        isLoadingFirstPage = true
        hasMorePages = true
        isLoadingAllPages = false
        pagingFailedSinceRefresh = false
        nextPage = 2
        snapshotLibrary = nil

        Task { [weak self] in
            guard let self else { return }
            var keepVisibleContent = false
            do {
                let uid = try await resolveUID()
                let session = await currentAccountStore.sessionID(for: uid)
                guard generation == requestGeneration else { return }
                pageRevision = Self.removalRevision[uid]
                snapshotLibrary = session == nil ? nil : folderStore.load(uid: uid)
                if self.uid != uid || ownerSession != session { filter = .all }
                keepVisibleContent = preservesContent && displayMode == .content && self.uid == uid && ownerSession == session
                if !keepVisibleContent {
                    tableView.tableFooterView = footerView
                    showSkeleton()
                }
                let loaded = try await client.loadCollections(page: 1, uid: uid)
                let currentSession = await currentAccountStore.sessionID(for: uid)
                guard generation == requestGeneration else { return }
                if self.uid != uid {
                    removedSinceRefresh.removeAll()
                    savedScrollOffsets.removeAll()
                }
                self.uid = uid
                ownerSession = session
                canRemove = session != nil && session == currentSession
                loadLibrary(uid: uid)
                if fullRefresh {
                    autoLoadPageLimit = Self.refreshPageLimit
                } else if let total = library?.cachedTotalCount, total > loaded.count * (Self.previewPageLimit - 1) {
                    autoLoadPageLimit = 1
                } else {
                    autoLoadPageLimit = Self.previewPageLimit
                }
                finishFirstPage(records: loaded)
            } catch {
                guard generation == requestGeneration else { return }
                if let preview = snapshotLibrary, await currentAccountStore.sessionID(for: preview.uid) == nil {
                    snapshotLibrary = nil
                    keepVisibleContent = false
                }
                if keepVisibleContent {
                    isLoadingFirstPage = false
                    hasMorePages = previousHasMorePages
                    // 旧列表只用于显示。服务端的页边界可能已移动，下次重试必须从首页建立新快照。
                    restartsFromFirstPage = true
                    pagingFailedSinceRefresh = true
                    footerView.stopAnimating()
                    if hasMorePages {
                        paginationButton.configuration?.title = UserContentL10n.text("重试")
                        setPagingFooter(paginationButton)
                    }
                    refreshControl.endRefreshing()
                    BottomToast.show(error.localizedDescription, style: .failure, in: view, duration: 3)
                } else {
                    showFirstPageError(error.localizedDescription)
                }
            }
        }
    }

    private func loadMoreIfNeeded() {
        guard let uid else { return }
        guard hasMorePages, !isLoadingMore, !isLoadingFirstPage else { return }
        if isRemovingRecord {
            needsNextPageAfterRemoval = true
            return
        }
        if restartsFromFirstPage {
            loadFirstPage(preservesContent: true)
            return
        }
        guard !records.isEmpty else { return }
        isLoadingMore = true
        setPagingFooter(footerView)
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
                setPagingFooter(paginationButton)
            }
        }
    }

    /// 自建分类读的是本地记录，后台补拉站点列表只用于校正，不在列表底部显示加载状态。
    private func setPagingFooter(_ footer: UIView) {
        updateImportPicker()
        tableView.tableFooterView = filter.usesLocalRecords ? nil : footer
        updateBatchPaging()
    }

    private func updateBatchPaging() {
        guard let batchEditor else { return }
        let canLoad = !filter.usesLocalRecords && hasMorePages && !isLoadingMore && !isLoadingFirstPage
        let title = tableView.tableFooterView === paginationButton ? paginationButton.configuration?.title : nil
        batchEditor.setPagingButton(title: canLoad ? (title ?? UserContentL10n.text("加载更多")) : nil)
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
        cacheTitles(loaded)
        displayMode = .content
        isLoadingFirstPage = false
        isLoadingMore = false
        hasMorePages = !records.isEmpty
        errorView.isHidden = true
        refreshControl.endRefreshing()
        footerView.stopAnimating()
        tableView.tableFooterView = filter.usesLocalRecords ? nil : footerView
        updateBatchPaging()
        reloadDisplayedRecords()
        if records.isEmpty, !loaded.isEmpty {
            loadFirstPage()
            return
        }
        if !hasMorePages { reconcileIfComplete() }
        loadAllPagesIfNeeded()
        // 大列表进页只取首页，总数改用个人资料校正
        if hasMorePages, !isLoadingAllPages { refreshTotalCountFromProfile() }
    }

    private func finishLoadMore(records loaded: [UserCollectionRecord], page: Int) {
        defer {
            updateImportPicker()
            updateBatchPaging()
        }
        isLoadingMore = false
        footerView.stopAnimating()
        guard !loaded.isEmpty else {
            hasMorePages = false
            isLoadingAllPages = false
            reconcileIfComplete()
            return
        }
        cacheTitles(loaded)
        nextPage = page + 1
        let oldCount = records.count
        var knownIDs = removedSinceRefresh.union(records.map(\.postID))
        records.append(contentsOf: loaded.filter { knownIDs.insert($0.postID).inserted })
        let newCount = records.count
        if newCount == oldCount, page <= overlapUntilPage {
            // 重取的旧页里全是已显示的帖子，接着取原来要加载的下一页
            loadMoreIfNeeded()
            return
        }
        guard newCount > oldCount else {
            isLoadingAllPages = false
            pagingFailedSinceRefresh = true
            paginationButton.configuration?.title = UserContentL10n.text("加载更多")
            setPagingFooter(paginationButton)
            return
        }
        if filter == .all {
            appendDisplayedRows(from: oldCount, to: newCount)
        } else if !filter.usesLocalRecords {
            reloadDisplayedRecords()
        } else if displayedRecords.isEmpty {
            updateEmptyState()
        }
        if isLoadingAllPages {
            if page < autoLoadPageLimit {
                loadMoreIfNeeded()
            } else {
                isLoadingAllPages = false
                refreshTotalCountFromProfile()
                paginationButton.configuration?.title = UserContentL10n.text("加载更多")
                setPagingFooter(paginationButton)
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
        updateTabStrip()
        tableView.tableHeaderView = nil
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
        updateTabStrip()
        tableView.tableHeaderView = nil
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
        loadFirstPage(preservesContent: true, fullRefresh: true)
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
        updateTabStrip()
        updateTableHeader()
        tableView.reloadData()
    }

    /// 取消收藏成功后，从站点列表、本地分类和当前界面移除。
    private func applyRemoval(of postID: Int) {
        removedSinceRefresh.insert(postID)
        _ = updateLibrary { $0.removePosts([postID]) }
        guard displayMode == .content else { return }
        records.removeAll { $0.postID == postID }
        let rows = displayedRecords.indices.filter { displayedRecords[$0].postID == postID }
        displayedRecords.removeAll { $0.postID == postID }
        if tableView.window == nil || rows.isEmpty {
            tableView.reloadData()
        } else {
            tableView.deleteRows(at: rows.map { IndexPath(row: $0, section: 0) }, with: .fade)
            if case .folder = filter {
                refreshVisibleFolderIndices()
            }
        }
        updateTabStrip()
        updateTableHeader()
        updateEmptyState()
    }

    /// 取消收藏后服务端后续帖子前移，回退一页重取，靠帖子 ID 去重，避免漏帖。
    private func rewindPaging() {
        overlapUntilPage = max(overlapUntilPage, nextPage - 1)
        nextPage = max(1, nextPage - 1)
    }

    /// 自建分类删行后原地更新可见行序号，避免整表刷新造成跳动。
    private func refreshVisibleFolderIndices() {
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard displayedRecords.indices.contains(indexPath.row),
                  let cell = tableView.cellForRow(at: indexPath) as? UserCollectionCell else { continue }
            cell.configure(displayedRecords[indexPath.row], index: indexPath.row + 1)
        }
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
        return currentPage.tableView(tableView, cellForRowAt: indexPath)
    }
}

extension UserCollectionsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard displayMode == .content, displayedRecords.indices.contains(indexPath.row) else { return }
        if tableView.isEditing {
            tableView.deselectRow(at: indexPath, animated: false)
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        openRecord(displayedRecords[indexPath.row])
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

    /// 取消行侧滑，避免与左右滑动切换分类冲突；全部单帖操作统一收进长按菜单。
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = contextMenuForRow(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func contextMenuForRow(at indexPath: IndexPath) -> UIMenu? {
        guard let uid, canRemove, !tableView.isEditing,
              displayMode == .content, displayedRecords.indices.contains(indexPath.row) else { return nil }
        let record = displayedRecords[indexPath.row]
        var actions: [UIAction] = []
        if library?.hasFolders == true {
            actions.append(UIAction(title: UserContentL10n.text("移至分类"), image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.presentFolderPicker(for: [record])
            })
        }
        actions.append(UIAction(
            title: UserContentL10n.text("取消收藏"),
            image: UIImage(systemName: "star.slash"),
            attributes: .destructive
        ) { [weak self] _ in
            guard self?.uid == uid else { return }
            self?.removeRecord(record)
        })
        return UIMenu(children: actions)
    }
}

// MARK: - 左右滑动切换分类

extension UserCollectionsViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    /// 当前可横滑切换的全部筛选顺序：全部 → 未分类 → 各自定义分类。
    private var availableFilters: [CollectionFolderFilter] {
        guard canRemove, let library, library.hasFolders else { return [.all] }
        return [.all, .uncategorized] + library.activeFolders.map { .folder($0.id) }
    }

    private func activate(_ page: CollectionFolderPage) {
        currentPage = page
        page.loadViewIfNeeded()
        page.table.dataSource = self
        page.table.delegate = self
        page.table.refreshControl = refreshControl
        page.onImport = { [weak self] in self?.openImportPicker() }
        page.contextBar.onImport = page.onImport
        page.contextBar.onSort = { [weak self] in self?.setReordering(true) }
    }

    private func showPage(_ page: CollectionFolderPage) {
        guard currentPage !== page else { return }
        savedScrollOffsets[currentPage.filter] = tableView.contentOffset
        currentPage.table.dataSource = currentPage
        currentPage.table.delegate = nil
        currentPage.table.refreshControl = nil
        currentPage.table.tableFooterView = nil
        activate(page)
    }

    private func adjacentPage(to controller: UIViewController, step: Int) -> CollectionFolderPage? {
        guard let page = controller as? CollectionFolderPage,
              let index = pagingFilters.firstIndex(of: page.filter),
              pagingFilters.indices.contains(index + step) else { return nil }
        return makePage(for: pagingFilters[index + step])
    }

    private func makePage(for target: CollectionFolderFilter) -> CollectionFolderPage {
        let page = CollectionFolderPage(filter: target)
        page.loadViewIfNeeded()
        prepare(page)
        page.initialOffset = savedScrollOffsets[target]
        return page
    }

    private func prepare(_ page: CollectionFolderPage) {
        let rows = CollectionFolderPresentation.records(for: page.filter, siteRecords: records, library: library)
        let rowsChanged = page.rows != rows || page.library != library
        page.library = library
        page.rows = rows
        updateFolderHeader(for: page)
        updateEmptyState(for: page)
        if rowsChanged { page.table.reloadData() }
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerBefore page: UIViewController) -> UIViewController? {
        adjacentPage(to: page, step: -1)
    }

    func pageViewController(_ pager: UIPageViewController, viewControllerAfter page: UIViewController) -> UIViewController? {
        adjacentPage(to: page, step: 1)
    }

    func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        isTurningPage = true
        savedScrollOffsets[currentPage.filter] = tableView.contentOffset
        if let page = pending.first as? CollectionFolderPage {
            prepare(page)
            page.initialOffset = savedScrollOffsets[page.filter]
            page.view.setNeedsLayout()
        }
    }

    func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        isTurningPage = false
        if completed, displayMode == .content, let page = pager.viewControllers?.first as? CollectionFolderPage,
           availableFilters.contains(page.filter) {
            filter = page.filter
            showPage(page)
            reloadDisplayedRecords(scrollTabStrip: true)
            updateNavigationItems()
            if !filter.usesLocalRecords { loadAllPagesIfNeeded() }
        } else {
            updatePager()
        }
    }

    private func updatePager() {
        guard !isTurningPage else { return }
        let filters = displayMode == .content && !tableView.isEditing ? availableFilters : []
        let needsReset = pagingFilters != filters || pager.viewControllers?.first !== currentPage
        pagingFilters = filters
        if filters.count > 1 {
            if pager.dataSource == nil { pager.dataSource = self }
        } else if pager.dataSource != nil {
            pager.dataSource = nil
        }
        if needsReset {
            pager.setViewControllers([currentPage], direction: .forward, animated: false)
        }
    }
}

// MARK: - 本地分类

extension UserCollectionsViewController {
    private func cacheTitles(_ page: [UserCollectionRecord]) {
        guard let library, !library.entries.isEmpty, !page.isEmpty else { return }
        let posts = page.map { CollectionFolderPost(postID: $0.postID, title: $0.title) }
        _ = updateLibrary { $0.updateTitles(from: posts) }
    }

    private func loadLibrary(uid: Int) {
        guard canRemove else {
            library = nil
            filter = .all
            updateNavigationItems()
            return
        }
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

    /// 分类数据变化后统一刷新：顶部标签栏、当前筛选、导航按钮和空态。
    private func libraryDidChange(_ updated: CollectionFolderLibrary) {
        library = updated
        reloadDisplayedRecords()
        updateNavigationItems()
        loadAllPagesIfNeeded()
    }

    private func reloadDisplayedRecords(scrollTabStrip: Bool = false) {
        filter = CollectionFolderPresentation.validated(filter, library: library)
        applyCurrentFilterContent(scrollTabStrip: scrollTabStrip)
    }

    private func applyCurrentFilterContent(scrollTabStrip: Bool) {
        if currentPage.filter != filter { showPage(makePage(for: filter)) }
        currentPage.library = library
        displayedRecords = displayMode == .content
            ? CollectionFolderPresentation.records(for: filter, siteRecords: records, library: library)
            : []
        if filter.usesLocalRecords {
            tableView.tableFooterView = nil
        } else if hasMorePages && (pagingFailedSinceRefresh || (filter == .uncategorized && displayedRecords.isEmpty && nextPage > autoLoadPageLimit)) {
            if !pagingFailedSinceRefresh { paginationButton.configuration?.title = UserContentL10n.text("加载更多") }
            tableView.tableFooterView = paginationButton
        } else if tableView.tableFooterView == nil {
            tableView.tableFooterView = footerView
        }
        updateTabStrip(animatedSelectionScroll: scrollTabStrip)
        updateTableHeader()
        tableView.reloadData()
        updateEmptyState()
    }

    private func setTabStripVisible(_ visible: Bool) {
        if !visible {
            tabStrip.configure(items: [], selected: .all)
        }
        tabStrip.isHidden = !visible
    }

    private func updateTabStrip(animatedSelectionScroll: Bool = false) {
        guard isViewLoaded else { return }
        updatePager()
        let visibleLibrary = displayMode == .content ? (canRemove ? library : nil) : snapshotLibrary
        guard let library = visibleLibrary, library.hasFolders else {
            setTabStripVisible(false)
            return
        }

        let folders = library.activeFolders
        let counts = folders.map { library.count(in: $0.id) }
        let complete = displayMode == .content && !hasMorePages
        let total = complete ? records.count : library.cachedTotalCount
        let uncategorizedCount = complete
            ? records.reduce(0) { $0 + (library.folderID(for: $1.postID) == nil ? 1 : 0) }
            : total.map { max(0, $0 - counts.reduce(0, +)) }
        var items: [CollectionFolderTabStrip.Item] = [
            CollectionFolderTabStrip.Item(
                filter: .all,
                title: UserContentL10n.text("全部"),
                countText: total?.formatted(),
                colorIndex: nil,
                accessibilityIdentifier: "collection-folder-tab-all",
                folderID: nil
            ),
            CollectionFolderTabStrip.Item(
                filter: .uncategorized,
                title: UserContentL10n.text("未分类"),
                countText: uncategorizedCount?.formatted(),
                colorIndex: nil,
                accessibilityIdentifier: "collection-folder-tab-uncategorized",
                folderID: nil
            )
        ]
        for (index, folder) in folders.enumerated() {
            items.append(CollectionFolderTabStrip.Item(
                filter: .folder(folder.id),
                title: folder.name,
                countText: counts[index].formatted(),
                colorIndex: CollectionFolderPalette.index(for: folder.name),
                accessibilityIdentifier: "collection-folder-tab-\(index)",
                folderID: folder.id
            ))
        }
        setTabStripVisible(true)
        tabStrip.isUserInteractionEnabled = displayMode != .firstPageError && !tableView.isEditing
        tabStrip.configure(items: items, selected: filter, animatedSelectionScroll: animatedSelectionScroll)
    }

    /// 列表表头：自建分类下放上下文排序条（随列表一起横滑，无高度跳动）；无分类时放轻量引导条。
    private func updateTableHeader() {
        guard isViewLoaded else { return }
        guard displayMode == .content else {
            tableView.tableHeaderView = nil
            return
        }
        if updateFolderHeader(for: currentPage) { return }
        if showsIntro {
            let banner = CollectionFolderIntroBanner(
                traits: traitCollection,
                onCreate: { [weak self] in self?.presentNewFolderSheet() },
                onClose: { [weak self] in self?.dismissIntro() }
            )
            banner.frame.size.width = tableView.bounds.width
            tableView.tableHeaderView = banner
            currentPage.sizeHeaderToFit()
            return
        }
        if tableView.tableHeaderView != nil {
            tableView.tableHeaderView = nil
        }
    }

    @discardableResult
    private func updateFolderHeader(for page: CollectionFolderPage) -> Bool {
        if canRemove, case .folder(let id) = page.filter, let folder = library?.folder(id: id) {
            let contextBar = page.contextBar
            let tableView = page.table
            contextBar.configure(count: page.rows.count, color: CollectionFolderStyle.color(forName: folder.name))
            contextBar.translatesAutoresizingMaskIntoConstraints = true
            contextBar.autoresizingMask = [.flexibleWidth]
            if tableView.tableHeaderView !== contextBar {
                contextBar.frame.size.width = tableView.bounds.width
                tableView.tableHeaderView = contextBar
            }
            page.sizeHeaderToFit()
            return true
        }
        return false
    }

    // MARK: 引导条

    private var introDismissKey: String? {
        uid.map { "collectionFolders.introDismissed.\($0)" }
    }

    /// 自己的收藏、还没有分类、引导条没被关掉时显示。
    private var showsIntro: Bool {
        guard canRemove, library?.hasFolders == false, !records.isEmpty, let introDismissKey else { return false }
        return !introDefaults.bool(forKey: introDismissKey)
    }

    private func dismissIntro() {
        guard let introDismissKey else { return }
        introDefaults.set(true, forKey: introDismissKey)
        updateTableHeader()
    }

    private func updateEmptyState() {
        updateEmptyState(for: currentPage)
    }

    private func updateEmptyState(for page: CollectionFolderPage) {
        let emptyView = page.emptyView
        let folderEmptyView = page.folderEmptyView
        guard displayMode == .content else {
            emptyView.isHidden = true
            folderEmptyView.isHidden = true
            return
        }
        let isEmpty = page.rows.isEmpty
        switch page.filter {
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
            let canImport = canRemove && isEmpty && records.contains { library?.folderID(for: $0.postID) == nil }
            folderEmptyView.actionButton?.isHidden = !canImport
            folderEmptyView.update(
                title: String(format: UserContentL10n.text("「%@」还没有帖子"), name),
                message: canImport || records.isEmpty ? "" : UserContentL10n.text("在全部收藏里长按帖子，选择「移至分类」。")
            )
            folderEmptyView.isHidden = !isEmpty
        }
    }

    func selectFilter(_ newFilter: CollectionFolderFilter) {
        guard !tableView.isEditing, !isTurningPage else { return }
        if displayMode == .skeleton, let snapshotLibrary {
            filter = CollectionFolderPresentation.validated(newFilter, library: snapshotLibrary)
            updateTabStrip(animatedSelectionScroll: true)
            return
        }
        if newFilter == filter {
            handleTabReselect()
            return
        }
        filter = newFilter
        reloadDisplayedRecords(scrollTabStrip: true)
        updateNavigationItems()
        if !newFilter.usesLocalRecords { loadAllPagesIfNeeded() }
    }

    private func loadAllPagesIfNeeded() {
        guard canRemove, library?.hasFolders == true, displayMode == .content,
              hasMorePages, nextPage <= autoLoadPageLimit, !isLoadingFirstPage, !isLoadingMore, !pagingFailedSinceRefresh else { return }
        isLoadingAllPages = true
        loadMoreIfNeeded()
    }

    /// 普通进页预取达到上限时，用个人资料校正总数，避免仅为显示数字遍历所有收藏。
    /// 帖子页新收藏、网页端取消收藏都不会更新本地缓存，所以每次没拉完都要校正，而不只是缓存为空时。
    private func refreshTotalCountFromProfile() {
        guard let uid, let ownerSession, canRemove, library?.hasFolders == true, hasMorePages else { return }
        let generation = requestGeneration
        let revision = Self.removalRevision[uid]
        Task { [weak self, client, currentAccountStore] in
            guard let profile = try? await client.loadProfile(uid: uid), profile.uid == uid,
                  let total = profile.collectionCount, total >= 0,
                  await currentAccountStore.sessionID(for: uid) == ownerSession,
                  let self, self.uid == uid, requestGeneration == generation,
                  Self.removalRevision[uid] == revision, Self.activeRemovals[uid] == nil,
                  hasMorePages, library?.cachedTotalCount != total else { return }
            _ = updateLibrary { $0.cachedTotalCount = total }
            updateTabStrip()
        }
    }

    /// 站点列表完整拉完且中途没有失败时，记下收藏总数并同步分类里的标题；不移出任何帖子。
    private func reconcileIfComplete() {
        guard canRemove, let uid, let library, !hasMorePages, !pagingFailedSinceRefresh,
              Self.activeRemovals[uid] == nil, pageRevision == Self.removalRevision[uid] else {
            updateTabStrip()
            updateEmptyState()
            return
        }
        if let updated = updateLibrary({ latest in
            latest.cachedTotalCount = records.count
        }), updated.folders != library.folders || updated.entries != library.entries {
            reloadDisplayedRecords()
        } else {
            updateTabStrip()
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
            navigationItem.rightBarButtonItems = nil
            return
        }
        let createItem = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak self] _ in
            self?.presentNewFolderSheet()
        })
        createItem.accessibilityLabel = UserContentL10n.text("新建分类")
        createItem.accessibilityIdentifier = "collection-folder-create"

        guard library.hasFolders else {
            navigationItem.rightBarButtonItems = [createItem]
            return
        }

        var actions: [UIAction] = []
        if !displayedRecords.isEmpty {
            actions.append(UIAction(title: UserContentL10n.text("批量编辑"), image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                self?.openBatchEditor()
            })
        }
        if case .folder(let id) = filter, library.folder(id: id) != nil {
            actions.append(UIAction(title: UserContentL10n.text("重命名分类"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.presentRenameSheet(folderID: id)
            })
        }
        actions.append(UIAction(title: UserContentL10n.text("管理分类"), image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.presentFolderManager()
        })

        let moreSymbol: String
        if #available(iOS 26.0, *) {
            moreSymbol = "ellipsis"
        } else {
            moreSymbol = "ellipsis.circle"
        }
        let moreItem = UIBarButtonItem(image: UIImage(systemName: moreSymbol), menu: UIMenu(children: actions))
        moreItem.accessibilityLabel = UserContentL10n.text("更多")
        moreItem.accessibilityIdentifier = "collection-folder-more"
        // index 0 在最右，iOS 26 下会自动合并成「＋ | ···」液态玻璃按钮组
        navigationItem.rightBarButtonItems = [moreItem, createItem]
    }

    private func presentNewFolderSheet() {
        guard let library else { return }
        CollectionFolderNamePrompt.present(on: self, title: UserContentL10n.text("新建分类"), initialName: nil) { [weak self] name in
            guard let self, uid == library.uid,
                  let updated = updateLibrary({ _ = try $0.createFolder(name: name) }) else { return }
            libraryDidChange(updated)
        }
    }

    private func presentRenameSheet(folderID: String) {
        guard let library, let folder = library.folder(id: folderID) else { return }
        CollectionFolderNamePrompt.present(on: self, title: UserContentL10n.text("重命名分类"), initialName: folder.name) { [weak self] name in
            guard let self, uid == library.uid,
                  let updated = updateLibrary({ try $0.renameFolder(id: folderID, to: name) }) else { return }
            libraryDidChange(updated)
        }
    }

    private func confirmDeleteFolder(folderID: String) {
        guard let library, let folder = library.folder(id: folderID) else { return }
        let count = library.count(in: folder.id)
        let performDelete = { [weak self] in
            guard let self, self.uid == library.uid,
                  let updated = updateLibrary({ $0.deleteFolder(id: folder.id) }) else { return }
            libraryDidChange(updated)
        }
        guard count > 0 else {
            performDelete()
            return
        }
        let alert = UIAlertController(
            title: String(format: UserContentL10n.text("删除「%@」？"), folder.name),
            message: String(format: UserContentL10n.text("其中 %ld 篇帖子会移到「未分类」，收藏不受影响。"), count),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: UserContentL10n.text("删除"), style: .destructive) { _ in performDelete() })
        present(alert, animated: true)
    }

    // MARK: 管理与移动

    private func presentFolderManager() {
        guard let library else { return }
        let manager = CollectionFolderManagerViewController(library: library, cleanup: makeFolderCleanup()) { [weak self] change in
            guard let self, uid == library.uid, let updated = updateLibrary(change) else { return nil }
            libraryDidChange(updated)
            return updated
        }
        presentSheet(manager)
    }

    /// 清理只在当前账号已登录时提供；核对前后都确认还是同一会话，避免拿别的账号的列表删分类。
    private func makeFolderCleanup() -> CollectionFolderCleanup? {
        guard let uid, let ownerSession, canRemove else { return nil }
        let client = client
        let accounts = currentAccountStore
        return CollectionFolderCleanup(
            loadPage: { page in try await client.loadCollections(page: page, uid: uid) },
            loadTotal: {
                guard await accounts.sessionID(for: uid) == ownerSession else { throw CancellationError() }
                let profile = try await client.loadProfile(uid: uid)
                guard profile.uid == uid else { throw CancellationError() }
                return profile.collectionCount
            }
        )
    }

    private func presentFolderPicker(for selected: [UserCollectionRecord], from editor: CollectionBatchEditViewController? = nil) {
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
            guard let self, uid == library.uid, move(selected, to: folderID) else { return }
            if let editor, navigationController?.topViewController === editor {
                navigationController?.popViewController(animated: true)
            }
        }
        presentSheet(picker, from: editor)
    }

    @discardableResult
    func move(_ selected: [UserCollectionRecord], to folderID: String?) -> Bool {
        let posts = selected.map { CollectionFolderPost(postID: $0.postID, title: $0.title) }
        guard let library = updateLibrary({ try $0.move(posts, to: folderID) }) else { return false }
        setReordering(false)
        libraryDidChange(library)
        let name = folderID.flatMap { library.folder(id: $0)?.name } ?? UserContentL10n.text("未分类")
        BottomToast.show(String(format: UserContentL10n.text("已移至「%@」"), name), in: view)
        return true
    }

    private func presentSheet(_ root: UIViewController, from presenter: UIViewController? = nil) {
        let navigation = UINavigationController(rootViewController: root)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        (presenter ?? self).present(navigation, animated: true)
    }

    // MARK: 编辑与排序模式

    private var batchScopeTitle: String {
        switch filter {
        case .all: return UserContentL10n.text("全部收藏")
        case .uncategorized: return UserContentL10n.text("未分类")
        case .folder(let id): return library?.folder(id: id)?.name ?? UserContentL10n.text("全部收藏")
        }
    }

    private func updateImportPicker() {
        guard let picker = importPicker else { return }
        guard canRemove, displayMode == .content, case .folder = filter else {
            importPicker = nil
            picker.dismiss(animated: true)
            return
        }
        let candidates = CollectionFolderPresentation.records(for: .uncategorized, siteRecords: records, library: library)
        picker.update(records: candidates)
        let moreTitle = paginationButton.configuration?.title ?? UserContentL10n.text("加载更多")
        picker.updateImportPaging(hasMore: hasMorePages, loading: isLoadingMore || isLoadingFirstPage, moreTitle: moreTitle)
    }

    func openImportPicker() {
        guard canRemove, !tableView.isEditing, presentedViewController == nil,
              case .folder(let folderID) = filter, let folder = library?.folder(id: folderID),
              let owner = uid, let session = ownerSession else { return }
        let title = String(format: UserContentL10n.text("导入到「%@」"), folder.name)
        let picker = CollectionBatchEditViewController(records: [], scopeTitle: title, mode: .importUncategorized)
        importPicker = picker
        picker.onLoadMore = { [weak self] in self?.loadMoreIfNeeded() }
        picker.onConfirmImport = { [weak self, weak picker] selected in
            guard let self, let picker else { return }
            picker.isSubmitting = true
            Task { @MainActor in
                guard await self.currentAccountStore.sessionID(for: owner) == session, self.uid == owner,
                      picker.navigationController?.presentingViewController != nil else {
                    picker.dismiss(animated: true)
                    return
                }
                let postIDs = Set(selected.map(\.postID))
                let candidates = self.records.filter { postIDs.contains($0.postID) }
                guard let updated = self.updateLibrary({ latest in
                    let posts = candidates.filter { latest.folderID(for: $0.postID) == nil }
                        .map { CollectionFolderPost(postID: $0.postID, title: $0.title) }
                    try latest.move(posts, to: folderID)
                }) else {
                    picker.isSubmitting = false
                    return
                }
                self.libraryDidChange(updated)
                picker.dismiss(animated: true)
            }
        }
        let navigation = UINavigationController(rootViewController: picker)
        navigation.sheetPresentationController?.detents = [.large()]
        present(navigation, animated: true)
        updateImportPicker()
    }

    func openBatchEditor() {
        guard canRemove, displayMode == .content, !displayedRecords.isEmpty, !tableView.isEditing, let navigationController,
              navigationController.topViewController === self || navigationController.topViewController === parent,
              let owner = uid else { return }
        let editor = CollectionBatchEditViewController(records: displayedRecords, scopeTitle: batchScopeTitle)
        editor.onMove = { [weak self, weak editor] selected in
            guard let self, let editor, uid == owner else { return }
            presentFolderPicker(for: selected, from: editor)
        }
        editor.onLoadMore = { [weak self] in self?.loadMoreIfNeeded() }
        batchEditor = editor
        updateBatchPaging()
        navigationController.pushViewController(editor, animated: true)
    }

    func setReordering(_ enabled: Bool) {
        guard tableView.isEditing != enabled, !enabled || filter.allowsReorder else { return }
        tableView.setEditing(enabled, animated: true)
        updatePager()
        tabStrip.setInteractionEnabled(!enabled)
        contextBar.isUserInteractionEnabled = !enabled
        contextBar.alpha = enabled ? 0.45 : 1
        tableView.tableHeaderView?.isUserInteractionEnabled = !enabled
        tableView.refreshControl = enabled ? nil : refreshControl
        navigationItem.hidesBackButton = enabled
        if enabled {
            let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.setReordering(false)
            })
            done.accessibilityIdentifier = "collection-edit-done"
            navigationItem.rightBarButtonItems = [done]
            navigationItem.title = UserContentL10n.text("调整顺序")
            syncTabControls()
            BottomToast.show(UserContentL10n.text("拖动右侧手柄可调整顺序"), style: .info, in: view, duration: 3)
        } else {
            navigationItem.title = title
            refreshCloudLibrary()
            updateNavigationItems()
        }
    }

    func removeRecord(_ record: UserCollectionRecord) {
        guard let ownerUID = uid, canRemove, let ownerSession, !isRemovingRecord else { return }
        // 在第一次写请求之前冻结页边界，删除期间返回的旧页不能追加到当前列表。
        isRemovingRecord = true
        needsNextPageAfterRemoval = isLoadingMore || isLoadingAllPages
        if isLoadingMore {
            requestGeneration += 1
            isLoadingMore = false
            footerView.stopAnimating()
        }
        setReordering(false)
        let progressToast = BottomToast.show(UserContentL10n.text("正在取消收藏…"), style: .progress, in: view, duration: 120)
        Task { [weak self] in
            guard let self else { return }
            let revisionBefore = Self.removalRevision[ownerUID]
            Self.activeRemovals[ownerUID, default: 0] += 1
            let operationRevision = UUID()
            Self.removalRevision[ownerUID] = operationRevision
            var failure: Error?
            do {
                guard await currentAccountStore.sessionID(for: ownerUID) == ownerSession else {
                    throw CancellationError()
                }
                _ = try await collectionSubmitter.removeFavorite(
                    postID: "\(record.postID)",
                    referer: NodeSeekSite.postURL(id: "\(record.postID)", page: 1),
                    expectedSession: ownerSession
                )
            } catch {
                failure = error
            }
            BottomToast.dismiss(progressToast)
            Self.activeRemovals[ownerUID, default: 1] -= 1
            if Self.activeRemovals[ownerUID] == 0 { Self.activeRemovals[ownerUID] = nil }
            let isolatedRemoval = revisionBefore == pageRevision && Self.removalRevision[ownerUID] == operationRevision
                && Self.activeRemovals[ownerUID] == nil
            let finishedRevision = UUID()
            Self.removalRevision[ownerUID] = finishedRevision
            guard await currentAccountStore.sessionID(for: ownerUID) == ownerSession, uid == ownerUID else {
                isRemovingRecord = false
                if failure == nil { _ = try? folderStore.update(uid: ownerUID) { $0.removePosts([record.postID]) } }
                return
            }
            if failure == nil { applyRemoval(of: record.postID) }
            isRemovingRecord = false
            if hasMorePages && failure == nil && (!isolatedRemoval || restartsFromFirstPage || records.isEmpty) {
                loadFirstPage(preservesContent: true)
            } else if hasMorePages {
                if failure == nil {
                    pageRevision = finishedRevision
                    rewindPaging()
                }
                if needsNextPageAfterRemoval { loadMoreIfNeeded() }
            }
            if let failure, !UserFacingError.isCancellation(failure) {
                let message = UserFacingError.message(for: failure, fallback: UserContentL10n.text("操作未完成，请刷新后再试。"))
                BottomToast.show(message, style: .failure, in: navigationController?.visibleViewController?.view ?? view, duration: 3)
            } else if failure == nil {
                BottomToast.show(UserContentL10n.text("已取消收藏"), in: view)
            }
        }
    }
}
