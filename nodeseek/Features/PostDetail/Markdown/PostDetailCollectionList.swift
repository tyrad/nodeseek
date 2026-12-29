import UIKit

/// 每个展示位置有独立标识：同一条评论可以同时出现在热评及分页列表中。
final class PostDetailCollectionList: NSObject, UICollectionViewDelegateFlowLayout {
    private final class CachedText {
        let source: DetailFloorSource
        let appearance: DetailTextAppearance
        let blocks: [DetailLayoutBlock]
        init(_ request: DetailFloorRequest, _ blocks: [DetailLayoutBlock]) {
            source = request.source
            appearance = request.appearance
            self.blocks = blocks
        }
    }

    private weak var page: PostDetailViewController?
    private lazy var sizingEntryHint = DetailEntryHintCell(frame: .zero)
    private lazy var sizingFilterBanner = DetailAuthorFilterBannerCell(frame: .zero)
    private let flow = UICollectionViewFlowLayout()
    let view: UICollectionView
    private(set) var rows: [PostDetailViewController.DetailRow] = []
    private var keys: [String] = []
    private var rowsByKey: [String: PostDetailViewController.DetailRow] = [:]
    private struct FloorHeights {
        typealias Measurement = (width: CGFloat, height: CGFloat)
        var latest: Measurement
        var previous: Measurement?
        // 内容变更或尚未装完时，旧高度只用于预估，不能跳过实测。
        var isSettled = false

        func estimate(at width: CGFloat) -> CGFloat {
            if let previous, previous.width == width { return previous.height }
            return latest.height
        }

        mutating func record(width: CGFloat, height: CGFloat, settled: Bool) {
            if latest.width != width { previous = latest }
            else if abs(latest.height - height) >= 0.5 { previous = nil }
            latest = (width, height)
            isSettled = settled
        }
    }

    private var heights: [String: FloorHeights] = [:]
    #if DEBUG
    var onMeasureFloor: ((String) -> Void)?
    #endif
    private var headerEstimate: CGFloat = 100
    private var showsAccountAge = RegistrationIndexStore.shared.enabled
    /// 测评标签选中栏，按楼层 key 和楼层内第几个标签组记录。
    private struct TabGroup: Hashable { let floor: String; let ordinal: Int }
    private var disclosures: [String: DetailBlockStack.DisclosureState] = [:]
    private var tabSelections: [TabGroup: Int] = [:]
    private let cache = NSCache<NSString, CachedText>()
    private var requestedPage: Int?
    private var retryOnNextDrag = false
    private enum UserScrollPhase { case idle, dragging, decelerating }
    private var userScrollPhase = UserScrollPhase.idle
    private var lastOffsetY: CGFloat = 0
    private var queuedRows: [(row: PostDetailViewController.DetailRow, key: String)] = []
    private var refreshQueuedBanner = false
    private var batchCheckScheduled = false
    private var generation = 0
    private var previousAppearance: DetailTextAppearance?
    private weak var highlightedFloor: DetailFloorListCell?
    private var pendingAnchorKey: String?
    /// 后台期间列表布局可能仍停在骨架屏，滚动会越界闪退；先记下目标，回到前台再滚。
    private var deferredScroll: (key: String, position: UICollectionView.ScrollPosition)?
    private var revealCover: UIView?
    private var revealDeadline: CFTimeInterval = 0
    private var settledChecks = 0
    /// 停在列表底部的校准截止时间；nil 表示不在校准。
    private var endPinDeadline: CFTimeInterval?
    private var endPinSettledChecks = 0
    /// 每次开始或取消贴底都递增，旧的校准回调发现代数不符就停下。
    private var endPinGeneration = 0
    /// 后台期间不滚动，回到前台再贴底。
    private var deferredEndPinTimeout: TimeInterval?
    var renderer = DetailFloorRenderer()
    var headerSource: DetailFloorSource?
    private lazy var data = UICollectionViewDiffableDataSource<Int, String>(collectionView: view) { [weak self] collection, path, key in
        self?.cell(in: collection, at: path, key: key)
    }

