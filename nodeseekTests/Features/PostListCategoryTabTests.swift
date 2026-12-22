import Testing
import UIKit
import TabStripKit
@testable import nodeseek

@MainActor
struct PostListCategoryTabTests {
    @Test func reselectUsesCommittedSelectionAndFallsBackToTap() throws {
        let strip = TabStrip(items: [.init(id: "a", title: "A"), .init(id: "b", title: "B")])
        let first = try #require(strip.firstButton(title: "A"))
        let second = try #require(strip.firstButton(title: "B"))
        var taps: [String] = []
        var reselections: [String] = []
        strip.onTap = { taps.append($0) }
        first.sendActions(for: .touchUpInside)

        strip.onReselect = { reselections.append($0) }
        second.sendActions(for: .touchUpInside)
        first.sendActions(for: .touchUpInside)
        strip.select(id: "b")
        second.sendActions(for: .touchUpInside)
        #expect(taps == ["a", "b"])
        #expect(reselections == ["a", "b"])
    }

    @Test func underlineMatchesSelectedButtonAtLaunchAndAfterSwitching() throws {
        let items = [
            TabStrip.Item(id: "first", title: "A"),
            TabStrip.Item(id: "second", title: "Long title")
        ]
        for style in [TabStrip.IndicatorStyle.fixed, .sliding] {
            let strip = TabStrip(items: items, indicatorStyle: style)
            strip.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
            strip.layoutIfNeeded()
            for item in items {
                strip.select(id: item.id)
                strip.layoutIfNeeded()
                let button = try #require(strip.firstButton(title: item.title))
                let container = try #require(style == .fixed ? button : button.superview)
                let line = try #require(container.subviews.first { !$0.isHidden && $0.bounds.height == 3 })
                let frame = line.convert(line.bounds, to: button)
                #expect(abs(frame.midX - button.bounds.midX) < 1, "\(style) \(item.id)")
                #expect(abs(frame.width - (button.bounds.width - 2)) < 1, "\(style) \(item.id)")
                #expect(button.accessibilityTraits.contains(.selected))
            }
        }
    }

    @Test func topNavigationUsesDenseReadingTabStyle() throws {
        let presenter = SpyPostListPresenter()
        let viewController = makePostListViewController(presenter: presenter)
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.renderCategories([.all, .daily, .tech, .info], selected: .all)
        viewController.view.layoutIfNeeded()

        let menuButton = try #require(viewController.view.postListSubview(accessibilityIdentifier: "post-list-menu-button") as? UIButton)
        let categoryEditButton = try #require(viewController.view.postListSubview(accessibilityIdentifier: "post-list-category-edit-button") as? UIButton)
        #expect(menuButton.bounds.width == 40)
        #expect(menuButton.bounds.height == 40)
        #expect(menuButton.backgroundColor == .clear)
        #expect(menuButton.layer.borderWidth == 0)
        #expect(menuButton.layer.cornerRadius == 0)
        #expect(menuButton.configuration?.image != nil)
        #expect(menuButton.configuration?.image?.renderingMode == .alwaysTemplate)
        #expect(categoryEditButton.bounds.width == 40)
        #expect(categoryEditButton.bounds.height == 40)
        #expect(categoryEditButton.configuration?.image != nil)
        #expect(categoryEditButton.accessibilityLabel == "编辑首页分类")

        let selectedTab = try #require(viewController.view.firstButton(title: "全部"))
        let unselectedTab = try #require(viewController.view.firstButton(title: "日常"))
        #expect(PostListTopBarStyle.Menu.symbolPointSize == 16)
        #expect(PostListTopBarStyle.Menu.symbolWeight == .regular)
        #expect(PostListTopBarStyle.Tab.selectedWeight == .medium)
        #expect(PostListTopBarStyle.Tab.normalWeight == .regular)
        #expect(selectedTab.titleLabel?.font.pointSize == 17)
        #expect(selectedTab.titleLabel?.font.fontDescriptor.symbolicTraits.contains(.traitBold) == false)
        #expect(unselectedTab.titleLabel?.font.pointSize == 17)
        #expect(unselectedTab.titleColor(for: .normal) == .secondaryLabel)
        let selectedTitleWidth = try #require(selectedTab.titleLabel?.intrinsicContentSize.width)
        let unselectedTitleWidth = try #require(unselectedTab.titleLabel?.intrinsicContentSize.width)
        #expect(selectedTab.bounds.width <= selectedTitleWidth + 8)
        #expect(unselectedTab.bounds.width <= unselectedTitleWidth + 8)
        let selectedTabFrame = selectedTab.convert(selectedTab.bounds, to: viewController.view)
        let menuButtonFrame = menuButton.convert(menuButton.bounds, to: viewController.view)
        let categoryEditButtonFrame = categoryEditButton.convert(categoryEditButton.bounds, to: viewController.view)
        #expect(abs(selectedTabFrame.minY - menuButtonFrame.minY) < 1)
        #expect(abs(selectedTabFrame.height - menuButtonFrame.height) < 1)
        #expect(abs(menuButtonFrame.minY - (viewController.view.safeAreaInsets.top - 4)) < 1)
        #expect(categoryEditButton.superview is UIStackView)
        #expect(abs(categoryEditButtonFrame.minY - selectedTabFrame.minY) < 1)
        #expect(selectedTabFrame.maxX < categoryEditButtonFrame.minX)
        let lastTab = try #require(viewController.view.firstButton(title: "情报"))
        let lastTabFrame = lastTab.convert(lastTab.bounds, to: viewController.view)
        #expect(lastTabFrame.maxX < categoryEditButtonFrame.minX)
        #expect(abs(viewController.pageContainerViewController.view.frame.minY - selectedTabFrame.maxY - 2) < 1)

        categoryEditButton.sendActions(for: .touchUpInside)

        #expect(presenter.didTapCategoryPreferencesCount == 1)
    }

