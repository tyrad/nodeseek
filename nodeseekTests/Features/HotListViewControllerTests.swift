//
//  HotListViewControllerTests.swift
//  nodeseekTests
//

import Foundation
import Testing
import UIKit
@testable import nodeseek

private final class HotListFakeLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URL] = []
    private var _fails = false

    var requests: [URL] { lock.withLock { _requests } }
    func setFails(_ fails: Bool) { lock.withLock { _fails = fails } }

    func load(_ url: URL) throws -> Data {
        let fails = lock.withLock { () -> Bool in
            _requests.append(url)
            return _fails
        }
        if fails { throw URLError(.notConnectedToInternet) }
        let json = """
        {"updated_at": 1795508253, "posts": [
          {"post": {"id": 11, "title": "第一名", "author": "alice", "author_id": 5, "views": 10, "comments": 2, "category": "daily", "post_timestamp": 1795508000}, "score": 99.5},
          {"post": {"id": 12, "title": "第二名", "author": "bob", "author_id": 6, "views": 8, "comments": 1, "category": "trade"}, "score": 50}
        ]}
        """
        return Data(json.utf8)
    }
}

private final class HotListFakeVisitedStore: VisitedPostStoreProtocol {
    private(set) var visitedIDs: Set<String>
    private(set) var markedPosts: [PostSummary] = []

    init(visitedIDs: Set<String> = []) {
        self.visitedIDs = visitedIDs
    }

    func isVisited(postID: String) -> Bool { visitedIDs.contains(postID) }
    func markVisited(post: PostSummary, visitedAt: Date) {
        visitedIDs.insert(post.id)
        markedPosts.append(post)
    }
    func recentRecords(limit: Int) -> [VisitedPostRecord] { [] }
    func recentRecords(offset: Int, limit: Int) -> [VisitedPostRecord] { [] }
    func clearAll() { visitedIDs.removeAll() }
}

@MainActor
struct HotListViewControllerTests {
    private func makeSettings() -> HotListSourceSettings {
        HotListSourceSettings(userDefaults: UserDefaults(suiteName: "HotListViewControllerTests.\(UUID().uuidString)")!)
    }

    /// 页面在显示时才请求，需挂到窗口上触发生命周期。
    private func makeViewController(
        _ loader: HotListFakeLoader,
        settings: HotListSourceSettings? = nil,
        visitedStore: HotListFakeVisitedStore? = nil
    ) throws -> (HotListViewController, UIWindow) {
        let settings = settings ?? makeSettings()
        let repository = HotListRepository(settings: settings, loader: { try loader.load($0) })
        let viewController = HotListViewController(
            repository: repository,
            settings: settings,
            visitedStore: visitedStore ?? HotListFakeVisitedStore()
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: viewController)
        window.makeKeyAndVisible()
        viewController.view.layoutIfNeeded()
        return (viewController, window)
    }

    private func table(_ viewController: HotListViewController, _ kind: HotListKind) -> UITableView? {
        viewController.page(for: kind)?.viewIfLoaded == nil ? nil : viewController.page(for: kind)?.tableView
    }

    @Test func tabsLiveInNavigationBarAndRealtimeLoadsFirst() async throws {
        let loader = HotListFakeLoader()
        let (viewController, window) = try makeViewController(loader)
        var selected: PostSummary?
        viewController.onSelectPost = { selected = $0 }

        // 首次加载先显示骨架屏
        let loading = try #require(table(viewController, .realtime)?.backgroundView as? HotListSkeletonView)
        #expect(loading.accessibilityIdentifier == "hot-list-loading")
        #expect(loading.accessibilityLabel == HotListL10n.text("正在加载…"))

        let titleView = try #require(viewController.navigationItem.titleView)
        #expect(titleView.hotListFirstView(accessibilityIdentifier: "hot-list-tab-realtime") != nil)
        #expect(titleView.hotListFirstView(accessibilityIdentifier: "hot-list-tab-weekly") != nil)
        #expect(viewController.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "hot-list-settings-button")

        try await waitUntil { table(viewController, .realtime)?.numberOfRows(inSection: 0) == 2 }
        #expect(table(viewController, .realtime)?.backgroundView == nil)
        #expect(loading.window == nil)
        // 其他榜单还没显示，不应提前请求
        #expect(loader.requests == [HotListKind.realtime.defaultURL])

        let page = try #require(viewController.page(for: .realtime))
        page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        #expect(selected?.id == "12")
        #expect(selected?.url.absoluteString == "https://www.nodeseek.com/post-12-1")
        withExtendedLifetime(window) {}
    }

