//
//  MainTabBarController.swift
//  nodeseek
//

import UIKit

/// Tab 根页面在已选中时再次点按 Tab 的处理，例如回到顶部。
protocol TabReselectHandling: AnyObject {
    func handleTabReselect()
}

/// 自己绘制顶部栏、需要隐藏外层导航条的 Tab 根页面，例如首页和搜一搜。
protocol HidesOuterNavigationBar: AnyObject {}

/// 多 Tab 模式的根界面：默认首页 / 通知 / 我的，用户可在设置里增减中间的入口。
/// 本身放在外层导航栈里：进入二级页面时连同底栏一起被推走，不用 hidesBottomBarWhenPushed 单独收起底栏。
final class MainTabBarController: UITabBarController, UITabBarControllerDelegate {
    private let layoutSettings: AppNavigationLayoutSettings
    private let visitedStore: VisitedPostStoreProtocol
    private var unreadCountObserver: NSObjectProtocol?
    private var tabItemsObserver: NSObjectProtocol?
    private var readLaterObserver: NSObjectProtocol?
    private var latestUnreadCount: NodeSeekNotificationUnreadCount?
    /// 底部栏展开和发帖按钮出现共用的动画参数，两者同时开始、同时到位。
    enum HomeBarExpansion {
        static let duration: TimeInterval = 0.38
        static let damping: CGFloat = 0.82
        static let initialScale: CGFloat = 0.45
    }

    /// 已建好的 Tab 根页面，底部栏调整时复用，避免正在看的页面被重建。
    private var rootViewControllersByItem: [MainTabItem: UIViewController] = [:]
    private(set) var tabItems: [MainTabItem] = []
    private weak var observedCompactItem: UIView?
    private var compactItemObservation: NSKeyValueObservation?
    private weak var expansionSnapshot: UIView?
    private var isMinimizationStateUnreliable = false