    @Test func narrowingHomeKeepsSelectedTabVisibleWithoutResettingManualScroll() throws {
        let list = makePostListViewController(presenter: SpyPostListPresenter())
        list.loadViewIfNeeded()
        list.view.frame = CGRect(x: 0, y: 0, width: 800, height: 800)
        list.renderCategories(PostListCategory.allCases.map(PostListCategoryItem.builtin), selected: .dev)
        list.view.layoutIfNeeded()
        let strip = try #require(list.view.postListSubview(accessibilityIdentifier: "post-list-tab-scroll-view"))
        let scroll = try #require(strip.subviews.compactMap { $0 as? UIScrollView }.first)
        let button = try #require(strip.postListSubview(accessibilityIdentifier: "home-tab-dev") as? UIButton)
        let system = try #require(list.pageContainerViewController.pager.children.first as? UIPageViewController)
        let page = try #require(system.viewControllers?.first)

        for width: CGFloat in [390, 800, 320] {
            list.view.frame.size.width = width
            list.view.layoutIfNeeded()
            let visible = scroll.bounds.inset(by: scroll.adjustedContentInset)
            let frame = button.convert(button.bounds, to: scroll)
            #expect(visible.contains(frame))
            #expect(button.accessibilityTraits.contains(.selected))
            #expect(system.viewControllers?.first === page)
        }

        scroll.setContentOffset(.zero, animated: false)
        strip.setNeedsLayout()
        strip.layoutIfNeeded()
        #expect(scroll.contentOffset.x == 0)
    }

    @Test func swipingToAnotherCategoryReadsSortModeOnce() {
        final class CountingSortStore: PostListSortPreferenceStoring {
            var hasSeenHomeSortHint = true
            var showsHomeControl = true
            var reads = 0
            private var mode: PostListSortMode = .replyTime
            var sortMode: PostListSortMode {
                get {
                    reads += 1
                    return mode
                }
                set { mode = newValue }
            }
        }

        let store = CountingSortStore()
        let list = makePostListViewController(presenter: SpyPostListPresenter(), sortPreferenceStore: store)
        list.loadViewIfNeeded()
        list.renderCategories([.all, .daily], selected: .all)
        store.sortMode = .postTime
        store.reads = 0
        list.postPageContainerViewController(list.pageContainerViewController, didScrollTo: .daily)
        #expect(store.reads == 1)
        #expect(list.selectedCategory == .daily)
        #expect(list.currentSortMode == .postTime)

        store.sortMode = .replyTime
        list.postPageContainerViewController(list.pageContainerViewController, didScrollTo: .daily)
        #expect(list.currentSortMode == .replyTime)
    }

    @Test func tappingSelectedCategoryRequestsFirstPageReload() throws {
        let presenter = SpyPostListPresenter()
        let viewController = makePostListViewController(presenter: presenter)
        viewController.loadViewIfNeeded()
        viewController.renderCategories([.all], selected: .all)

        let selectedTab = try #require(viewController.view.firstButton(title: "全部"))
        selectedTab.sendActions(for: .touchUpInside)

        #expect(presenter.reselectedCategories == [.all])
        #expect(presenter.selectedCategories.isEmpty)
    }