    @Test func skeletonKeepsRowsAlignedAndSeparatorsStaticAfterResizing() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let view = HotListSkeletonView(frame: CGRect(x: 0, y: 0, width: 402, height: 720))
        window.addSubview(view)
        let content = try #require(view.subviews.first)
        let separators = try #require(view.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        for width: CGFloat in [402, 320, 640] {
            view.frame.size.width = width
            view.layoutIfNeeded()
            let rows = try #require(content.layer.sublayers as? [CAShapeLayer])
            #expect(rows.count == 10)
            #expect(rows.first?.frame == CGRect(x: 0, y: 0, width: width, height: 72))
            #expect(rows.last?.frame.maxY == 720)
            #expect(separators.path?.boundingBoxOfPath.width == width - 48)
            #expect(separators.animationKeys()?.isEmpty != false)
            #expect((content.layer.animationKeys()?.count ?? 0) == (UIAccessibility.isReduceMotionEnabled ? 0 : 1))
        }
        view.isHidden = true
        #expect(content.layer.animationKeys()?.isEmpty != false)
    }

    @Test func tappingTabShowsSeparateListForThatKind() async throws {
        let loader = HotListFakeLoader()
        let (viewController, window) = try makeViewController(loader)
        try await waitUntil { table(viewController, .realtime)?.numberOfRows(inSection: 0) == 2 }

        let weeklyTab = try #require(viewController.navigationItem.titleView?.hotListFirstView(accessibilityIdentifier: "hot-list-tab-weekly") as? UIButton)
        weeklyTab.sendActions(for: .touchUpInside)

        try await waitUntil { table(viewController, .weekly)?.numberOfRows(inSection: 0) == 2 }
        #expect(viewController.selectedKind == .weekly)
        #expect(loader.requests.last == HotListKind.weekly.defaultURL)
        #expect(table(viewController, .weekly) !== table(viewController, .realtime))
        withExtendedLifetime(window) {}
    }

    private func tap(_ kind: HotListKind, in controller: HotListViewController) throws {
        let tabs = try #require(controller.navigationItem.titleView)
        let button = try #require(tabs.hotListFirstView(accessibilityIdentifier: "hot-list-tab-\(kind.rawValue)") as? UIButton)
        button.sendActions(for: .touchUpInside)
        #expect(controller.selectedKind == kind)
        #expect(button.accessibilityTraits.contains(.selected))
    }

    private func checkSettledPage(_ kind: HotListKind, in controller: HotListViewController) async throws {
        let pager = try #require(controller.children.first?.children.first as? UIPageViewController)
        try await waitUntil { !controller.isTransitioning }
        #expect(controller.selectedKind == kind)
        #expect(pager.viewControllers?.first === controller.page(for: kind))
        let scroll = try #require(pager.view.subviews.compactMap { $0 as? UIScrollView }.first)
        #expect(scroll.panGestureRecognizer.isEnabled)
        if #available(iOS 17.4, *) {
            #expect(!scroll.isScrollAnimating)
        }
    }

    @Test func rapidTabTapsImmediatelyHighlightAndFinishOnLastPage() async throws {
        let (controller, window) = try makeViewController(HotListFakeLoader())
        defer { window.isHidden = true }
        let sequence: [HotListKind] = [.daily, .realtime, .daily, .weekly, .realtime, .weekly, .daily, .realtime, .weekly]
        // 连续跑两轮，第二轮从上一轮停留的周榜反向切回日榜。
        for interval: UInt64 in [100, 60, 30, 100, 60, 30] {
            for kind in sequence {
                try tap(kind, in: controller)
                try await Task.sleep(nanoseconds: interval * 1_000_000)
            }
            try await checkSettledPage(.weekly, in: controller)
        }
    }

    @Test func reversingBetweenFirstAndLastTabWaitsForScrollingToStop() async throws {
        let (controller, window) = try makeViewController(HotListFakeLoader())
        defer { window.isHidden = true }
        let pager = try #require(controller.children.first?.children.first as? UIPageViewController)
        let scroll = try #require(pager.view.subviews.compactMap { $0 as? UIScrollView }.first)
        for interval: UInt64 in [100, 60, 30, 100] {
            for index in 0..<9 {
                try tap(index.isMultiple(of: 2) ? .weekly : .realtime, in: controller)
                try await Task.sleep(nanoseconds: interval * 1_000_000)
                if #available(iOS 17.4, *), scroll.isScrollAnimating {
                    #expect(controller.isTransitioning)
                    #expect(!scroll.panGestureRecognizer.isEnabled)
                }
            }
            try await checkSettledPage(.weekly, in: controller)
        }
    }

    @Test func leavingDuringPageAnimationRestoresLastSelectionAndPagingOnReturn() async throws {
        let (controller, window) = try makeViewController(HotListFakeLoader())
        defer { window.isHidden = true }
        let nav = try #require(controller.navigationController)
        try tap(.weekly, in: controller)
        try tap(.daily, in: controller)
        nav.pushViewController(UIViewController(), animated: false)
        try await waitUntil { controller.view.window == nil }
        try await checkSettledPage(.daily, in: controller)
        nav.popViewController(animated: false)
        try await waitUntil { controller.view.window != nil }
        try tap(.realtime, in: controller)
        try await checkSettledPage(.realtime, in: controller)
    }

    @Test func reversingTapsOnlyResumeTheLastRequest() async throws {
        let loader = HotListFakeLoader()
        let (controller, window) = try makeViewController(loader)
        defer { window.isHidden = true }
        try await waitUntil { table(controller, .realtime)?.numberOfRows(inSection: 0) == 2 }
        try tap(.weekly, in: controller)
        if #available(iOS 17.4, *), !UIAccessibility.isReduceMotionEnabled {
            #expect(controller.isTransitioning)
        }
        try tap(.daily, in: controller)
        try tap(.weekly, in: controller)
        try tap(.realtime, in: controller)
        try await checkSettledPage(.realtime, in: controller)
        if #available(iOS 17.4, *), !UIAccessibility.isReduceMotionEnabled {
            #expect(!loader.requests.contains(HotListKind.daily.defaultURL))
        }
    }

    @Test(arguments: [true, false])
    func tapDuringSwipeWaitsForCompletionOrCancellation(completed: Bool) async throws {
        let (controller, window) = try makeViewController(HotListFakeLoader())
        defer { window.isHidden = true }
        let pager = try #require(controller.children.first?.children.first as? UIPageViewController)
        let previous = try #require(pager.viewControllers)
        let daily = try #require(controller.page(for: .daily))
        pager.delegate?.pageViewController?(pager, willTransitionTo: [daily])
        try tap(.weekly, in: controller)
        try tap(.daily, in: controller)
        #expect(pager.viewControllers?.first === previous.first)
        if completed {
            pager.setViewControllers([daily], direction: .forward, animated: false)
        }
        pager.delegate?.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: previous, transitionCompleted: completed)
        try await checkSettledPage(.daily, in: controller)
    }

    @Test func deepLinkAfterCancelledSwipeSupersedesTapAndPreservesReordering() async throws {
        let settings = makeSettings()
        let (controller, window) = try makeViewController(HotListFakeLoader(), settings: settings)
        defer { window.isHidden = true }
        let pager = try #require(controller.children.first?.children.first as? UIPageViewController)
        let previous = try #require(pager.viewControllers)
        let daily = try #require(controller.page(for: .daily))
        pager.delegate?.pageViewController?(pager, willTransitionTo: [daily])
        try tap(.weekly, in: controller)
        settings.setKindOrder([.daily, .realtime, .weekly])
        #expect(pager.viewControllers?.first === previous.first)
        pager.delegate?.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: previous, transitionCompleted: false)
        controller.select(.daily, animated: false)
        #expect(pager.viewControllers?.first === previous.first)
        try await checkSettledPage(.daily, in: controller)
        let dataSource = try #require(pager.dataSource)
        #expect(dataSource.pageViewController(pager, viewControllerBefore: daily) == nil)
    }

    @Test func onlyPushedFirstRankingReservesTheBackGestureEdge() async throws {
        let loader = HotListFakeLoader()
        let (root, window) = try makeViewController(loader)
        defer { window.isHidden = true }
        let nav = try #require(root.navigationController)
        try await waitUntil { table(root, .realtime)?.numberOfRows(inSection: 0) == 2 }
        #expect(root.view.subviews.allSatisfy { !($0 is PagingBackGestureEdge) })
        let settings = makeSettings()
        let repository = HotListRepository(settings: settings, loader: { try loader.load($0) })
        let controller = HotListViewController(repository: repository, settings: settings)
        nav.pushViewController(controller, animated: false)
        // 等导航容器完成入栈，viewDidAppear 才会安装边缘返回区域。
        try await waitUntil { controller.view.subviews.contains { $0 is PagingBackGestureEdge } }
        window.layoutIfNeeded()
        let edge = try #require(controller.view.subviews.compactMap { $0 as? PagingBackGestureEdge }.first)
        #expect(!edge.isHidden && edge.bounds.width == 16)
        controller.select(.weekly, animated: false)
        #expect(edge.isHidden)
        controller.select(.realtime, animated: false)
        #expect(!edge.isHidden)
    }

    @Test func savedOrderPutsWeeklyFirstAndOpensIt() async throws {
        let loader = HotListFakeLoader()
        let settings = makeSettings()
        settings.setKindOrder([.weekly, .realtime, .daily])
        let (viewController, window) = try makeViewController(loader, settings: settings)

        #expect(viewController.selectedKind == .weekly)
        let tabs = try #require(viewController.navigationItem.titleView)
        func checkOrder(_ expected: [HotListKind]) throws {
            window.layoutIfNeeded()
            tabs.layoutIfNeeded()
            #expect(tabs.bounds.height == 40)
            var previous: CGRect?
            for kind in expected {
                let button = try #require(tabs.hotListFirstView(accessibilityIdentifier: "hot-list-tab-\(kind.rawValue)") as? UIButton)
                let frame = button.convert(button.bounds, to: tabs)
                #expect(frame.width > 0)
                #expect(tabs.bounds.contains(frame))
                if let previous {
                    #expect(abs(frame.minX - previous.maxX - 22) < 1)
                }
                #expect(button.accessibilityTraits.contains(.selected) == (kind == .weekly))
                previous = frame
            }
        }
        try checkOrder([.weekly, .realtime, .daily])
        try await waitUntil { table(viewController, .weekly)?.numberOfRows(inSection: 0) == 2 }
        #expect(loader.requests == [HotListKind.weekly.defaultURL])

        // 设置页改顺序后标签立即重排，当前榜单不变
        settings.setKindOrder([.daily, .weekly, .realtime])
        try checkOrder([.daily, .weekly, .realtime])
        #expect(viewController.selectedKind == .weekly)
        withExtendedLifetime(window) {}
    }

    @Test func sharesVisitedStateWithHomeAndMarksTappedPostAsRead() async throws {
        let loader = HotListFakeLoader()
        // 帖子 11 已在首页读过
        let visitedStore = HotListFakeVisitedStore(visitedIDs: ["11"])
        let (viewController, window) = try makeViewController(loader, visitedStore: visitedStore)
        try await waitUntil { table(viewController, .realtime)?.numberOfRows(inSection: 0) == 2 }
        let page = try #require(viewController.page(for: .realtime))
        page.tableView.layoutIfNeeded()

        #expect(titleColor(page, row: 0) == .secondaryLabel)
        #expect(titleColor(page, row: 1) == ReadingColors.unreadTitle)

        page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        #expect(visitedStore.markedPosts.map(\.id) == ["12"])
        #expect(visitedStore.markedPosts.first?.title == "第二名")
        page.tableView.layoutIfNeeded()
        #expect(titleColor(page, row: 1) == .secondaryLabel)
        withExtendedLifetime(window) {}
    }

    private func titleColor(_ page: HotListPageViewController, row: Int) -> UIColor? {
        let cell = page.tableView.cellForRow(at: IndexPath(row: row, section: 0))
        // 标题是第一个两行的标签
        return cell?.contentView.hotListLabels().first { $0.numberOfLines == 2 }?.textColor
    }

    @Test(arguments: [(TimeInterval(59), "<1min"), (60, "1min"), (1_260, "21min"),
                      (3_599, "59min"), (7_200, "2h"), (86_399, "23h"), (259_200, "3d")])
    func compactPostAgeUsesWholeMinutesHoursAndDays(seconds: TimeInterval, expected: String) {
        #expect(HotListPageViewController.compactPostAge(seconds: seconds) == expected)
    }

    @Test func compactPostAgeHandlesFutureAndInvalidTimestamps() {
        #expect(HotListPageViewController.compactPostAge(seconds: -30) == "<1min")
        #expect(HotListPageViewController.compactPostAge(seconds: .infinity) == nil)
        #expect(HotListPageViewController.compactPostAge(seconds: .greatestFiniteMagnitude) == nil)
    }

    @Test func clockKeepsPriorityOverAuthorAndClearsWhenCellIsReused() throws {
        let previousOffset = AppTextSizeSettings.shared.pointOffset
        AppTextSizeSettings.shared.setPointOffset(2)
        defer { AppTextSizeSettings.shared.setPointOffset(previousOffset) }

        let cell = HotListCell(style: .default, reuseIdentifier: nil)
        let entry = HotListEntry(
            postID: 1, title: "帖子", authorName: "abc0987", authorID: nil, postedAt: nil,
            viewCount: 1266, commentCount: 33, categorySlug: "daily", score: 410
        )
        cell.frame = CGRect(x: 0, y: 0, width: 402, height: 76)
        cell.configure(rank: 1, kind: .realtime, entry: entry, compactTimeText: "21min", timeText: "21分钟前", isVisited: false)
        cell.layoutIfNeeded()

        let labels = cell.contentView.hotListLabels()
        let time = try #require(labels.first { $0.attributedText?.string.hasSuffix("21min") == true })
        #expect(!time.isHidden)
        #expect(time.attributedText?.attribute(.attachment, at: 0, effectiveRange: nil) is NSTextAttachment)
        #expect(time.bounds.width >= time.intrinsicContentSize.width - 0.5)
        #expect(cell.accessibilityLabel?.contains("21分钟前") == true)
        #expect(cell.accessibilityLabel?.contains("21min") == false)

        cell.frame.size.width = 330
        cell.layoutIfNeeded()
        #expect(!time.isHidden)
        #expect(time.bounds.width >= time.intrinsicContentSize.width - 0.5)

        cell.prepareForReuse()
        cell.configure(rank: 1, kind: .realtime, entry: entry, compactTimeText: nil, timeText: nil, isVisited: false)
        cell.layoutIfNeeded()
        #expect(time.isHidden)
        #expect(time.attributedText == nil)
        #expect(cell.accessibilityLabel?.contains("21分钟前") == false)
    }

    @Test func failureWithoutCacheShowsRetryAndRecovers() async throws {
        let loader = HotListFakeLoader()
        loader.setFails(true)
        let (viewController, window) = try makeViewController(loader)

        try await waitUntil { table(viewController, .realtime)?.backgroundView?.accessibilityIdentifier == "hot-list-error" }
        let tableView = try #require(table(viewController, .realtime))
        let retry = try #require(tableView.backgroundView?.hotListFirstView(accessibilityIdentifier: "hot-list-retry-button") as? UIButton)

        loader.setFails(false)
        retry.sendActions(for: .primaryActionTriggered)
        try await waitUntil { tableView.numberOfRows(inSection: 0) == 2 }
        #expect(tableView.backgroundView == nil)
        withExtendedLifetime(window) {}
    }

    @Test func reloadAfterFailureWithoutCacheShowsSkeletonInsteadOfError() async throws {
        let loader = HotListFakeLoader()
        loader.setFails(true)
        let (viewController, window) = try makeViewController(loader)

        try await waitUntil { table(viewController, .realtime)?.backgroundView?.accessibilityIdentifier == "hot-list-error" }
        let page = try #require(viewController.page(for: .realtime))

        // 切走再切回来时会自动重新请求，请求期间应回到骨架屏
        page.viewWillAppear(false)
        #expect(page.tableView.backgroundView is HotListSkeletonView)
        withExtendedLifetime(window) {}
    }

    @Test func settingsScreenListsSourceAndThreeEditableURLs() {
        let repository = HotListRepository(settings: makeSettings(), loader: { _ in Data() })
        let viewController = HotListSettingsViewController(repository: repository, settings: makeSettings())
        viewController.loadViewIfNeeded()

        #expect(viewController.tableView.numberOfSections == 4)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 3)
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 3)
        #expect(viewController.tableView.numberOfRows(inSection: 2) == 3)
        let cell = viewController.tableView(viewController.tableView, cellForRowAt: IndexPath(row: 2, section: 2))
        let field = (cell as? HotListURLFieldCell)?.textField
        #expect(field?.text == HotListKind.weekly.defaultURL.absoluteString)
        #expect(field?.keyboardType == .URL)
        // 表格常驻编辑状态，插件主页行仍要显示右箭头
        let scriptCell = viewController.tableView(viewController.tableView, cellForRowAt: IndexPath(row: 2, section: 1))
        #expect(scriptCell.editingAccessoryType == .disclosureIndicator)
    }

    @Test func movingOrderRowSavesNewOrder() {
        let settings = makeSettings()
        let repository = HotListRepository(settings: settings, loader: { _ in Data() })
        let viewController = HotListSettingsViewController(repository: repository, settings: settings)
        viewController.loadViewIfNeeded()

        #expect(viewController.tableView.isEditing)
        #expect(viewController.tableView(viewController.tableView, canMoveRowAt: IndexPath(row: 0, section: 0)))
        #expect(!viewController.tableView(viewController.tableView, canMoveRowAt: IndexPath(row: 0, section: 2)))
        viewController.tableView(viewController.tableView, moveRowAt: IndexPath(row: 2, section: 0), to: IndexPath(row: 0, section: 0))

        #expect(settings.kindOrder == [.weekly, .realtime, .daily])
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let step: UInt64 = 25_000_000
        var waited: UInt64 = 0
        while waited < 2_000_000_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: step)
            waited += step
        }
        Issue.record("waitUntil timed out")
    }
}

private extension UIView {
    func hotListLabels() -> [UILabel] {
        ((self as? UILabel).map { [$0] } ?? []) + subviews.flatMap { $0.hotListLabels() }
    }

    func hotListFirstView(accessibilityIdentifier: String) -> UIView? {
        if self.accessibilityIdentifier == accessibilityIdentifier { return self }
        for subview in subviews {
            if let matched = subview.hotListFirstView(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }
        return nil
    }
}