    init(page: PostDetailViewController) {
        self.page = page
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        flow.footerReferenceSize = CGSize(width: 1, height: 56)
        let collection = DetailCollectionView(frame: .zero, collectionViewLayout: flow)
        view = collection
        super.init()
        // 系统字号变化不一定触发页面布局回调。
        collection.onAppearanceChange = { [weak self] in self?.updateAppearance() }
        view.backgroundColor = .systemBackground
        view.alwaysBounceVertical = true
        view.accessibilityIdentifier = "post-detail-textkit-collection"
        view.delegate = self
        view.register(DetailFloorListCell.self, forCellWithReuseIdentifier: "floor")
        view.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: "notice")
        view.register(DetailReplyPaginationCell.self, forCellWithReuseIdentifier: "reply-pages")
        view.register(DetailEntryHintCell.self, forCellWithReuseIdentifier: "entry")
        view.register(DetailAuthorFilterBannerCell.self, forCellWithReuseIdentifier: "filter")
        view.register(DetailSkeletonListCell.self, forCellWithReuseIdentifier: "skeleton")
        view.register(UICollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: "footer")
        data.supplementaryViewProvider = { [weak page] list, kind, path in
            let footer = list.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "footer", for: path)
            if let container = page?.loadMoreCommentsContainer {
                container.frame = footer.bounds
                container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                footer.addSubview(container)
            }
            return footer
        }
        // 后台期间外观若真的变了，回到前台再补一次重排。
        NotificationCenter.default.addObserver(self, selector: #selector(appWillEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rulingHistoryAvailabilityDidChange),
                                               name: RulingHistoryAvailability.didChangeNotification, object: nil)
        _ = RulingHistoryAvailability.shared
        NotificationCenter.default.addObserver(self, selector: #selector(accountAgeDidChange),
                                               name: RegistrationIndexStore.didChange, object: RegistrationIndexStore.shared)
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 80
    }

    private var appearance: DetailTextAppearance {
        let font = AppTypography.commentBodyFont()
        return .init(width: max(1, view.bounds.width - 2 * PostDetailContentLayout.horizontalInset),
                     pointSize: font.pointSize, scale: view.traitCollection.displayScale, dark: view.traitCollection.userInterfaceStyle == .dark)
    }

    /// 切后台时系统为任务切换器拍浅色和深色快照，外观会来回切一次；此时整页重建会清空高度、回前台后列表跳动。
    var isAppInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }

    func updateAppearance() {
        let next = appearance
        guard view.bounds.width > 0, !isAppInBackground(), previousAppearance != next else { return }
        let layoutUnchanged = previousAppearance?.hasSameLayout(as: next) == true
        let fontChanged = previousAppearance?.pointSize != next.pointSize
        let widthChanged = previousAppearance.map { $0.width != next.width } ?? false
        let anchor = widthChanged && !fontChanged ? visibleReadingAnchor() : nil
        previousAppearance = next
        // 正文视图自行换色。只有影响尺寸的变化才需要重建楼层。
        guard !layoutUnchanged else { return }
        if fontChanged { heights.removeAll() }
        cache.removeAllObjects()
        reload()
        if let anchor {
            flow.invalidateLayout()
            view.layoutIfNeeded()
            guard let frame = flow.layoutAttributesForItem(at: anchor.path)?.frame else { return }
            let minY = -view.adjustedContentInset.top
            let maxY = max(minY, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            view.contentOffset.y = min(maxY, max(minY, frame.minY - anchor.relativeY))
        }
    }

    private func visibleReadingAnchor() -> (path: IndexPath, relativeY: CGFloat)? {
        let top = view.contentOffset.y + view.adjustedContentInset.top
        guard top > 0,
              let cell = view.visibleCells.filter({ $0.frame.maxY > top }).min(by: { $0.frame.minY < $1.frame.minY }),
              let path = view.indexPath(for: cell) else { return nil }
        return (path, cell.frame.minY - view.contentOffset.y)
    }

    @objc private func appWillEnterForeground() {
        DispatchQueue.main.async { [weak self] in
            self?.updateAppearance()
            self?.performDeferredScroll()
            if let timeout = self?.deferredEndPinTimeout {
                self?.scrollToEndUntilSettled(timeout: timeout)
            }
        }
    }

    private func performDeferredScroll() {
        guard let target = deferredScroll, !isAppInBackground() else { return }
        deferredScroll = nil
        guard let path = data.indexPath(for: target.key) else { return }
        scroll(to: path.item, position: target.position)
        view.layoutIfNeeded()
        showPendingHighlight(on: view.cellForItem(at: path))
    }

    /// 登录状态变化后，只重配已显示的楼层来增减管理记录入口；离屏楼层下次绑定时自然更新。
    @objc private func rulingHistoryAvailabilityDidChange() {
        for key in keys { heights[key]?.isSettled = false }
        let visible = view.indexPathsForVisibleItems.compactMap { path in
            view.cellForItem(at: path) is DetailFloorListCell ? data.itemIdentifier(for: path) : nil
        }
        guard !visible.isEmpty else { return }
        var snapshot = data.snapshot()
        snapshot.reconfigureItems(visible)
        data.apply(snapshot, animatingDifferences: false)
    }

    /// 开关会改变主楼作者栏的行数；索引更新和跨天只换文字，不用重配。
    @objc private func accountAgeDidChange() {
        let enabled = RegistrationIndexStore.shared.enabled
        guard showsAccountAge != enabled else { return }
        showsAccountAge = enabled
        refreshHeader()
    }

    func invalidate() {
        heights.removeAll()
        cache.removeAllObjects()
        reload()
    }

    func reload(refresh: Bool = true) {
        guard let page else { return }
        queuedRows.removeAll()
        refreshQueuedBanner = false
        switch page.displayMode {
        // 首次加载：一个主楼骨架加若干回复骨架；-1 表示主楼。
        case .skeleton: rows = (-1..<page.skeletonCommentRowCount).map(PostDetailViewController.DetailRow.skeletonComment)
        case .content, .pageSkeleton: rows = page.detailRows
        }
        var occurrences = [String: Int]()
        keys = rows.map { row in
            switch row {
            case .header: return "post-" + (page.currentHeaderContent?.postID ?? "")
            case .comment(let index):
                let comment = page.comments[index]
                let number = page.loadedCommentPageRanges.first { $0.value.contains(index) }?.key ?? page.currentPage
                return replyKey(comment, page: number, occurrences: &occurrences)
            case .authorFilterBanner: return "filter"
            case .entryHint: return "entry"
            case .replyPagination: return "reply-pages"
            case .postRepliesDivider: return "divider"
            case .skeletonComment(let index): return index < 0 ? "skeleton-header" : "skeleton-\(index)"
            }
        }
        let currentKeys = Set(keys)
        rowsByKey = Dictionary(zip(keys, rows), uniquingKeysWith: { _, latest in latest })
        if let key = pendingAnchorKey, !currentKeys.contains(key) { pendingAnchorKey = nil }
        heights = heights.filter { currentKeys.contains($0.key) }
        disclosures = disclosures.filter { currentKeys.contains($0.key) }
        tabSelections = tabSelections.filter { currentKeys.contains($0.key.floor) }
        // 预估值在一次加载内保持不变，否则视图尺寸变化会挪动已定位的锚点。
        // 带锚点或翻页打开时主楼可能横跨视口顶部，量完缩短会把目标楼层挤出屏幕，仍按小值预估。
        let opensAtTop = page.currentPage == 1 && page.pendingInitialAnchorID == nil && !page.pendingPageJumpScroll
        headerEstimate = opensAtTop ? max(100, view.bounds.height) : 100
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(keys)
        if refresh {
            for key in keys { heights[key]?.isSettled = false }
        }
        let previous = data.snapshot()
        // iOS 16/17 在滚动中缩短列表时，即使关闭动画，批量更新仍可能请求已移除的旧行。
        if snapshot.numberOfItems < previous.numberOfItems {
            data.applySnapshotUsingReloadData(snapshot) { [weak self] in self?.scheduleBatchFetchCheck() }
            return
        }
        if refresh {
            snapshot.reconfigureItems(keys.filter { previous.indexOfItem($0) != nil })
        } else if keys.contains("reply-pages"), previous.indexOfItem("reply-pages") != nil {
            snapshot.reconfigureItems(["reply-pages"])
        }
        data.apply(snapshot, animatingDifferences: false) { [weak self] in self?.scheduleBatchFetchCheck() }
    }

    private func replyKey(_ comment: Comment, page: Int, occurrences: inout [String: Int]) -> String {
        let kind = comment.isHot ? "hot" : "reply"
        let prefix = "\(page)-\(comment.isPinnedCopy ? "pin" : kind)-\(comment.id)"
        let occurrence = occurrences[prefix, default: 0]
        occurrences[prefix] = occurrence + 1
        return "\(prefix)-\(occurrence)"
    }

    func resetPagination() {
        requestedPage = nil
        retryOnNextDrag = false
    }

    func didFinishLoadingMore() {
        retryOnNextDrag = requestedPage != nil && requestedPage == page?.pagination?.nextPage
        scheduleBatchFetchCheck()
    }

    func appendComments(in range: Range<Int>, pageNumber: Int, bannerChanged: Bool) {
        guard let page else { return }
        if range.lowerBound == 0, !range.isEmpty, page.currentHeaderContent != nil, page.authorFilter == nil {
            if !page.showsInlineReplyPagination { queuedRows.append((.postRepliesDivider, "divider")) }
        }
        var occurrences: [String: Int] = [:]
        for index in range {
            let comment = page.comments[index]
            guard page.authorFilter?.matches(comment) != false else { continue }
            let key = replyKey(comment, page: pageNumber, occurrences: &occurrences)
            queuedRows.append((.comment(index), key))
        }
        refreshQueuedBanner = refreshQueuedBanner || bannerChanged
        flushAppendIfPossible()
    }

    // 手指已拉过旧页底时，改变 contentSize 会移动系统回弹的终点。
    private func flushAppendIfPossible() {
        guard !queuedRows.isEmpty || refreshQueuedBanner else { return }
        guard userScrollPhase == .idle || view.contentOffset.y <= bottomOffsetY + 0.5 else { return }
        var snapshot = data.snapshot()
        let addedKeys = queuedRows.map(\.key)
        rows.append(contentsOf: queuedRows.map(\.row))
        keys.append(contentsOf: addedKeys)
        for item in queuedRows { rowsByKey[item.key] = item.row }
        snapshot.appendItems(addedKeys, toSection: 0)
        if snapshot.indexOfItem("reply-pages") != nil { snapshot.reconfigureItems(["reply-pages"]) }
        if refreshQueuedBanner, snapshot.indexOfItem("filter") != nil { snapshot.reconfigureItems(["filter"]) }
        queuedRows.removeAll()
        refreshQueuedBanner = false
        data.apply(snapshot, animatingDifferences: false) { [weak self] in self?.scheduleBatchFetchCheck() }
    }

    func row(forKey key: String, at item: Int) -> PostDetailViewController.DetailRow? {
        if let row = rowsByKey[key] { return row }
        return rows.indices.contains(item) ? rows[item] : nil
    }

    private func cell(in list: UICollectionView, at path: IndexPath, key: String) -> UICollectionViewCell {
        // iOS 16 上 reconfigureItems 可能带着旧 indexPath 回调 cellProvider，必须优先按 key 取行模型。
        guard let page, let row = row(forKey: key, at: path.item) else { preconditionFailure("Missing detail row") }
        var source: DetailFloorSource
        var title: String?
        var requiredLevel: Int?
        let author: String
        let profileURL: URL?
        let badges: [String]
        var isPoster = false
        var isHot = false
        var showsRiskWarning = false
        let time: String?
        var floor: String?
        var signature: String?
        var comment: Comment?
        switch row {
        case .header:
            let header = page.currentHeaderContent!
            source = headerSource ?? .init(html: header.contentHTML, visibleMarkdown: nil)
            title = header.title
            requiredLevel = header.requiredReadingLevel
            author = header.authorName
            profileURL = header.authorProfileURL
            badges = header.authorBadgeTexts
            showsRiskWarning = page.authorRiskWarningPostID == header.postID
            time = header.metadataText.map(PostListCategory.localizingCategories(in:))
            signature = header.signatureHTML
        case .comment(let index):
            let value = page.comments[index]
            comment = value
            source = .init(comment: value)
            author = value.authorName
            profileURL = value.authorProfileURL
            badges = value.authorBadgeTexts
            isPoster = value.isPoster
            isHot = value.isHot
            floor = value.floorText?.trimmingCharacters(in: .whitespacesAndNewlines)
            time = value.createdAtText
            signature = value.signatureHTML
        case .replyPagination:
            let cell = list.dequeueReusableCell(withReuseIdentifier: "reply-pages", for: path) as! DetailReplyPaginationCell
            cell.configure(startPage: page.loadedCommentPageRanges.keys.min() ?? page.currentPage,
                           totalPages: page.totalCommentPages,
                           selectPage: { [weak page] in page?.jumpToCommentPage($0) },
                           openPicker: { [weak page] in page?.presentPagePicker() })
            return cell
        case .entryHint:
            let cell = list.dequeueReusableCell(withReuseIdentifier: "entry", for: path) as! DetailEntryHintCell
            cell.configure(page: page.entryHintPage, afterJump: page.hasJumpedCommentPage, traits: list.traitCollection)
            cell.onOpen = { [weak page] in page?.openFullPostFromEntryHint() }
            return cell
        case .skeletonComment:
            let cell = list.dequeueReusableCell(withReuseIdentifier: "skeleton", for: path) as! DetailSkeletonListCell
            cell.configure(key == "skeleton-header" ? .header : .comment)
            return cell
        case .authorFilterBanner:
            let cell = list.dequeueReusableCell(withReuseIdentifier: "filter", for: path) as! DetailAuthorFilterBannerCell
            cell.configure(text: page.authorFilterBannerText)
            cell.onClear = { [weak page] in page?.toggleAuthorFilter(nil, focusingCommentID: nil) }
            return cell
        default:
            let cell = list.dequeueReusableCell(withReuseIdentifier: "notice", for: path) as! UICollectionViewListCell
            var content = UIListContentConfiguration.cell()
            cell.contentConfiguration = content
            cell.backgroundConfiguration = .clear()
            cell.contentView.backgroundColor = key == "divider" ? .secondarySystemBackground : .systemBackground
            return cell
        }
        let cell = list.dequeueReusableCell(withReuseIdentifier: "floor", for: path) as! DetailFloorListCell
        generation += 1
        let indent = comment.map { AuthorDisplayPolicy.isDisplayable($0.authorName) } == true
            ? PostDetailContentLayout.avatarSize + PostDetailContentLayout.avatarSpacing : 0
        let traits = appearance
        let floorAppearance = DetailTextAppearance(width: max(1, traits.width - indent), pointSize: traits.pointSize, scale: traits.scale, dark: traits.dark)
        let request = DetailFloorRequest(id: key, version: generation, source: source, appearance: floorAppearance, baseURL: page.baseURL)
        cell.bind(request)
        cell.body.renderer = renderer
        cell.body.isLayoutMarginsRelativeArrangement = true
        cell.textIndent = indent
        cell.body.directionalLayoutMargins = .init(top: 0, leading: indent, bottom: 0, trailing: 0)
        // 先配置分支入口按钮，确保 configureHeader 里的 wrapBadges 准确留出按钮宽度，且不在滚屏时同步解析 Markdown。
        if let comment, let floorNum = CommentReplyRelationParser.floorNumber(for: comment), floorNum > 0 {
            cell.configureThreadEntry(floor: floorNum) { [weak page] in
                page?.presenter.didTapThreadedReplies(for: comment)
            }
        } else {
            cell.configureThreadEntry(floor: nil, perform: nil)
        }
        cell.configureRulingEntry(perform: RulingHistoryEntry.action(
            authorName: author, profileURL: profileURL,
            avatarURL: comment.map(\.avatarURL) ?? page.currentHeaderContent?.avatarURL, badges: badges, from: page
        ) { [weak page] in page?.handleContentLinkTap($0) })
        cell.configureHeader(title: title, requiredLevel: requiredLevel, name: author, isPoster: isPoster, badges: badges, time: time,
                             floor: floor, ageProfileURL: profileURL, isHot: isHot, isPinnedCopy: comment?.isPinnedCopy == true, showsRiskWarning: showsRiskWarning)
        let sourceFloor = comment.flatMap(CommentReplyRelationParser.floorNumber(for:)) ?? 0
        cell.body.onLink = { [weak page] in page?.handleContentLinkTap($0, floor: sourceFloor) }
        cell.body.onSignatureLinks = { [weak page] in page?.handleSignatureLinkCandidatesTap($0) }
        cell.body.onPhotos = { [weak page] in page?.presentPhotoBrowser(imageURLs: $0, initialIndex: $1) }
        cell.body.imageSize = { [weak page] in page?.cachedDetailImageSize(for: $0) }
        cell.body.onImageSize = { [weak page] in page?.cacheDetailImageSize($1, for: $0) }
        cell.body.viewport = list
        let scheduleMeasurement = { [weak self, weak cell] in
            DispatchQueue.main.async { [weak self, weak cell] in
                guard let self, let cell, cell.request == request else { return }
                self.updateHeight(cell, key: key)
            }
        }
        let disclosureState = disclosures[key] ?? DetailBlockStack.DisclosureState()
        disclosures[key] = disclosureState
        cell.body.disclosureState = disclosureState
        cell.body.onSizeChange = { [weak self, weak cell] in
            guard cell?.request == request else { return }
            self?.heights[key]?.isSettled = false
            scheduleMeasurement()
        }
        cell.body.savedTab = { [weak self] in self?.tabSelections[.init(floor: key, ordinal: $0)] ?? 0 }
        cell.body.onTabSelected = { [weak self] in self?.tabSelections[.init(floor: key, ordinal: $0)] = $1 }
        cell.didInstall = scheduleMeasurement
        cell.body.onStickerSizeChange = { [weak self, weak cell] in
            guard let self, cell?.request == request else { return }
            self.cache.removeObject(forKey: key as NSString)
            // GIF 命中内存缓存时，UIKit 可能还在预取这个单元格；返回单元格后才能重配楼层。
            DispatchQueue.main.async { [weak self, weak cell] in
                guard cell?.request == request else { return }
                self?.refresh(key)
            }
        }
        if let comment {
            cell.configureAuthor(name: comment.authorName, avatarURL: comment.avatarURL, profileURL: comment.authorProfileURL) { [weak page] in page?.openUserInfo(profileURL: $0) }
        } else if let header = page.currentHeaderContent {
            cell.configureAuthor(name: header.authorName, avatarURL: header.avatarURL, profileURL: header.authorProfileURL) { [weak page] in page?.openUserInfo(profileURL: $0) }
            if page.entryHintPage > 1, source.html.isEmpty, source.visibleMarkdown == nil, signature == nil {
                cell.floorActions = floorActions(page: page, cell: cell, comment: nil)
                cell.installPageSummary(request, hasAvatar: header.avatarURL != nil)
                return cell
            }
        }
        configureFloorActions(page: page, cell: cell, comment: comment)
        if let cached = cache.object(forKey: key as NSString), cached.source == source, cached.appearance.hasSameLayout(as: request.appearance) {
            cell.receiver.install(request, .native(cached.blocks))
        } else {
            cell.onNative = { [weak self] blocks in
                self?.cache.setObject(CachedText(request, blocks), forKey: key as NSString, cost: Self.bitmapCost(blocks))
            }
            cell.renderTask = cell.body.renderer.start(request, deliver: cell.receiver.install)
        }
        if PostSignatureDisplaySettings.shared.showsSignatures, let signature, !signature.isEmpty {
            let font = AppTypography.signatureFont()
            cell.loadSignature(signature, pointSize: font.pointSize, for: request)
        }
        return cell
    }

    private func configureFloorActions(page: PostDetailViewController, cell: DetailFloorListCell, comment: Comment?) {
        cell.floorActions = floorActions(page: page, cell: cell, comment: comment)
        guard !cell.body.isHidden else { return } // 从后续页进入时，主楼摘要只有菜单。
        cell.compactCounts = comment == nil
        cell.replaceActions {
            if let comment {
                cell.addVotes(like: comment.likeCount, chicken: comment.chickenLegCount, oppose: comment.opposeCount,
                              liked: comment.isLikeClicked, rewarded: comment.isChickenLegClicked, opposed: comment.isOpposeClicked,
                              isOwn: comment.isOwnComment,
                              onLike: { [weak page] in page?.handleCommentLikeTap(comment) },
                              onChicken: { [weak page] in page?.handleCommentChickenLegTap(comment) },
                              onOppose: { [weak page] in page?.handleCommentOpposeTap(comment) })
                // 回复、引用常驻底栏，本人楼层另有编辑。
                let floor = comment.anchorID
                cell.addAction("reply", symbol: "arrowshape.turn.up.left", label: "reply-comment") { [weak page] in page?.handleReply(to: comment) }
                cell.addAction("quote", symbol: "quote.bubble", label: "quote-comment",
                               identifier: floor.map { "post-detail-quote-comment-\($0)-\(comment.id)" }) { [weak page] in page?.handleQuote(comment) }
                if comment.isOwnComment {
                    cell.addAction("edit", symbol: "square.and.pencil", label: "edit-comment",
                                   identifier: floor.map { "post-detail-edit-comment-\($0)-\(comment.id)" }) { [weak page] in page?.presenter.didTapEditComment(comment) }
                }
            } else if let header = page.currentHeaderContent {
                if headerHasReactions(header) {
                    cell.addVotes(like: header.likeCount, chicken: header.chickenLegCount, oppose: header.opposeCount,
                                  liked: header.isLikeClicked, rewarded: header.isChickenLegClicked, opposed: header.isOpposeClicked,
                                  isOwn: header.isOwnPost,
                                  onLike: { [weak page] in page?.handlePostLikeTap(header) },
                                  onChicken: { [weak page] in page?.handlePostChickenLegTap(header) },
                                  onOppose: { [weak page] in page?.handlePostOpposeTap(header) })
                    cell.addAction("favorite", symbol: header.isFavoriteCollected ? "star.fill" : "star", count: header.favoriteCount,
                                   selected: header.isFavoriteCollected, enabled: !header.isFavoriteSubmitting,
                                   identifier: "post-detail-favorite") { [weak page] in page?.handleFavoriteTap() }
                }
                if page.showsReplyEntry {
                    cell.addAction("reply", symbol: "arrowshape.turn.up.left", label: "reply-post") { [weak page] in page?.handleReply(toPostHeader: header) }
                    cell.addAction("comment", symbol: "text.bubble") { [weak page] in page?.presentCommentEditor() }
                }
                if header.isOwnPost {
                    cell.addAction("edit", symbol: "square.and.pencil", label: "edit-post") { [weak page] in page?.presenter.didTapEditPost() }
                }
            }
        }
    }

    private static func bitmapCost(_ blocks: [DetailLayoutBlock]) -> Int {
        blocks.reduce(0) { cost, block in
            switch block {
            case .text(let text):
                let bytes = text.tiles.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
                return cost + bytes * (text.alternatePalette == nil ? 1 : 2)
            case .quote(let nested, _), .tabs(_, _, let nested): return cost + bitmapCost(nested)
            case .widget: return cost
            }
        }
    }

    func refresh(commentID: String) {
        guard let page else { return }
        let affected = zip(rows, keys).compactMap { row, key -> String? in
            guard case .comment(let index) = row, page.comments[index].id == commentID else { return nil }
            return key
        }
        refresh(affected)
    }

    private func refresh(_ affected: [String]) {
        guard !affected.isEmpty else { return }
        for key in affected { heights[key]?.isSettled = false }
        var snapshot = data.snapshot()
        snapshot.reconfigureItems(affected)
        data.apply(snapshot, animatingDifferences: false)
    }

    func refreshReactions(commentID: String? = nil) {
        guard let page else { return }
        for (row, key) in zip(rows, keys) {
            let comment: Comment?
            switch row {
            case .header where commentID == nil: comment = nil
            case .comment(let index) where page.comments[index].id == commentID: comment = page.comments[index]
            default: continue
            }
            // 离屏楼层下次绑定时从模型读最新状态，已绑定的楼层只更新底栏和菜单。
            guard let path = data.indexPath(for: key), let cell = view.cellForItem(at: path) as? DetailFloorListCell,
                  cell.request?.id == key else { continue }
            configureFloorActions(page: page, cell: cell, comment: comment)
        }
    }

    func refreshReplyActions() {
        guard let page else { return }
        for path in view.indexPathsForVisibleItems {
            guard rows.indices.contains(path.item), case .comment(let index) = rows[path.item],
                  page.comments.indices.contains(index), let cell = view.cellForItem(at: path) as? DetailFloorListCell,
                  cell.request?.id == keys[path.item] else { continue }
            configureFloorActions(page: page, cell: cell, comment: page.comments[index])
        }
    }

    func refreshHeader() {
        guard let key = keys.first(where: { $0.hasPrefix("post-") }) else { return }
        refresh(key)
    }

    private func refresh(_ key: String) {
        guard data.indexPath(for: key) != nil else { return }
        refresh([key])
    }

    private func updateHeight(_ cell: DetailFloorListCell, key: String) {
        guard let index = data.indexPath(for: key), view.bounds.width > 0 else { return }
        let width = appearance.width
        guard cell.request?.appearance.width == max(1, width - cell.textIndent) else { return }
        if let cached = heights[key], cached.isSettled, cached.latest.width == width { return }
        let height = cell.measuredHeight(width: view.bounds.width)
        #if DEBUG
        onMeasureFloor?(key)
        #endif
        // 已量过的楼层在复用时先收到正文、后收到签名；不能用半成品缩短列表。
        let estimate = heights[key]?.estimate(at: width)
        if let estimate, !cell.isSettled, height < estimate { return }
        let old = estimate ?? estimatedHeight(for: key)
        heights[key, default: FloorHeights(latest: (width, height))].record(width: width, height: height, settled: cell.canReuseHeight)
        guard abs(old - height) >= 0.5 else { return }
        let context = UICollectionViewFlowLayoutInvalidationContext()
        context.invalidateFlowLayoutDelegateMetrics = true
        context.contentOffsetAdjustment.y = heightOffsetAdjustment(for: cell, at: index, heightChange: height - old)
        flow.invalidateLayout(with: context)
    }

    private var bottomOffsetY: CGFloat {
        max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
    }

    func heightOffsetAdjustment(for cell: DetailFloorListCell, at index: IndexPath, heightChange: CGFloat) -> CGFloat {
        // 到底松手后由系统决定回弹落点，上方楼层回写高度时再推一次会让减速无法结束。
        if userScrollPhase == .decelerating && view.contentOffset.y >= bottomOffsetY { return 0 }
        let visibleTop = view.contentOffset.y + view.adjustedContentInset.top
        // 布局失效期间 flow 可能返回零尺寸。仅补偿确实位于视口上方、已经显示过的楼层。
        guard visibleTop > 0, view.indexPath(for: cell) == index,
              cell.frame.height > 0, cell.frame.maxY <= visibleTop else { return 0 }
        return heightChange
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let key = data.itemIdentifier(for: indexPath) ?? (keys.indices.contains(indexPath.item) ? keys[indexPath.item] : "")
        if key.hasPrefix("skeleton") {
            let height = DetailSkeletonListCell.height(for: key == "skeleton-header" ? .header : .comment)
            return CGSize(width: max(1, collectionView.bounds.width), height: height)
        }
        if key == "entry", let page {
            let width = max(1, collectionView.bounds.width)
            sizingEntryHint.configure(page: page.entryHintPage, afterJump: page.hasJumpedCommentPage, traits: collectionView.traitCollection)
            return CGSize(width: width, height: sizingEntryHint.height(for: width))
        }
        if key == "reply-pages" {
            return CGSize(width: collectionView.bounds.width, height: DetailReplyPaginationCell.height(for: collectionView.traitCollection))
        }
        if key == "filter", let page {
            let width = max(1, collectionView.bounds.width)
            sizingFilterBanner.configure(text: page.authorFilterBannerText)
            return CGSize(width: width, height: sizingFilterBanner.height(for: width))
        }
        return CGSize(width: max(1, collectionView.bounds.width), height: heights[key]?.estimate(at: previousAppearance?.width ?? appearance.width) ?? estimatedHeight(for: key))
    }

    private func estimatedHeight(for key: String) -> CGFloat {
        if key == "divider" { return 8 }
        // 主楼量出高度前按一屏预估：首帧只建主楼，避免一次建出随后被挤出屏幕的整屏回复。
        if key.hasPrefix("post-") { return headerEstimate }
        return 100
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? DetailFloorListCell)?.refreshPlayback()
        showPendingHighlight(on: cell)
        if indexPath.item == 0 { scheduleBatchFetchCheck() }
    }

    func scheduleBatchFetchCheck() {
        guard !batchCheckScheduled, let next = page?.pagination?.nextPage, next != requestedPage else { return }
        batchCheckScheduled = true
        // 等这一轮布局和 presenter 的页码更新完成，再根据最新剩余距离发请求。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.batchCheckScheduled = false
            self.requestNextPageIfNeeded()
        }
    }

    private func requestNextPageIfNeeded(at offsetY: CGFloat? = nil) {
        // 跳页、刷新和筛选自动补页期间，旧列表的滚动回调不能抢占下一次请求。
        // 自动补页只在排队时拦截：请求中已有加载指示器；请求失败后连续计数不会清零，按计数拦会让滚动再也翻不了页。
        guard let page, !page.pendingPageJumpScroll, !page.loadingIndicator.isAnimating,
              !page.loadMoreCommentsIndicator.isAnimating, page.authorFilterAutoLoadWorkItem == nil,
              page.displayMode == .content, let next = page.pagination?.nextPage,
              next > page.currentPage, requestedPage != next, queuedRows.isEmpty,
              view.window != nil, view.contentSize.height > 0 else { return }
        var bounds = view.bounds
        if let offsetY { bounds.origin.y = offsetY }
        let viewport = bounds.inset(by: view.adjustedContentInset)
        guard viewport.height > 0, view.contentSize.height - viewport.maxY <= page.leadingScreensForBatching * viewport.height else { return }
        requestedPage = next
        retryOnNextDrag = false
        if !page.presenter.didApproachCommentEnd() { requestedPage = nil }
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? DetailFloorListCell)?.refreshPlayback()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !queuedRows.isEmpty || refreshQueuedBanner {
            DispatchQueue.main.async { [weak self] in self?.flushAppendIfPossible() }
        }
        if scrollView.contentOffset.y > lastOffsetY { scheduleBatchFetchCheck() }
        lastOffsetY = scrollView.contentOffset.y
        page?.scrollViewDidScroll(scrollView)
        for case let floor as DetailFloorListCell in view.visibleCells { floor.refreshPlayback() }
    }
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let targetY = targetContentOffset.pointee.y
        guard velocity.y > 0, targetY > scrollView.contentOffset.y else { return }
        // 快速上滑时按系统预计的停靠位置提前加载，保留系统给出的惯性落点。
        requestNextPageIfNeeded(at: targetY)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if decelerate { userScrollPhase = .decelerating } else { finishUserScroll() }
        page?.scrollViewDidEndDragging(scrollView, willDecelerate: decelerate)
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        finishUserScroll()
        page?.scrollViewDidEndDecelerating(scrollView)
    }

    private func finishUserScroll() {
        userScrollPhase = .idle
        flushAppendIfPossible()
    }
}