    /// 其他分类加载数据、回顶时也会滚动，不能让当前页的发帖按钮跟着变；左右滑到别的分类后恢复显示。
    @Test func composeButtonIgnoresHiddenCategoriesAndStaysHiddenAfterPaging() throws {
        let list = makePostListViewController(presenter: SpyPostListPresenter(), layout: .tabs)
        list.loadViewIfNeeded()
        list.renderCategories([.all, .daily, .tech], selected: .all)
        let pages = list.pageContainerViewController
        let compose = try #require(list.view.subviews.compactMap { $0 as? PostListComposeButton }.first)
        pages.onListEndDragging?(1.5)
        #expect(!compose.isUserInteractionEnabled)

        // 停在顶部的滚动视图原本会让按钮出现
        let atTop = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        try #require(pages.hostViewControllers[.tech]).onListScroll?(atTop)
        #expect(!compose.isUserInteractionEnabled)
        try #require(pages.hostViewControllers[.all]).onListScroll?(atTop)
        #expect(compose.isUserInteractionEnabled)

        pages.onListEndDragging?(1.5)
        #expect(!compose.isUserInteractionEnabled)
        // 左右滑动换分类保持收起，点分类标签才重新出现
        list.syncSelectedCategoryFromPageContainerIfNeeded(.daily)
        #expect(!compose.isUserInteractionEnabled)
    }

    /// 快速甩动时手指按着的时间太短，拖动距离来不及累计，要靠松手速度判断方向。
    @Test func flickTogglesComposeButtonWithoutTrackedDrag() throws {
        let list = makePostListViewController(presenter: SpyPostListPresenter(), layout: .tabs)
        list.loadViewIfNeeded()
        let pages = list.pageContainerViewController
        let compose = try #require(list.view.subviews.compactMap { $0 as? PostListComposeButton }.first)
        #expect(compose.isUserInteractionEnabled)
        pages.onListEndDragging?(1.5)
        #expect(!compose.isUserInteractionEnabled)
        // 轻轻松手不算甩动，保持原状态
        pages.onListEndDragging?(-0.05)
        #expect(!compose.isUserInteractionEnabled)
        pages.onListEndDragging?(-1.5)
        #expect(compose.isUserInteractionEnabled)
    }

    @Test func bottomBarTracksOnlyTheVisibleCategoryAfterRapidTaps() async throws {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else { return }
        let list = makePostListViewController(presenter: SpyPostListPresenter(), layout: .tabs)
        list.loadViewIfNeeded()
        list.renderCategories([.all, .daily, .tech], selected: .all)
        let pages = list.pageContainerViewController
        let all = try #require(pages.hostViewControllers[.all])
        let tech = try #require(pages.hostViewControllers[.tech])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = list
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        try await waitForPostList { list.contentScrollView(for: .bottom) != nil }
        let original = try #require(list.contentScrollView(for: .bottom) as? UITableView)
        #expect(original.isDescendant(of: all.view))
        pages.pager.select(.daily)
        pages.pager.select(.tech)
        try await waitForPostList(timeoutNanoseconds: 2_000_000_000) { !pages.pager.isTransitioning }
        #expect(pages.currentCategory == .tech)
        let current = try #require(list.contentScrollView(for: .bottom) as? UITableView)
        #expect(current.isDescendant(of: tech.view))

        // 旧页面迟到的回调不能把底栏切回之前的列表。
        all.onListAppear?(original)
        #expect(list.contentScrollView(for: .bottom) === current)
    }

