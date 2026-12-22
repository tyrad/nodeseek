//
//  AppNavigationLayoutTests.swift
//  nodeseekTests
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
struct AppNavigationLayoutTests {
    @Test func layoutDefaultsToTabsAndPersistsChange() throws {
        let settings = makeSettings()
        #expect(settings.layout == .tabs)

        var notificationCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: AppNavigationLayoutSettings.didChangeNotification,
            object: settings,
            queue: nil
        ) { _ in
            notificationCount += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        settings.setLayout(.reading)
        settings.setLayout(.reading)
        #expect(settings.layout == .reading)
        // 相同值不重复通知，避免重复替换根界面
        #expect(notificationCount == 1)
    }

    @Test func legacyConfirmedReadingChoiceSurvivesUpgrade() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "appNavigationLayout.hasConfirmedChoice")
        #expect(AppNavigationLayoutSettings(userDefaults: defaults).layout == .reading)
    }

    @Test func choicePromptShowsFromPromptVersionUntilConfirmed() throws {
        let settings = makeSettings()
        #expect(settings.needsChoicePrompt(currentVersion: "1.1.1") == false)
        #expect(settings.needsChoicePrompt(currentVersion: "1.2.0"))
        #expect(settings.needsChoicePrompt(currentVersion: "1.10.0"))

        settings.markChoiceConfirmed()
        #expect(settings.needsChoicePrompt(currentVersion: "1.2.0") == false)
    }

    @Test func settingsChooserAppliesLayoutAfterConfirm() throws {
        let settings = makeSettings()
        settings.setLayout(.reading)
        let viewController = LayoutChooserViewController(mode: .settings, settings: settings)
        viewController.loadViewIfNeeded()

        #expect(viewController.view.layoutTestButton(identifier: "layout-chooser-start-button") == nil)
        let confirmButton = try #require(viewController.view.layoutTestButton(identifier: "layout-chooser-confirm-button"))
        let tabItemsRow = try #require(viewController.view.layoutTestView(identifier: "layout-tab-items-row"))
        let readingCard = try #require(viewController.view.layoutTestView(identifier: "layout-option-reading") as? LayoutOptionCard)
        let tabsCard = try #require(viewController.view.layoutTestView(identifier: "layout-option-tabs") as? LayoutOptionCard)
        #expect(readingCard.isSelected)
        // 当前就是阅读模式：没有确认按钮，也不显示底部栏
        #expect(confirmButton.isHidden)
        #expect(tabItemsRow.isHidden)

        tabsCard.sendActions(for: .touchUpInside)
        #expect(tabsCard.isSelected)
        #expect(settings.layout == .reading)
        #expect(confirmButton.isHidden == false)
        #expect(tabItemsRow.isHidden == false)

        // 选回当前布局，确认按钮收起
        readingCard.sendActions(for: .touchUpInside)
        #expect(confirmButton.isHidden)
        #expect(tabItemsRow.isHidden)

        tabsCard.sendActions(for: .touchUpInside)
        confirmButton.sendActions(for: .touchUpInside)
        #expect(settings.layout == .tabs)
        #expect(settings.hasConfirmedChoice)
    }

    @Test func homeTabBarMinimizationIsOptInAndOnlyAppliesToHome() async throws {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone else { return }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppNavigationLayoutSettings(userDefaults: defaults)
        let tabs = MainTabBarController(layoutSettings: settings)
        tabs.loadViewIfNeeded()
        if #available(iOS 27.1, *), tabs.traitCollection.verticalBarEdge != .unspecified {
            #expect(tabs.tabBarMinimizeBehavior == .automatic)
            return
        }
        // 开关在 设置 › 首页，只有多 Tab 模式显示
        settings.setLayout(.tabs)
        let home = SettingsHomeViewController(layoutSettings: settings)
        home.loadViewIfNeeded()
        let cell = home.tableView(home.tableView, cellForRowAt: IndexPath(row: 3, section: 0))
        #expect(cell.accessibilityIdentifier == "settings-home-minimize-tab-bar-cell")
        let toggle = try #require(cell.accessoryView as? UISwitch)
        #expect(!toggle.isOn)
        #expect(tabs.tabBarMinimizeBehavior == .never)

        #expect(home.tableView(home.tableView, numberOfRowsInSection: 0) == 5)
        settings.setLayout(.reading)
        #expect(home.tableView(home.tableView, numberOfRowsInSection: 0) == 4)
        settings.setLayout(.tabs)

        tabs.select(.me)
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        #expect(AppNavigationLayoutSettings(userDefaults: defaults).minimizesHomeTabBar)
        tabs.select(.home)
        #expect(tabs.tabBarMinimizeBehavior == .onScrollDown)
        // 反向滑动时短暂停用自动收起，让系统展开底部栏，动画结束后恢复
        tabs.setHomeTabBarExpanded(true)
        #expect(tabs.tabBarMinimizeBehavior == .never)
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(tabs.tabBarMinimizeBehavior == .onScrollDown)
        // 展开途中切换 Tab 立即恢复，回到首页仍会自动收起
        tabs.setHomeTabBarExpanded(false)
        tabs.setHomeTabBarExpanded(true)
        tabs.select(.me)
        tabs.select(.home)
        #expect(tabs.tabBarMinimizeBehavior == .onScrollDown)
        tabs.select(.me)
        #expect(tabs.tabBarMinimizeBehavior == .automatic)

        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        tabs.select(.home)
        #expect(tabs.tabBarMinimizeBehavior == .never)
    }

    @Test func settingsChooserConfirmButtonDoesNotCoverContentOnSmallScreen() throws {
        let settings = makeSettings()
        settings.setLayout(.reading)
        let viewController = LayoutChooserViewController(mode: .settings, settings: settings)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try #require(viewController.view.layoutTestView(identifier: "layout-option-tabs") as? LayoutOptionCard).sendActions(for: .touchUpInside)
        viewController.view.layoutIfNeeded()

        let confirmButton = try #require(viewController.view.layoutTestButton(identifier: "layout-chooser-confirm-button"))
        let tabItemsRow = try #require(viewController.view.layoutTestView(identifier: "layout-tab-items-row"))
        let scrollView = try #require(tabItemsRow.superview?.superview as? UIScrollView)
        // 列表区域止于按钮上方，内容超出时可滚动到底部栏行
        #expect(scrollView.frame.maxY <= confirmButton.frame.minY)
        let rowBottom = tabItemsRow.convert(tabItemsRow.bounds, to: scrollView).maxY
        #expect(rowBottom <= scrollView.contentSize.height)
    }

    @Test func upgradeChooserWaitsForStartButton() throws {
        let settings = makeSettings()
        settings.setLayout(.reading)
        let viewController = LayoutChooserViewController(mode: .upgradePrompt, settings: settings)
        viewController.loadViewIfNeeded()

        #expect(viewController.isModalInPresentation)
        let tabsCard = try #require(viewController.view.layoutTestView(identifier: "layout-option-tabs") as? LayoutOptionCard)
        tabsCard.sendActions(for: .touchUpInside)
        #expect(settings.layout == .reading)

        let startButton = try #require(viewController.view.layoutTestButton(identifier: "layout-chooser-start-button"))
        startButton.sendActions(for: .touchUpInside)
        #expect(settings.layout == .tabs)
        #expect(settings.hasConfirmedChoice)
    }

    @Test func mePageSupportsPullToRefresh() async throws {
        let defaults = try #require(UserDefaults(suiteName: "me-pull-refresh-\(UUID().uuidString)"))
        let accountController = PostListSideMenuAccountController(
            currentAccountStore: CurrentAccountStore(userDefaults: defaults, storageKey: "account"),
            accountRefresher: GuestAccountRefresher()
        )
        let viewController = MeViewController(accountController: accountController)
        viewController.loadViewIfNeeded()
        let scrollView = try #require(viewController.view.subviews.compactMap { $0 as? UIScrollView }.first)
        let refreshControl = try #require(scrollView.refreshControl)
        #expect(refreshControl.allTargets.contains(viewController))

        // 游客下拉等账号刷新回来后也要及时收起，不能一直转圈
        refreshControl.beginRefreshing()
        refreshControl.sendActions(for: .valueChanged)
        let deadline = Date().addingTimeInterval(2)
        while refreshControl.isRefreshing, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(refreshControl.isRefreshing == false)
    }

    @Test func mePageShowsGuestStateWithLoginButtonAndEntries() async throws {
        let accountController = PostListSideMenuAccountController(
            currentAccountStore: CurrentAccountStore(storageKey: UUID().uuidString),
            accountRefresher: GuestAccountRefresher()
        )
        let viewController = MeViewController(accountController: accountController)
        viewController.loadViewIfNeeded()
        await accountController.refreshNow()
        let view = try #require(viewController.view)

        let loginButton = try #require(view.layoutTestButton(identifier: "me-login-button"))
        #expect(loginButton.isHidden == false)
        for identifier in ["me-discussions-row", "me-comments-row", "me-collections-row", "me-check-in-row", "me-recent-row", "me-probe-row", "me-mail-row"] {
            #expect(view.layoutTestView(identifier: identifier) != nil)
        }
        #expect(view.layoutTestView(identifier: "me-probe-row")?.accessibilityLabel == "探针")
        // 未签到 / 未登录时签到行显示“签到”胶囊
        #expect(view.layoutTestView(identifier: "me-check-in-row")?.accessibilityLabel == "每日签到，签到")
    }

    @Test func meProbeRowOpensProbeList() throws {
        let me = MeViewController()
        let navigation = UINavigationController(rootViewController: me)
        me.loadViewIfNeeded()
        let row = try #require(me.view.layoutTestView(identifier: "me-probe-row") as? UIControl)
        row.sendActions(for: .touchUpInside)
        #expect(navigation.viewControllers.last is ProbeMonitorViewController)
        #expect(navigation.viewControllers.last?.title == "探针")
    }

    @Test func meMailRowOpensMailHome() throws {
        let me = MeViewController()
        let navigation = UINavigationController(rootViewController: me)
        me.loadViewIfNeeded()
        #expect(me.view.layoutTestView(identifier: "me-mail-row")?.accessibilityLabel == "邮箱")
        let row = try #require(me.view.layoutTestView(identifier: "me-mail-row") as? UIControl)
        row.sendActions(for: .touchUpInside)
        #expect(navigation.viewControllers.last is SeekMailHomeViewController)
        #expect(navigation.viewControllers.last?.title == "邮箱")
    }

    @Test func mailTabCanBeAddedToTabBar() throws {
        let suite = "mail-tab-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppNavigationLayoutSettings(userDefaults: defaults)
        #expect(settings.tabItems.contains(.mail) == false)
        settings.setTabItems([.home, .mail, .notification, .me])

        let tabs = MainTabBarController(layoutSettings: AppNavigationLayoutSettings(userDefaults: defaults))
        _ = UINavigationController(rootViewController: tabs)
        tabs.select(.mail)
        let mail = try #require(tabs.selectedViewController as? SeekMailHomeViewController)
        #expect(tabs.navigationItem.title == "邮箱")
        #expect(mail.tabBarItem.image != nil)
    }

    @Test func meProfileCardHandlesTapsAnywhereExceptLoginButton() throws {
        let viewController = MeViewController()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()
        let card = try #require(viewController.view.layoutTestView(identifier: "me-profile-card") as? UIControl)
        let loginButton = try #require(viewController.view.layoutTestButton(identifier: "me-login-button"))

        // 头像、文字等非按钮区域都落到整卡
        #expect(card.hitTest(CGPoint(x: 20, y: card.bounds.midY), with: nil) === card)
        let loginCenter = loginButton.convert(CGPoint(x: loginButton.bounds.midX, y: loginButton.bounds.midY), to: card)
        #expect(card.hitTest(loginCenter, with: nil)?.isDescendant(of: loginButton) == true)
    }

    @Test func tabBarShowsNotificationUnreadBadge() throws {
        let tabBarController = MainTabBarController(layoutSettings: makeSettings())
        let viewControllers = try #require(tabBarController.viewControllers)
        let items: [UITabBarItem] = viewControllers.compactMap { $0.tabBarItem }
        #expect(items.map(\.title) == ["首页", "通知", "我的"])

        tabBarController.applyNotificationUnreadCount(NodeSeekNotificationUnreadCount(message: 0, atMe: 2, reply: 1, all: 3))
        #expect(items[1].badgeValue == "3")
        tabBarController.applyNotificationUnreadCount(NodeSeekNotificationUnreadCount(message: 0, atMe: 0, reply: 120, all: 120))
        #expect(items[1].badgeValue == "99+")
        tabBarController.applyNotificationUnreadCount(.zero)
        #expect(items[1].badgeValue == nil)
    }

    @Test func tabRootsPushOntoOuterNavigationStack() throws {
        let tabBarController = MainTabBarController(layoutSettings: makeSettings())
        let navigationController = UINavigationController(rootViewController: tabBarController)
        let meRoot = try #require(tabBarController.viewControllers?.last)
        tabBarController.select(.me)

        // Tab 根页面不再各包一层导航栈，二级页面推到外层，底栏随 Tab 界面一起被推走
        #expect(meRoot is UINavigationController == false)
        #expect(meRoot.navigationController === navigationController)
        meRoot.navigationController?.pushViewController(UIViewController(), animated: false)
        #expect(navigationController.viewControllers.count == 2)
        // 外层导航条显示选中 Tab 的标题和按钮
        #expect(tabBarController.navigationItem.title == "我的")
        #expect(tabBarController.navigationItem.rightBarButtonItems == meRoot.navigationItem.rightBarButtonItems)
    }

    @Test func tabItemsDefaultAndNormalizeStoredValues() throws {
        let settings = makeSettings()
        #expect(settings.tabItems == [.home, .notification, .me])

        var notificationCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: AppNavigationLayoutSettings.tabItemsDidChangeNotification,
            object: settings,
            queue: nil
        ) { _ in
            notificationCount += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 顺序错乱、重复、超出上限都会被纠正：首页在前、我的在后、最多 5 项
        settings.setTabItems([.me, .recent, .recent, .search, .home, .discussions, .collections])
        #expect(settings.tabItems == [.home, .recent, .search, .discussions, .me])
        settings.setTabItems([.home, .recent, .search, .discussions, .me])
        #expect(notificationCount == 1)

        settings.setTabItems([])
        #expect(settings.tabItems == [.home, .me])
    }

    @Test func tabBarFollowsTabItemsAndKeepsExistingStacks() throws {
        let settings = makeSettings()
        let tabBarController = MainTabBarController(layoutSettings: settings)
        let meRoot = try #require(tabBarController.viewControllers?.last)
        tabBarController.applyNotificationUnreadCount(NodeSeekNotificationUnreadCount(message: 0, atMe: 0, reply: 2, all: 2))
        tabBarController.select(.me)

        settings.setTabItems([.home, .recent, .notification, .me])
        let titles = tabBarController.viewControllers?.compactMap { $0.tabBarItem.title }
        #expect(titles == ["首页", "最近浏览", "通知", "我的"])
        // “我的”里正在看的页面不被重建，选中项不变
        #expect(tabBarController.viewControllers?.last === meRoot)
        #expect(tabBarController.selectedViewController === meRoot)
        #expect(tabBarController.viewControllers?[2].tabBarItem.badgeValue == "2")

        settings.setTabItems([.home, .me])
        #expect(tabBarController.viewControllers?.count == 2)
    }

    @Test func sessionChangeReplacesPrivateTabRootsAndKeepsSelection() throws {
        let settings = makeSettings()
        settings.setTabItems([.home, .collections, .comments, .notification, .me])
        let tabs = MainTabBarController(layoutSettings: settings)
        let before = try #require(tabs.viewControllers)
        tabs.selectedIndex = 1

        NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
        #expect(tabs.selectedViewController === before[1])
        NotificationCenter.default.post(name: .nodeSeekAccountSessionDidChange, object: nil)

        let after = try #require(tabs.viewControllers)
        #expect(after.count == before.count)
        #expect(after[0] === before[0])
        #expect(after[4] === before[4])
        for index in 1...3 { #expect(after[index] !== before[index]) }
        #expect(tabs.selectedViewController === after[1])
    }

    @Test func customizePageInSettingsAppliesChangesImmediately() throws {
        let settings = makeSettings()
        let viewController = TabBarCustomizeViewController(mode: .settings, settings: settings)
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        #expect(viewController.view.layoutTestButton(identifier: "tab-customize-start-button") == nil)
        #expect(viewController.view.layoutTestButton(identifier: "tab-customize-remove-home") == nil)
        #expect(viewController.view.layoutTestButton(identifier: "tab-customize-remove-me") == nil)

        try #require(viewController.view.layoutTestButton(identifier: "tab-customize-add-recent")).sendActions(for: .touchUpInside)
        #expect(settings.tabItems == [.home, .notification, .recent, .me])

        try #require(viewController.view.layoutTestButton(identifier: "tab-customize-remove-notification")).sendActions(for: .touchUpInside)
        #expect(settings.tabItems == [.home, .recent, .me])
    }

    @Test func customizePageStopsAtFiveItems() throws {
        let settings = makeSettings()
        settings.setTabItems([.home, .notification, .recent, .search, .me])
        let viewController = TabBarCustomizeViewController(mode: .settings, settings: settings)
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let addButton = try #require(viewController.view.layoutTestButton(identifier: "tab-customize-add-discussions"))
        #expect(addButton.tintColor == .tertiaryLabel)
        addButton.sendActions(for: .touchUpInside)
        #expect(settings.tabItems == [.home, .notification, .recent, .search, .me])
    }

    @Test func upgradeChooserGoesToCustomizeStepForTabs() throws {
        let settings = makeSettings()
        let chooser = LayoutChooserViewController(mode: .upgradePrompt, settings: settings)
        let navigationController = UINavigationController(rootViewController: chooser)
        chooser.loadViewIfNeeded()

        let startButton = try #require(chooser.view.layoutTestButton(identifier: "layout-chooser-start-button"))
        let tabsCard = try #require(chooser.view.layoutTestView(identifier: "layout-option-tabs") as? LayoutOptionCard)
        #expect(tabsCard.isSelected)
        #expect(startButton.configuration?.title == "下一步")

        startButton.sendActions(for: .touchUpInside)
        let customize = try #require(navigationController.viewControllers.last as? TabBarCustomizeViewController)
        // 进入第 2 步后仍可返回重新选择。
        #expect(settings.hasConfirmedChoice == false)

        customize.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        customize.view.layoutIfNeeded()
        try #require(customize.view.layoutTestButton(identifier: "tab-customize-add-collections")).sendActions(for: .touchUpInside)
        try #require(customize.view.layoutTestButton(identifier: "tab-customize-start-button")).sendActions(for: .touchUpInside)
        #expect(settings.layout == .tabs)
        #expect(settings.hasConfirmedChoice)
        #expect(settings.tabItems == [.home, .notification, .collections, .me])
    }

    @Test func customizeSkipUsesDefaultItems() throws {
        let settings = makeSettings()
        settings.setTabItems([.home, .search, .me])
        var finished: [MainTabItem]?
        let viewController = TabBarCustomizeViewController(mode: .onboarding, settings: settings)
        viewController.onFinish = { finished = $0 }
        viewController.loadViewIfNeeded()

        let skipItem = try #require(viewController.navigationItem.rightBarButtonItem)
        #expect(skipItem.title == "跳过")
        _ = skipItem.target?.perform(skipItem.action)
        #expect(finished == MainTabItem.defaultItems)
    }

    @Test func settingsChooserShowsTabItemsSummary() throws {
        let settings = makeSettings()
        settings.setTabItems([.home, .notification, .recent, .me])
        settings.setLayout(.tabs)
        let viewController = LayoutChooserViewController(mode: .settings, settings: settings)
        viewController.loadViewIfNeeded()
        viewController.beginAppearanceTransition(true, animated: false)
        viewController.endAppearanceTransition()

        let row = try #require(viewController.view.layoutTestView(identifier: "layout-tab-items-row"))
        #expect(row.accessibilityLabel == "底部栏，首页、通知、最近浏览、我的")
    }

    @Test func probeTabPersistsAndReusesRootAfterReordering() throws {
        let suite = "probe-tab-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppNavigationLayoutSettings(userDefaults: defaults)
        #expect(settings.tabItems.contains(.probe) == false)
        settings.setTabItems([.home, .probe, .notification, .me])
        let restored = AppNavigationLayoutSettings(userDefaults: defaults)
        #expect(restored.tabItems == [.home, .probe, .notification, .me])

        let tabs = MainTabBarController(layoutSettings: restored)
        let navigation = UINavigationController(rootViewController: tabs)
        tabs.select(.probe)
        let probe = try #require(tabs.selectedViewController as? ProbeMonitorViewController)
        #expect(probe.navigationController === navigation)
        #expect(tabs.navigationItem.title == "探针")
        #expect(probe.tabBarItem.image != nil)
        // 数据刷新后，外层导航栏必须拿到新菜单，而不是停留在旧按钮上。
        tabs.navigationItem.rightBarButtonItems = [UIBarButtonItem(title: "旧菜单", style: .plain, target: nil, action: nil)]
        probe.viewModel.onChange?()
        #expect(tabs.navigationItem.rightBarButtonItems == probe.navigationItem.rightBarButtonItems)
        restored.setTabItems([.home, .notification, .probe, .me])
        #expect(tabs.selectedViewController === probe)
        restored.setTabItems([.home, .notification, .me])
        #expect(tabs.viewControllers?.contains(where: { $0 is ProbeMonitorViewController }) == false)
    }

    private func makeSettings() -> AppNavigationLayoutSettings {
        let defaults = UserDefaults(suiteName: "app-navigation-layout-\(UUID().uuidString)")!
        return AppNavigationLayoutSettings(userDefaults: defaults)
    }
}

private extension UIView {
    func layoutTestView(identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let match = subview.layoutTestView(identifier: identifier) { return match }
        }
        return nil
    }

    func layoutTestButton(identifier: String) -> UIButton? {
        layoutTestView(identifier: identifier) as? UIButton
    }
}

private struct GuestAccountRefresher: CurrentAccountRefreshing {
    func cachedAccount() async -> AccountResponse? {
        nil
    }

    func refreshIfNeeded(force: Bool, maxAge: TimeInterval) async -> AccountResponse? {
        nil
    }
}