extension PostDetailCollectionList {
    /// 首次从骨架切到内容前调用：用骨架快照盖住列表，等首屏楼层装好正文、签名且高度稳定后再揭开，
    /// 最长等待 timeout，避免露出空楼层和预估高度后再跳动。
    func coverUntilSettled(timeout: TimeInterval) {
        guard revealCover == nil, let superview = view.superview, view.window != nil,
              let cover = view.snapshotView(afterScreenUpdates: false) ?? view.snapshotView(afterScreenUpdates: true) else {
            AppLog.debug(.postDetail, "首屏遮盖跳过: superview=\(view.superview != nil) window=\(view.window != nil)")
            return
        }
        cover.frame = view.frame
        cover.accessibilityIdentifier = "post-detail-reveal-cover"
        superview.insertSubview(cover, aboveSubview: view)
        revealCover = cover
        revealDeadline = CACurrentMediaTime() + timeout
        settledChecks = 0
        DispatchQueue.main.async { [weak self] in self?.checkReveal() }
    }

    private func checkReveal() {
        guard let cover = revealCover else { return }
        view.layoutIfNeeded()
        // 正文和签名异步撑高前面的楼层；首屏揭开前按实际高度校准深链的目标位置。
        if let key = pendingAnchorKey, let path = data.indexPath(for: key) {
            scroll(to: path.item, position: .top)
            view.layoutIfNeeded()
        }
        let floors = view.visibleCells.compactMap { $0 as? DetailFloorListCell }
        // 高度回写在装入后的下一轮主队列执行，连续两次检查都稳定才算排好。
        settledChecks = !floors.isEmpty && floors.allSatisfy(\.isSettled) ? settledChecks + 1 : 0
        guard settledChecks >= 2 || CACurrentMediaTime() >= revealDeadline else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.checkReveal() }
            return
        }
        revealCover = nil
        if let key = pendingAnchorKey, let path = data.indexPath(for: key) {
            showPendingHighlight(on: view.cellForItem(at: path))
        }
        UIView.animate(withDuration: 0.15, animations: { cover.alpha = 0 }, completion: { _ in cover.removeFromSuperview() })
    }
}

