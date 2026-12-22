//
//  PostListView.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit
import Foundation

protocol PostListViewDelegate: AnyObject {
    func postListView(_ listView: PostListView, didSelectPostAt index: Int)
    func postListViewDidRequestRefresh(_ listView: PostListView)
    func postListViewDidRequestFirstPageRetry(_ listView: PostListView)
    func postListView(_ listView: PostListView, didApproachBottomAt index: Int, totalCount: Int)
}

final class PostListView: UIView {
    private enum DisplayMode {
        case content
        case skeleton
        case firstPageError
    }

    weak var delegate: PostListViewDelegate?
    var onOpenAuthorPreview: ((UIViewController) -> Void)?
    var onScroll: ((UIScrollView) -> Void)?
    /// 松手时的纵向甩动速度，正值表示继续往下看。快速甩动时手指按着的时间太短，只能靠它判断方向。
    var onEndDragging: ((CGFloat) -> Void)?

    var keyboardDismissBackgrounds: [UIView] { [self, tableView, errorStackView] }
    /// 搜索页设置后，标题里命中的关键词会高亮；首页不设置，保持为空。
    var searchHighlightTerms: [String] = [] {
        didSet {
            guard searchHighlightTerms != oldValue else { return }
            // 关键词属于排版条件，变了就重新排版；新结果到达前先换词也不会用到旧缓存
            guard displayMode == .content, !items.isEmpty else { return }
            resetLayoutCache()
            reloadTable()
        }
    }

    let showsCategory: Bool
    private let compactsViewCount: Bool

    private let tableView = UITableView(frame: .zero, style: .plain)
    var scrollView: UIScrollView { tableView }
    private let refreshControl = UIRefreshControl()
    private var displayMode: DisplayMode = .content
    private var items: [PostListItem] = []
    private let minimumSkeletonRowCount = 8
    private let estimatedSkeletonRowHeight = PostListCellStyle.Avatar.skeletonSize
        + PostListCellStyle.Layout.verticalContentInset * 2
    private let leadingScreensForBatching: CGFloat = 2.0
    private var skeletonRowCount: Int = 8
    private var lastBatchFetchRequestedItemCount: Int?
    // 行排版缓存，按帖子 ID 存；数据到达时在后台提前算好，滚动时直接取行高和文字。
    private var layoutCache: [String: PostSummaryLayout] = [:]
    private let layoutQueue = DispatchQueue(label: "com.nodeseek.app.post-list-layout", qos: .userInitiated)
    private var layoutWidth: CGFloat = 0
    /// 正在执行带动画的回顶，结束时需确认真的贴到了顶部。
    private var isScrollingToTop = false