    @Test func rapidCategoryTapsFinishOnLastSelectedPage() async throws {
        let list = makePostListViewController(presenter: SpyPostListPresenter())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: list)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let categories: [PostListCategoryItem] = [.all, .daily, .tech]
        list.renderCategories(categories, selected: .all)
        window.layoutIfNeeded()
        let buttons = try categories.map { try #require(list.view.firstButton(title: $0.title)) }
        let pages = list.pageContainerViewController
        let system = try #require(pages.pager.children.first as? UIPageViewController)
        for index in [1, 0, 1, 2, 0, 2, 1, 0] {
            buttons[index].sendActions(for: .touchUpInside)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try await waitForPostList(timeoutNanoseconds: 2_000_000_000) { !pages.pager.isTransitioning }
        #expect(!pages.pager.isTransitioning)
        #expect(system.viewControllers?.first === pages.hostViewControllers[.all])
        #expect(list.selectedCategory == .all)
        #expect(pages.pager.pagingPanGestureRecognizer?.isEnabled == true)
    }

    @Test(arguments: [true, false])
    func tapDuringSwipeResolvesAgainstVisiblePage(completed: Bool) async throws {
        let list = makePostListViewController(presenter: SpyPostListPresenter())
        list.loadViewIfNeeded()
        list.renderCategories([.all, .daily], selected: .all)
        let pages = list.pageContainerViewController
        let system = try #require(pages.pager.children.first as? UIPageViewController)
        let previous = try #require(system.viewControllers)
        let daily = try #require(pages.hostViewControllers[.daily])
        system.delegate?.pageViewController?(system, willTransitionTo: [daily])
        let button = try #require(list.view.firstButton(title: daily.category.title))
        button.sendActions(for: .touchUpInside)
        #expect(system.viewControllers?.first === previous.first)
        if completed {
            // 模拟 UIKit 完成手势时先更新可见页，再通知代理。
            system.setViewControllers([daily], direction: .forward, animated: false)
        }
        system.delegate?.pageViewController?(system, didFinishAnimating: true, previousViewControllers: previous, transitionCompleted: completed)
        try await waitForPostList(timeoutNanoseconds: 2_000_000_000) { !pages.pager.isTransitioning }
        #expect(!pages.pager.isTransitioning)
        #expect(system.viewControllers?.first === daily)
        #expect(pages.currentCategory == .daily)
        #expect(list.selectedCategory == .daily)
    }

    @Test func lastTapAfterSwipeCancellationPreventsOverlappingPageTransitions() async throws {
        let presenter = SpyPostListPresenter()
        let list = makePostListViewController(presenter: presenter)
        list.loadViewIfNeeded()
        list.renderCategories([.all, .daily, .tech], selected: .all)
        let pages = list.pageContainerViewController
        let system = try #require(pages.pager.children.first as? UIPageViewController)
        let previous = try #require(system.viewControllers)
        let daily = try #require(pages.hostViewControllers[.daily])
        let techButton = try #require(list.view.firstButton(title: PostListCategoryItem.tech.title))
        let allButton = try #require(list.view.firstButton(title: PostListCategoryItem.all.title))

        system.delegate?.pageViewController?(system, willTransitionTo: [daily])
        techButton.sendActions(for: .touchUpInside)
        #expect(techButton.accessibilityTraits.contains(.selected))
        #expect(system.viewControllers?.first === previous.first)
        system.delegate?.pageViewController?(system, didFinishAnimating: true, previousViewControllers: previous, transitionCompleted: false)

        // 回调退出前又点回实际可见页：覆盖待选项，且不触发重选刷新。
        allButton.sendActions(for: .touchUpInside)
        allButton.sendActions(for: .touchUpInside)
        #expect(allButton.accessibilityTraits.contains(.selected))
        #expect(presenter.reselectedCategories.isEmpty)
        try await waitForPostList(timeoutNanoseconds: 2_000_000_000) { !pages.pager.isTransitioning }
        #expect(system.viewControllers?.first === previous.first)
        #expect(pages.currentCategory == .all)
        #expect(pages.pager.pagingPanGestureRecognizer?.isEnabled == true)
    }

    @Test func categoryPreferenceFallbackRemovesHiddenTabAndSelectsAllPage() throws {
        let presenter = SpyPostListPresenter()
        let viewController = makePostListViewController(presenter: presenter)
        viewController.loadViewIfNeeded()

        viewController.renderCategories([.all, .daily, .tech], selected: .tech)
        #expect(viewController.selectedCategory == .tech)
        #expect(viewController.pageContainerViewController.currentCategory == .tech)
        #expect(viewController.pageContainerViewController.hostViewControllers[.tech] != nil)

        viewController.renderCategories([.all, .daily], selected: .all)

        #expect(viewController.view.firstButton(title: "技术") == nil)
        #expect(viewController.selectedCategory == .all)
        #expect(viewController.pageContainerViewController.currentCategory == .all)
        #expect(viewController.pageContainerViewController.hostViewControllers[.tech] == nil)
    }
}

private extension UIView {
    func firstButton(title: String) -> UIButton? {
        if let button = self as? UIButton, button.title(for: .normal) == title {
            return button
        }

        for subview in subviews {
            if let matched = subview.firstButton(title: title) {
                return matched
            }
        }

        return nil
    }
}