private extension PostDetailCollectionList {
    func headerHasReactions(_ header: PostDetailHeaderContent) -> Bool {
        header.isLikeClicked || header.isFavoriteCollected ||
            [header.likeCount, header.chickenLegCount, header.opposeCount, header.favoriteCount].contains { $0 != nil }
    }

    internal func floorActions(page: PostDetailViewController, cell: DetailFloorListCell, comment: Comment?) -> [DetailFloorListCell.FloorAction] {
        let binding = cell.request
        var actions: [DetailFloorListCell.FloorAction] = []
        func add(_ key: String, _ image: UIImage?, _ perform: @escaping (PostDetailViewController) -> Void) {
            actions.append(.init(title: DetailListStrings.text(key), image: image) { [weak page, weak cell] in
                guard let page, let cell, cell.request == binding else { return false }
                perform(page)
                return true
            })
        }
        let filterIcon = UIImage(systemName: "person.crop.circle")
        let editIcon = UIImage(systemName: "square.and.pencil")
        add("copy", UIImage(systemName: "doc.on.doc")) { [weak cell] page in
            // 正文排好前用网页内容兜底，复制后提示，没有内容时直接说明。
            func fallback() -> String? {
                comment.map { CommentCopyTextFormatter.plainText(for: $0, baseURL: page.baseURL) }
                    ?? page.currentHeaderContent.map { CommentCopyTextFormatter.plainText(for: $0, baseURL: page.baseURL) }
            }
            guard let text = cell?.copyText ?? fallback(), !text.isEmpty else {
                page.showToast(message: DetailListStrings.text("nothing-to-copy"))
                return
            }
            page.present(CommentCopySheetViewController(text: text, pasteboardStringWriter: { [weak page] copied in
                page?.pasteboardStringWriter(copied)
                page?.showToast(message: DetailListStrings.text("copied"))
            }), animated: true)
        }
        // 菜单：复制、查看相关对话（有明确正整数楼层的评论）、投放鸡腿（非本人）、只看 TA（作者可展示时）、编辑。引用在底栏。
        if let comment {
            if let floor = CommentReplyRelationParser.floorNumber(for: comment), floor > 0 {
                if comment.isPinnedCopy {
                    add("original-floor", UIImage(systemName: "arrow.turn.down.right")) {
                        $0.revealOriginalFloor(floor)
                    }
                }
                if let ids = page.ownerPinnedCommentIDs, comment.pinTargetID != nil {
                    let pinned = ids.contains(comment.id)
                    add(pinned ? "unpin" : "pin", UIImage(systemName: pinned ? "pin.slash" : "pin")) { page in
                        page.actionConfirmationPresenter(page, pinned ? .unpinComment : .pinComment) { [weak page] in
                            Task { @MainActor in
                                guard let page, await page.presenter.confirmCommentPin(comment, pinned: !pinned) else { return }
                                page.reloadAfterCommentPin()
                            }
                        }
                    }
                }
                add("thread-replies", UIImage(systemName: "arrow.turn.down.right")) {
                    $0.presenter.didTapThreadedReplies(for: comment)
                }
            }
            if !comment.isOwnComment { add("chicken", UIImage(named: "ChickenLeg")) { $0.handleCommentChickenLegTap(comment) } }
            if AuthorDisplayPolicy.isDisplayable(comment.authorName) {
                add(page.authorFilter == nil ? "author-them" : "all", filterIcon) { $0.toggleAuthorFilter(.author(of: comment), focusingCommentID: comment.id) }
            }
            if comment.isOwnComment { add("edit", editIcon) { $0.presenter.didTapEditComment(comment) } }
        } else if let header = page.currentHeaderContent {
            if !headerHasReactions(header), !header.isOwnPost, page.showsReplyEntry {
                add("chicken", UIImage(named: "ChickenLeg")) { $0.handlePostChickenLegTap(header) }
            }
            add(page.authorFilter == nil ? "author-poster" : "all", filterIcon) { $0.toggleAuthorFilter(.poster(of: header), focusingCommentID: nil) }
            if header.isOwnPost { add("edit", editIcon) { $0.presenter.didTapEditPost() } }
        }
        return actions
    }
}