    private let loadMoreIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        return indicator
    }()

    private let errorTitleLabel: UILabel = {
        let label = UILabel()
        label.text = NSLocalizedString("加载失败", tableName: "Search", comment: "")
        label.textColor = .label
        label.textAlignment = .center
        return label
    }()

    private let errorMessageLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private lazy var retryButton: UIButton = {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "post-list-first-page-retry-button"
        button.addTarget(self, action: #selector(retryFirstPageTapped), for: .touchUpInside)
        return button
    }()

    private lazy var webButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.buttonSize = .large
        config.setTitleFont(AppTypography.font(.body))
        let button = UIButton(configuration: config)
        button.addAction(UIAction { [weak self] _ in self?.webAction?() }, for: .touchUpInside)
        button.accessibilityIdentifier = "post-list-first-page-web-button"
        return button
    }()

    private var webAction: (() -> Void)?
    private lazy var errorStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [errorTitleLabel, errorMessageLabel, webButton, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.isHidden = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.accessibilityIdentifier = "post-list-first-page-error"
        return stack
    }()

    private lazy var loadMoreContainer: UIView = {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
        container.addSubview(loadMoreIndicator)
        NSLayoutConstraint.activate([
            loadMoreIndicator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            loadMoreIndicator.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }()

    init(frame: CGRect = .zero, showsCategory: Bool = false, compactsViewCount: Bool = false) {
        self.showsCategory = showsCategory
        self.compactsViewCount = compactsViewCount
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func setItems(_ items: [PostListItem]) {
        hideErrorView()
        if self.items.count != items.count {
            lastBatchFetchRequestedItemCount = nil
        }
        if displayMode == .content, self.items == items {
            return
        }
        if displayMode != .content {
            self.items = items
            displayMode = .content
            resetLayoutCache()
            prefetchAvatars(for: items)
            reloadTable()
            return
        }

        if let appendIndexPaths = makeAppendIndexPaths(from: self.items, to: items) {
            // 先完成上次 reload 的布局，批量插入开始前数据源仍须保持旧行数。
            tableView.layoutIfNeeded()
            let appendedItems = Array(items[appendIndexPaths[0].row...])
            prefetchLayouts(for: appendedItems)
            prefetchAvatars(for: appendedItems)
            // 分页追加发生在滚动底部，关闭 row 插入动画可以避免调整 contentOffset 时牵动上方内容。
            UIView.performWithoutAnimation {
                tableView.performBatchUpdates {
                    self.items = items
                    tableView.insertRows(at: appendIndexPaths, with: .none)
                }
            }
            return
        }

        self.items = items
        resetLayoutCache()
        prefetchAvatars(for: items)
        reloadTable()
    }

    func updateVisitedState(at index: Int, isVisited: Bool) {
        guard displayMode == .content else { return }
        guard items.indices.contains(index) else { return }
        let existing = items[index]
        guard existing.isVisited != isVisited else { return }
        items[index] = PostListItem(post: existing.post, isVisited: isVisited)
        let indexPath = IndexPath(row: index, section: 0)
        if let cell = tableView.cellForRow(at: indexPath) as? PostSummaryCell {
            cell.configure(
                with: items[index], layout: layout(for: items[index]), searchHighlightTerms: searchHighlightTerms,
                showsCategory: showsCategory, compactsViewCount: compactsViewCount
            )
        }
    }

    func showLoadingSkeleton() {
        hideErrorView()
        guard displayMode != .skeleton else { return }
        displayMode = .skeleton
        lastBatchFetchRequestedItemCount = nil
        skeletonRowCount = currentSkeletonRowCount()
        hideLoadingMore()
        reloadTable()
    }

    func hideLoadingSkeleton() {
        guard displayMode == .skeleton else { return }
        displayMode = .content
        reloadTable()
    }

    func showFirstPageError(message: String, webAction: (() -> Void)? = nil) {
        let action = webAction.map { (NSLocalizedString("challenge.action", tableName: "PostList", comment: ""), $0) }
        showFirstPageMessage(message, isError: true, action: action)
    }

    /// 没有内容时的说明文字（如搜索词太短），不是加载失败，不显示标题和重试按钮。
    func showEmptyMessage(_ message: String, action: (title: String, handler: () -> Void)? = nil) {
        showFirstPageMessage(message, isError: false, action: action)
    }

    private func showFirstPageMessage(_ message: String, isError: Bool, action: (title: String, handler: () -> Void)?) {
        displayMode = .firstPageError
        items = []
        lastBatchFetchRequestedItemCount = nil
        hideLoadingMore()
        hideRefreshing()
        errorTitleLabel.isHidden = !isError
        webAction = action?.handler
        webButton.configuration?.title = action?.title
        webButton.isHidden = action == nil
        var retryConfiguration: UIButton.Configuration = action == nil ? .filled() : .plain()
        retryConfiguration.title = NSLocalizedString("重试", tableName: "Search", comment: "")
        retryConfiguration.cornerStyle = .capsule
        retryConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18)
        retryConfiguration.setTitleFont(AppTypography.font(.body))
        retryButton.configuration = retryConfiguration
        retryButton.isHidden = !isError
        errorMessageLabel.text = message
        errorStackView.isHidden = false
        reloadTable()
    }

    func hideFirstPageError() {
        guard displayMode == .firstPageError else {
            hideErrorView()
            return
        }
        displayMode = .content
        hideErrorView()
        reloadTable()
    }

    func showLoadingMore() {
        loadMoreIndicator.startAnimating()
    }

    func hideLoadingMore() {
        loadMoreIndicator.stopAnimating()
        lastBatchFetchRequestedItemCount = nil
    }

    /// 再次点按 Tab 静默刷新时的轻震。不用代码触发系统转圈：beginRefreshing 会突然改顶部留白，
    /// 和回顶动画、整表刷新叠在一起会让列表抖动。
    func playRefreshFeedback() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func hideRefreshing() {
        refreshControl.endRefreshing()
    }

    func scrollToTop(animated: Bool) {
        let top = topContentOffset
        guard animated else {
            isScrollingToTop = false
            tableView.setContentOffset(top, animated: false)
            return
        }
        guard tableView.contentOffset.y != top.y else { return }
        // 离顶部超过一屏时先瞬移到一屏内，动画只走最后一屏：
        // 长距离动画途经的行会用真实行高替换估算值，UIKit 修正位置后动画会停在半路
        let viewportHeight = tableView.bounds.height
        if viewportHeight > 0, tableView.contentOffset.y - top.y > viewportHeight {
            tableView.setContentOffset(CGPoint(x: 0, y: top.y + viewportHeight), animated: false)
            tableView.layoutIfNeeded()
        }
        isScrollingToTop = true
        tableView.setContentOffset(top, animated: true)
    }

    /// 回顶动画途中数据回来会整表刷新，动画可能被打断停在半路；用户没在拖动时再对齐一次顶部。
    func settleAtTopIfIdle() {
        guard !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating else { return }
        guard tableView.contentOffset.y != topContentOffset.y else { return }
        scrollToTop(animated: true)
    }

    private var topContentOffset: CGPoint {
        CGPoint(x: 0, y: -tableView.adjustedContentInset.top)
    }

    func refreshVisibleAppearanceForCurrentTraits() {
        resetLayoutCache()
        tableView.visibleCells.forEach { cell in
            (cell as? PostSummaryCell)?.applyCurrentTheme()
        }
    }

    private func updateErrorTextSize() {
        errorTitleLabel.font = AppTypography.font(.headline)
        errorMessageLabel.font = AppTypography.font(.subheadline)
        webButton.setNeedsUpdateConfiguration()
        retryButton.setNeedsUpdateConfiguration()
    }

    private func setupUI() {
        PostSummaryText.prewarmSymbolImages()
        updateErrorTextSize()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(PostSummaryCell.self, forCellReuseIdentifier: PostSummaryCell.reuseIdentifier)
        tableView.register(PostSummarySkeletonCell.self, forCellReuseIdentifier: PostSummarySkeletonCell.reuseIdentifier)
        // 帖子行高由 heightForRowAt 提供，骨架行仍按约束自适应。
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = estimatedSkeletonRowHeight
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .singleLine
        tableView.showsVerticalScrollIndicator = true
        tableView.tableFooterView = loadMoreContainer
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl
        tableView.translatesAutoresizingMaskIntoConstraints = false
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange(_:)),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(specialFollowKeywordsDidChange(_:)),
            name: SpecialFollowKeywordStore.didChangeNotification,
            object: SpecialFollowKeywordStore.shared
        )

        addSubview(tableView)
        addSubview(errorStackView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.topAnchor.constraint(equalTo: topAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor),

            errorStackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            errorStackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            errorStackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            errorStackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }

    private func hideErrorView() {
        errorStackView.isHidden = true
    }

    private func makeAppendIndexPaths(from oldItems: [PostListItem], to newItems: [PostListItem]) -> [IndexPath]? {
        guard newItems.count > oldItems.count else { return nil }
        guard !oldItems.isEmpty else { return nil }

        for index in oldItems.indices where oldItems[index].post.id != newItems[index].post.id {
            return nil
        }

        return (oldItems.count..<newItems.count).map { IndexPath(row: $0, section: 0) }
    }

    @objc private func handlePullToRefresh() {
        delegate?.postListViewDidRequestRefresh(self)
    }

    @objc private func appTextSizeDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.appTextSizeDidChange(notification)
            }
            return
        }
        updateErrorTextSize()
        guard displayMode == .content else { return }
        // 字号变了缓存键会变，先预热再刷新。
        PostSummaryText.prewarmSymbolImages()
        resetLayoutCache()
        reloadTable()
    }

    @objc private func specialFollowKeywordsDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.specialFollowKeywordsDidChange(notification)
            }
            return
        }
        guard displayMode == .content else { return }
        resetLayoutCache()
        reloadTable()
    }

    @objc private func retryFirstPageTapped() {
        delegate?.postListViewDidRequestFirstPageRetry(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = currentLayoutWidth()
        if width != layoutWidth {
            layoutWidth = width
            if displayMode == .content, !items.isEmpty {
                resetLayoutCache()
                tableView.reloadData()
            }
        }
        guard displayMode == .skeleton else { return }
        let targetRowCount = currentSkeletonRowCount()
        guard targetRowCount != skeletonRowCount else { return }
        skeletonRowCount = targetRowCount
        reloadTable()
    }

    private func reloadTable() {
        tableView.reloadData()
        scheduleBatchFetchCheck()
    }

    /// 行内容实际可用宽度；横屏时 cell 内容区会避开安全区。
    private func currentLayoutWidth() -> CGFloat {
        max(0, tableView.bounds.width - tableView.safeAreaInsets.left - tableView.safeAreaInsets.right)
    }

    private func currentLayoutContext() -> PostSummaryLayout.Context? {
        let width = currentLayoutWidth()
        guard width > 0 else { return nil }
        return .current(
            width: width,
            traitCollection: tableView.traitCollection,
            searchHighlightTerms: searchHighlightTerms, showsCategory: showsCategory, compactsViewCount: compactsViewCount
        )
    }

    /// 取某行排版：缓存命中直接用，否则在主线程同步补算（后台还没算到这一行时）。
    private func layout(for item: PostListItem) -> PostSummaryLayout? {
        guard let context = currentLayoutContext() else { return nil }
        if let cached = layoutCache[item.post.id], cached.matches(item, context: context) {
            return cached
        }
        let layout = PostSummaryLayout.make(item: item, context: context)
        layoutCache[item.post.id] = layout
        return layout
    }

    private func resetLayoutCache() {
        layoutCache.removeAll()
        prefetchLayouts(for: items)
    }

    private func prefetchLayouts(for items: [PostListItem]) {
        guard let context = currentLayoutContext() else { return }
        let pending = items.filter { layoutCache[$0.post.id]?.matches($0, context: context) != true }
        guard !pending.isEmpty else { return }
        layoutQueue.async { [weak self] in
            let layouts = pending.map { PostSummaryLayout.make(item: $0, context: context) }
            DispatchQueue.main.async {
                guard let self else { return }
                for layout in layouts {
                    // 期间已被主线程补算或条件已变的不覆盖。
                    guard self.layoutCache[layout.item.post.id]?.matches(layout.item, context: layout.context) != true else { continue }
                    self.layoutCache[layout.item.post.id] = layout
                }
            }
        }
    }

    private func prefetchAvatars(for items: [PostListItem]) {
        let urls = items
            .filter { AuthorDisplayPolicy.isDisplayable($0.post.authorName) }
            .map(\.post.avatarURL)
        AvatarImageLoader.shared.prefetch(urls)
    }

    private func currentSkeletonRowCount() -> Int {
        let visibleHeight = max(bounds.height, tableView.bounds.height)
        guard visibleHeight > 0 else { return minimumSkeletonRowCount }
        let visibleRows = Int(ceil(visibleHeight / estimatedSkeletonRowHeight)) + 1
        return max(minimumSkeletonRowCount, visibleRows)
    }
}