    init(
        layoutSettings: AppNavigationLayoutSettings = .shared,
        visitedStore: VisitedPostStoreProtocol? = nil
    ) {
        self.layoutSettings = layoutSettings
        self.visitedStore = visitedStore ?? VisitedPostStore.shared
        super.init(nibName: nil, bundle: nil)
        delegate = self
        applyTabItems(layoutSettings.tabItems)
        observeTabItems()
        NotificationCenter.default.addObserver(
            self, selector: #selector(accountSessionChanged(_:)),
            name: .nodeSeekAccountSessionDidChange, object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let unreadCountObserver {
            NotificationCenter.default.removeObserver(unreadCountObserver)
        }
        if let tabItemsObserver {
            NotificationCenter.default.removeObserver(tabItemsObserver)
        }
        if let readLaterObserver {
            NotificationCenter.default.removeObserver(readLaterObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 黑白主题：选中用文字色，未选中用次级文字色
        tabBar.tintColor = .label
        tabBar.unselectedItemTintColor = .secondaryLabel
        updateTabBarAppearance()
        if #available(iOS 27.1, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                self.updateTabBarAppearance()
            }
        }
        observeNotificationUnreadCount()
        NotificationCenter.default.addObserver(
            self, selector: #selector(applyMailUnreadCount),
            name: SeekMailUnreadMonitor.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(mailBadgeSettingChanged),
            name: SeekMailTabBadgeSetting.didChangeNotification, object: nil
        )
        SeekMailUnreadMonitor.shared.start()
        applyMailUnreadCount()
    }

    /// 竖排 Tab 栏（iPhone Duo 外屏等）不认 tabBar.tintColor，选中项会变成默认蓝色，只能从根视图继承。
    /// 根视图着色会传给各页面默认着色的控件，所以只在竖排时设置。
    private func updateTabBarAppearance() {
        var usesVerticalBar = false
        if #available(iOS 27.1, *) {
            usesVerticalBar = traitCollection.verticalBarEdge != .unspecified
        }
        view.tintColor = usesVerticalBar ? .label : nil
        if #available(iOS 26.0, *), traitCollection.userInterfaceIdiom == .phone {
            if !usesVerticalBar, selectedViewController is PostListViewController {
                let minimizes = layoutSettings.minimizesHomeTabBar
                let behavior: UITabBarController.MinimizeBehavior = minimizes ? .onScrollDown : .never
                if tabBarMinimizeBehavior != behavior { tabBarMinimizeBehavior = behavior }
            } else {
                tabBarMinimizeBehavior = .automatic
            }
        }
    }

    /// 系统的 onScrollDown 收起后，要滑回顶部才会展开。首页往回滑时由这里主动展开。
    func expandHomeTabBarIfMinimized() {
        guard isTabBarMinimized else { return }
        animateTabBarExpansion()
    }

    private var minimizesTabBarOnScroll: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return tabBarMinimizeBehavior == .onScrollDown
    }

    /// 能否及时得知底部栏收起和展开；不能时发帖按钮仍按手指方向收放。
    var reportsTabBarMinimization: Bool {
        minimizesTabBarOnScroll && !isMinimizationStateUnreliable && compactTabBarItem != nil
    }

    /// 收起后留在起始边的圆形小图标，展开时处于隐藏状态。系统没有提供收起状态，只能从它判断。
    private var compactTabBarItem: UIView? {
        tabBar.subviews.first { item in
            let size = item.bounds.size
            return size.width > 0 && size.width < 80 && abs(size.width - size.height) < 4
        }
    }

    /// 底部栏已收起或正在收起。
    /// 找不到小图标时（系统改了内部结构）退回按点击判断：收起后底部栏中间点不到任何按钮。
    private var isTabBarMinimized: Bool {
        guard minimizesTabBarOnScroll, !isMinimizationStateUnreliable,
              view.window != nil, tabBar.bounds.width > 0 else { return false }
        if let compactTabBarItem { return !compactTabBarItem.isHidden }
        return [0.4, 0.5, 0.6].allSatisfy { ratio in
            tabBar.hitTest(CGPoint(x: tabBar.bounds.width * ratio, y: tabBar.bounds.midY), with: nil) == nil
        }
    }

    /// 点小图标展开、滚动停止后才收起时，系统没有任何回调，所以监听小图标的显隐。
    /// 系统展开后会换一个新的小图标且不触发布局，首页滚动时也要调用，换了就重新监听。
    func observeTabBarMinimization() {
        guard minimizesTabBarOnScroll, !isMinimizationStateUnreliable else {
            compactItemObservation = nil
            observedCompactItem = nil
            return
        }
        let item = compactTabBarItem
        guard item !== observedCompactItem else { return }
        observedCompactItem = item
        compactItemObservation = item?.observe(\.isHidden) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.reportTabBarMinimization() }
        }
        reportTabBarMinimization()
    }

    private func reportTabBarMinimization() {
        guard let home = selectedViewController as? PostListViewController else { return }
        home.tabBarMinimizationDidChange(isMinimized: isTabBarMinimized)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        observeTabBarMinimization()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        cancelTabBarExpansionAnimation()
        super.viewWillTransition(to: size, with: coordinator)
    }

    private func cancelTabBarExpansionAnimation() {
        expansionSnapshot?.removeFromSuperview()
        // 动画播放期间 transform 和 alpha 已是最终值，不能靠它们判断是否在播，直接移除
        tabBar.layer.removeAllAnimations()
        tabBar.transform = .identity
        tabBar.alpha = 1
    }

    /// 系统在这里会一帧内换成整条底部栏，放进动画块也没有过渡，看起来是突然蹦出来的。
    /// 自己补上：原来的小图标淡出，整条底部栏从它的位置弹开。
    private func animateTabBarExpansion() {
        // 上一次动画可能还没播完，先复位，否则快照和位置都会按缩放中的样子计算
        cancelTabBarExpansionAnimation()
        let compactBar = tabBar.snapshotView(afterScreenUpdates: false)
        if #available(iOS 26.0, *) {
            // 改为不收起会让系统立刻展开；随即恢复，下一次往下滑才能照常收起
            tabBarMinimizeBehavior = .never
            view.layoutIfNeeded()
        }
        updateTabBarAppearance()
        guard !isTabBarMinimized else {
            // 已经要求展开却仍显示为收起，说明判断不适用于当前系统；停用，避免滚动时反复播放动画
            isMinimizationStateUnreliable = true
            return
        }
        observeTabBarMinimization()

        if let compactBar {
            compactBar.frame = tabBar.frame
            compactBar.isUserInteractionEnabled = false
            tabBar.superview?.insertSubview(compactBar, aboveSubview: tabBar)
            expansionSnapshot = compactBar
        }
        if UIAccessibility.isReduceMotionEnabled {
            tabBar.alpha = 0
        } else {
            // 只缩放、不淡入：半透明时系统不画玻璃底，会先看到几个悬空的图标。
            // 收起后的小图标贴在起始边，以它的中心为缩放基点。
            let scale = HomeBarExpansion.initialScale
            let isRightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let offset = max(0, tabBar.bounds.width / 2 - 48) * (1 - scale)
            tabBar.transform = CGAffineTransform(translationX: isRightToLeft ? offset : -offset, y: 0).scaledBy(x: scale, y: scale)
        }
        UIView.animate(withDuration: 0.12) { compactBar?.alpha = 0 }
        UIView.animate(
            withDuration: HomeBarExpansion.duration,
            delay: 0,
            usingSpringWithDamping: HomeBarExpansion.damping,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) { [tabBar] in
            tabBar.alpha = 1
            tabBar.transform = .identity
        } completion: { _ in
            compactBar?.removeFromSuperview()
        }
    }

    @objc private func mailBadgeSettingChanged() {
        applyMailUnreadCount()
        if SeekMailTabBadgeSetting.isEnabled() { SeekMailUnreadMonitor.shared.check(force: true) }
    }

    /// 邮箱 Tab 的角标：全部邮箱的未读数，回到前台时更新；邮箱设置里可关闭。
    @objc private func applyMailUnreadCount() {
        let count = SeekMailTabBadgeSetting.isEnabled() ? SeekMailUnreadMonitor.shared.totalUnread : nil
        rootViewControllersByItem[.mail]?.tabBarItem.badgeValue = SeekMailUnreadMonitor.badgeText(count)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateTabBarAppearance()
        syncNavigationItemWithSelectedTab()
    }

    func select(_ item: MainTabItem) {
        guard let index = tabItems.firstIndex(of: item) else { return }
        selectedIndex = index
        syncBarsAfterTabSelection()
    }

    func applyNotificationUnreadCount(_ unreadCount: NodeSeekNotificationUnreadCount) {
        latestUnreadCount = unreadCount
        // 通知 Tab 被关掉时不显示角标
        guard let item = rootViewControllersByItem[.notification]?.tabBarItem else { return }
        let count = unreadCount.all
        item.badgeValue = count > 0 ? (count > 99 ? "99+" : "\(count)") : nil
    }

    /// 按新的底部栏重排 Tab；保留已有导航栈和当前选中项。
    func applyTabItems(_ items: [MainTabItem]) {
        let items = MainTabItem.normalized(items)
        guard items != tabItems else { return }
        updateTabControllers(items)
    }

    @objc private func accountSessionChanged(_ notification: Notification) {
        // 整根重建回到首页时旧 Tab 栏即将释放，跳过无意义的二次重建。
        if notification.userInfo?["replacesRoot"] as? Bool == true {
            return
        }
        // 这些页面持有上一会话的列表和在途请求，不能等下次切回时才刷新。
        for item in [MainTabItem.collections, .discussions, .comments, .notification] {
            rootViewControllersByItem.removeValue(forKey: item)
        }
        latestUnreadCount = nil
        updateTabControllers(tabItems)
    }

    private func updateTabControllers(_ items: [MainTabItem]) {
        let selectedItem = tabItems.indices.contains(selectedIndex) ? tabItems[selectedIndex] : nil
        tabItems = items

        var reused: [MainTabItem: UIViewController] = [:]
        let controllers = items.map { item -> UIViewController in
            let viewController = rootViewControllersByItem[item] ?? makeTabRootViewController(for: item)
            reused[item] = viewController
            return viewController
        }
        rootViewControllersByItem = reused
        setViewControllers(controllers, animated: false)
        if let selectedItem, let index = items.firstIndex(of: selectedItem) {
            selectedIndex = index
        }
        syncBarsAfterTabSelection()
        if let latestUnreadCount {
            applyNotificationUnreadCount(latestUnreadCount)
        }
        applyMailUnreadCount()
    }

    // MARK: - UITabBarControllerDelegate

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        // 底栏只在 Tab 界面位于栈顶时可见，所以不用再判断是否在二级页面
        if viewController === selectedViewController, let root = viewController as? TabReselectHandling {
            root.handleTabReselect()
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        syncBarsAfterTabSelection()
    }

    private func syncBarsAfterTabSelection() {
        if isViewLoaded {
            updateTabBarAppearance()
            observeTabBarMinimization()
        }
        syncNavigationItemWithSelectedTab()
        syncNavigationBarVisibility()
    }

    /// 切 Tab 时新页面的 viewWillAppear 先于旧页面的 viewWillDisappear 执行，
    /// 首页和搜一搜各自显隐导航条会被另一页覆盖，切换完成后按选中页统一设置一次。
    private func syncNavigationBarVisibility() {
        guard let navigationController, navigationController.topViewController === self else { return }
        let hidden = selectedViewController is HidesOuterNavigationBar
        guard navigationController.isNavigationBarHidden != hidden else { return }
        navigationController.setNavigationBarHidden(hidden, animated: false)
    }

    // MARK: - Private

    /// 外层导航条显示的是本控制器的 navigationItem；各 Tab 根页面仍按原样配置自己的 navigationItem，
    /// 切 Tab 时搬过来，页面代码不用区分两种布局。
    func syncNavigationItemWithSelectedTab() {
        guard let selected = selectedViewController else { return }
        selected.loadViewIfNeeded()
        let source = selected.navigationItem
        navigationItem.title = source.title ?? selected.title
        navigationItem.hidesBackButton = source.hidesBackButton
        toolbarItems = selected.toolbarItems
        if let navigationController, navigationController.topViewController === self, !navigationController.isToolbarHidden {
            navigationController.toolbar.setItems(selected.toolbarItems, animated: false)
        }
        navigationItem.titleView = source.titleView
        navigationItem.leftBarButtonItems = source.leftBarButtonItems
        navigationItem.rightBarButtonItems = source.rightBarButtonItems
        navigationItem.searchController = source.searchController
        navigationItem.hidesSearchBarWhenScrolling = source.hidesSearchBarWhenScrolling
        navigationItem.largeTitleDisplayMode = source.largeTitleDisplayMode
        navigationItem.backButtonTitle = source.backButtonTitle
        navigationItem.backBarButtonItem = source.backBarButtonItem
        navigationItem.backButtonDisplayMode = source.backButtonDisplayMode
    }

    private func makeTabRootViewController(for item: MainTabItem) -> UIViewController {
        let viewController = makeRootViewController(for: item)
        viewController.tabBarItem = UITabBarItem(
            title: item.title,
            image: UIImage(systemName: item.symbolName),
            selectedImage: UIImage(systemName: "\(item.symbolName).fill") ?? UIImage(systemName: item.symbolName)
        )
        viewController.tabBarItem.accessibilityIdentifier = item.accessibilityIdentifier
        return viewController
    }

    /// 新加的 Tab 直接复用现有页面，点开帖子时在本 Tab 的导航栈里打开详情。
    private func makeRootViewController(for item: MainTabItem) -> UIViewController {
        switch item {
        case .home:
            return PostListRouter.createModule(layout: .tabs)
        case .notification:
            return NotificationViewController()
        case .me:
            return MeViewController()
        case .probe:
            return ProbeMonitorViewController()
        case .mail:
            return SeekMailHomeViewController()
        case .search:
            return SearchViewController()
        case .recent:
            let viewController = RecentVisitedPostsViewController(visitedStore: visitedStore)
            viewController.reloadsOnAppear = true
            viewController.onSelectRecord = { [weak viewController] record in
                Self.pushPostDetail(post: PostListRouter.postSummary(from: record), page: 1, anchorID: nil, from: viewController)
            }
            return viewController
        case .readLater:
            return ReadLaterViewController()
        case .hot:
            let viewController = HotListViewController()
            viewController.onSelectPost = { [weak viewController] post in
                Self.pushPostDetail(post: post, page: 1, anchorID: nil, from: viewController)
            }
            return viewController
        case .discussions:
            let viewController = UserDiscussionsViewController(title: item.title)
            viewController.onSelectPost = { [weak viewController] post, page, anchorID in
                Self.pushPostDetail(post: post, page: page, anchorID: anchorID, from: viewController)
            }
            return viewController
        case .collections:
            let viewController = UserCollectionsViewController(title: item.title)
            viewController.onSelectPost = { [weak viewController] post, page, anchorID in
                Self.pushPostDetail(post: post, page: page, anchorID: anchorID, from: viewController)
            }
            return viewController
        case .comments:
            let viewController = UserCommentsViewController(title: item.title)
            viewController.onSelectPost = { [weak viewController] post, page, anchorID in
                Self.pushPostDetail(post: post, page: page, anchorID: anchorID, from: viewController)
            }
            return viewController
        }
    }

    private static func pushPostDetail(post: PostSummary, page: Int, anchorID: String?, from source: UIViewController?) {
        let detailViewController = PostDetailRouter.createModule(post: post, page: page, initialAnchorID: anchorID)
        source?.navigationController?.pushViewController(detailViewController, animated: true)
    }

    private func observeTabItems() {
        tabItemsObserver = NotificationCenter.default.addObserver(
            forName: AppNavigationLayoutSettings.tabItemsDidChangeNotification,
            object: layoutSettings,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applyTabItems(self.layoutSettings.tabItems)
        }
        // 稍后阅读总开关变化时，底部栏里的入口跟着出现或收起。
        readLaterObserver = NotificationCenter.default.addObserver(
            forName: ReadLaterSettings.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applyTabItems(self.layoutSettings.tabItems)
        }
    }

    private func observeNotificationUnreadCount() {
        guard unreadCountObserver == nil else { return }
        unreadCountObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationUnreadCountDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let unreadCount = NodeSeekNotificationUnreadCountEvent.unreadCount(from: notification) else { return }
            self?.applyNotificationUnreadCount(unreadCount)
        }
    }
}