extension PostDetailCollectionList {
    /// 当前位置离列表底部还有多远（点）。
    var distanceToEnd: CGFloat {
        let inset = view.adjustedContentInset
        let endY = max(-inset.top, view.contentSize.height - view.bounds.height + inset.bottom)
        return max(0, endY - view.contentOffset.y)
    }

    /// 滚到列表最底部，并在楼层正文、签名、图片异步撑高期间持续贴底，
    /// 直到可见楼层高度连续稳定、超时或用户开始拖动。
    func scrollToEndUntilSettled(timeout: TimeInterval) {
        cancelEndPin()
        if isAppInBackground() {
            deferredEndPinTimeout = timeout
            return
        }
        endPinDeadline = CACurrentMediaTime() + timeout
        pinToEnd(generation: endPinGeneration)
    }

    /// 其他滚动目标（锚点、跳页、用户拖动）接管时停止贴底。
    func cancelEndPin() {
        endPinGeneration += 1
        endPinDeadline = nil
        endPinSettledChecks = 0
        deferredEndPinTimeout = nil
    }

    private func pinToEnd(generation: Int) {
        guard generation == endPinGeneration, let deadline = endPinDeadline else { return }
        if isAppInBackground() {
            let remaining = max(0.5, deadline - CACurrentMediaTime())
            cancelEndPin()
            deferredEndPinTimeout = remaining
            return
        }
        view.layoutIfNeeded()
        let distance = distanceToEnd
        if distance > 0.5 {
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: view.contentOffset.y + distance), animated: false)
            view.layoutIfNeeded()
        }
        // 刚滚动过的这一帧，新露出的楼层高度还在排队回写，不计入稳定；图片尺寸回填完才算排好。
        let floors = view.visibleCells.compactMap { $0 as? DetailFloorListCell }
        let settled = distance <= 0.5 && !floors.isEmpty && floors.allSatisfy(\.canReuseHeight)
        endPinSettledChecks = settled ? endPinSettledChecks + 1 : 0
        guard endPinSettledChecks >= 2 || CACurrentMediaTime() >= deadline else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.pinToEnd(generation: generation) }
            return
        }
        endPinDeadline = nil
    }

    func scrollToAnchor(at row: Int) {
        if !keys.indices.contains(row) { finishUserScroll() }
        guard keys.indices.contains(row) else { return }
        highlightedFloor?.clearAnchorHighlight()
        cancelEndPin()
        pendingAnchorKey = keys[row]
        scroll(to: row, position: .top)
        view.layoutIfNeeded()
        showPendingHighlight(on: view.cellForItem(at: IndexPath(item: row, section: 0)))
    }

    private func showPendingHighlight(on cell: UICollectionViewCell?) {
        guard let key = pendingAnchorKey, revealCover == nil,
              let floor = cell as? DetailFloorListCell, floor.request?.id == key else { return }
        pendingAnchorKey = nil
        highlightedFloor = floor
        floor.flashAnchorHighlight()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingAnchorKey = nil
        cancelEndPin()
        deferredScroll = nil
        userScrollPhase = .dragging
        if retryOnNextDrag { resetPagination() }
    }

    func scroll(to row: Int, position: UICollectionView.ScrollPosition) {
        guard keys.indices.contains(row) else { return }
        cancelEndPin()
        let key = keys[row]
        if isAppInBackground() {
            deferredScroll = (key, position)
            return
        }
        deferredScroll = nil
        view.layoutIfNeeded()
        guard let path = data.indexPath(for: key),
              path.section < view.numberOfSections,
              path.item < view.numberOfItems(inSection: path.section) else { return }
        view.scrollToItem(at: path, at: position, animated: false)
    }
}

/// 楼层底栏按钮是 UIControl，系统默认不让列表接管已交给按钮的触摸。这里让按住按钮再拖动仍能滚动列表。
private final class DetailCollectionView: UICollectionView {
    var onAppearanceChange: (() -> Void)?

    override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
        super.init(frame: frame, collectionViewLayout: layout)
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _: UITraitCollection) in
                view.onAppearanceChange?()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(iOS, introduced: 2.0, deprecated: 17.0)
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            onAppearanceChange?()
        }
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }
}