extension PostListView: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch displayMode {
        case .content:
            return items.count
        case .skeleton:
            return skeletonRowCount
        case .firstPageError:
            return 0
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch displayMode {
        case .content:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: PostSummaryCell.reuseIdentifier,
                for: indexPath
            )
            let item = items[indexPath.row]
            if let cell = cell as? PostSummaryCell {
                cell.onOpenAuthorPreview = onOpenAuthorPreview
                cell.configure(
                    with: item, layout: layout(for: item), searchHighlightTerms: searchHighlightTerms,
                    showsCategory: showsCategory, compactsViewCount: compactsViewCount
                )
            }
            return cell
        case .skeleton, .firstPageError:
            return tableView.dequeueReusableCell(
                withIdentifier: PostSummarySkeletonCell.reuseIdentifier,
                for: indexPath
            )
        }
    }
}

extension PostListView: UITableViewDelegate {
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard displayMode == .content, items.indices.contains(indexPath.row),
              let layout = layout(for: items[indexPath.row]) else {
            return UITableView.automaticDimension
        }
        // 设置行高时分割线占用行内高度，需要加回来，保持与自适应行高一致。
        let separatorHeight = tableView.separatorStyle == .none ? 0 : 1 / layout.context.displayScale
        return layout.height + separatorHeight
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard displayMode == .content else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        delegate?.postListView(self, didSelectPostAt: indexPath.row)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // 用户自己接管滚动，不再强制贴顶
        isScrollingToTop = false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard isScrollingToTop else { return }
        isScrollingToTop = false
        // 兜底：行高修正仍可能让动画停在半路，直接贴顶；贴顶后顶部几行实测高度再修正一次，所以最多补两次
        for _ in 0..<2 where scrollView.contentOffset.y != topContentOffset.y {
            scrollView.setContentOffset(topContentOffset, animated: false)
            tableView.layoutIfNeeded()
        }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        onEndDragging?(velocity.y)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        requestBatchFetchIfNeeded()
        onScroll?(scrollView)
    }

    /// 距离底部不足 leadingScreensForBatching 屏时提前请求下一页。
    private func requestBatchFetchIfNeeded() {
        guard canRequestBatchFetch() else { return }
        let viewportHeight = tableView.bounds.height
        guard viewportHeight > 0 else { return }
        let remainingDistance = tableView.contentSize.height - (tableView.contentOffset.y + viewportHeight)
        guard remainingDistance <= viewportHeight * leadingScreensForBatching else { return }

        let totalCount = items.count
        lastBatchFetchRequestedItemCount = totalCount
        AppLog.info(.postList, "提前触发帖子列表分页: itemCount=\(totalCount), leadingScreens=\(leadingScreensForBatching)")
        delegate?.postListView(
            self,
            didApproachBottomAt: max(totalCount - 1, 0),
            totalCount: totalCount
        )
    }

    /// 内容变化后补一次检查：首屏内容不足一屏时，没有滚动也要能继续加载。
    fileprivate func scheduleBatchFetchCheck() {
        DispatchQueue.main.async { [weak self] in
            self?.requestBatchFetchIfNeeded()
        }
    }

    private func canRequestBatchFetch() -> Bool {
        guard displayMode == .content else { return false }
        guard !items.isEmpty else { return false }
        guard lastBatchFetchRequestedItemCount != items.count else { return false }
        return true
    }
}
