//
//  SettingsViewControllerTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/2.
//

import Testing
import UIKit
import UserNotifications
@testable import nodeseek

@MainActor
struct SettingsViewControllerTests {
    @Test func settingsPageShowsCacheActionAndLogoutAtBottomWhenLoggedIn() async throws {
        try await withFileLoggingConfigIsolation {
            NodeSeekDebugConfig.enableFileLogging = false
            let defaults = try #require(UserDefaults(suiteName: "settings-account-\(UUID().uuidString)"))
            let accountStore = CurrentAccountStore(userDefaults: defaults, storageKey: "account")
            await accountStore.save(AccountResponse(displayName: "mistj", isLoggedIn: true))
            let categoryStore = makeCategoryPreferenceStore()
            let textSizeDefaults = try #require(UserDefaults(suiteName: "settings-text-size-\(UUID().uuidString)"))
            let textSizeSettings = AppTextSizeSettings(userDefaults: textSizeDefaults, storageKey: "text-size")
            let searchEntrySettings = makeSettingsPostListSearchEntrySettings()
            let imageDimmingDefaults = try #require(UserDefaults(suiteName: "settings-image-dimming-\(UUID().uuidString)"))
            let viewController = SettingsViewController(
                cacheManager: FakeSettingsCacheManager(cacheByteSize: 4_096),
                sessionManager: FakeSettingsSessionManager(),
                currentAccountStore: accountStore,
                buildInfo: .testFlightFixture,
                nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
                textSizeSettings: textSizeSettings,
                imageDimmingSettings: DetailImageDimmingSettings(userDefaults: imageDimmingDefaults),
                searchEntrySettings: searchEntrySettings,
                categoryPreferenceStore: categoryStore,
                pushAuthorizationStatusProvider: { .notDetermined },
                autoCheckInSummaryProvider: { "未开启" }
            )
            viewController.loadViewIfNeeded()
            viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            viewController.view.layoutIfNeeded()
            try await waitUntil { viewController.tableView.numberOfSections == 7 }

            let tableView = try #require(viewController.tableView)
            #expect(viewController.title == "设置")
            #expect((0..<7).map { tableView.numberOfRows(inSection: $0) } == [1, 4, 2, 2, 3, 2, 1])
            #expect((0..<7).map { tableView.dataSource?.tableView?(tableView, titleForHeaderInSection: $0) } == [
                "账号", "显示", "浏览", "通知与签到", "数据与服务", "其他", nil
            ])
            // 主页面就要说清 App 关闭时不会签到（#50）
            let alertsFooter = tableView.dataSource?.tableView?(tableView, titleForFooterInSection: 3)
            #expect(alertsFooter == "自动签到只在打开 App 时进行，App 关闭或在后台时不会签到。")

            try await waitUntil { settingsRow("settings-clear-cache-cell", in: viewController)?.value == "4 KB" }
            let expected: [(identifier: String, title: String, value: String?)] = [
                ("settings-text-size-cell", "字体大小", "标准"),
                ("settings-language-cell", "语言", AppLanguage.saved().title),
                ("settings-home-cell", "首页", nil),
                ("settings-posts-messages-cell", "帖子与私信", nil),
                ("settings-push-notification-cell", PushNotificationSettingsCopy.title, PushNotificationSettingsCopy.listSummary(for: .notDetermined)),
                ("settings-auto-check-in-cell", "自动签到 Beta", "未开启"),
                ("settings-nodeimage-authorization-cell", "NodeImage 图床", "未授权"),
                ("settings-clear-cache-cell", "缓存管理", "4 KB"),
                ("settings-debug-cell", "调试", nil),
                ("settings-about-cell", "关于", nil)
            ]
            for item in expected {
                let row = try #require(settingsRow(item.identifier, in: viewController), "\(item.identifier)")
                #expect(row.title == item.title)
                #expect(row.value == item.value)
                #expect(row.cell.accessoryType == .disclosureIndicator)
            }
            let logout = try #require(settingsRow("settings-logout-cell", in: viewController))
            #expect(logout.indexPath == IndexPath(row: 0, section: 6))
            #expect(logout.title == "退出登录")
            #expect(logout.content.textProperties.color == .systemRed)
            // 除退出登录外每行都有等宽图标，标题左边缘才能对齐
            for section in 0..<6 {
                for row in 0..<tableView.numberOfRows(inSection: section) {
                    let cell = viewController.tableView(tableView, cellForRowAt: IndexPath(row: row, section: section))
                    let content = try #require(cell.contentConfiguration as? UIListContentConfiguration)
                    #expect(content.image != nil)
                    #expect(content.imageProperties.reservedLayoutSize.width == SettingsCells.iconWidth)
                    #expect(content.imageProperties.tintColor == .label)
                }
            }
        }
    }

    @Test func rowRefreshStaysConsistentWhenAccountsChangeUnderneath() throws {
        let defaults = try #require(UserDefaults(suiteName: "settings-account-change-\(UUID().uuidString)"))
        let vaultStore = AccountVaultStore(userDefaults: defaults)
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            currentAccountStore: CurrentAccountStore(userDefaults: defaults, storageKey: "account"),
            accountVaultStore: vaultStore,
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        viewController.loadViewIfNeeded()
        viewController.tableView.layoutIfNeeded()
        #expect(viewController.tableView.numberOfSections == 5)

        let profileURL = try #require(URL(string: "https://www.nodeseek.com/space/1"))
        _ = vaultStore.upsert(SavedAccount(uid: 1, displayName: "mistj", profileURL: profileURL), setActive: false)
        NotificationCenter.default.post(name: CollectionFolderCloudSync.statusChanged, object: nil)
        #expect(viewController.tableView.numberOfSections == 5)

        viewController.viewWillAppear(false)
        #expect(viewController.tableView.numberOfSections == 6)
        #expect(settingsRow("settings-account-management-cell", in: viewController)?.indexPath.section == 0)

        // 反方向：在账号管理里移除最后一个账号，返回前恰好有单行刷新
        vaultStore.remove(uid: 1)
        NotificationCenter.default.post(name: CollectionFolderCloudSync.statusChanged, object: nil)
        #expect(viewController.tableView.numberOfSections == 6)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 1)

        NotificationCenter.default.post(name: AppTextSizeSettings.didChangeNotification, object: nil)
        #expect(viewController.tableView.numberOfSections == 5)
        #expect(settingsRow("settings-account-management-cell", in: viewController) == nil)
    }

    @Test func returningFromAccountManagementRefreshesLoginState() async throws {
        let defaults = try #require(UserDefaults(suiteName: "settings-login-refresh-\(UUID().uuidString)"))
        let accountStore = CurrentAccountStore(userDefaults: defaults, storageKey: "account")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            currentAccountStore: accountStore,
            accountVaultStore: AccountVaultStore(userDefaults: defaults),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        viewController.loadViewIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(settingsRow("settings-logout-cell", in: viewController) == nil)

        await accountStore.save(AccountResponse(displayName: "mistj", isLoggedIn: true))
        viewController.viewWillAppear(false)
        try await waitUntil { settingsRow("settings-logout-cell", in: viewController) != nil }
        #expect(settingsRow("settings-logout-cell", in: viewController) != nil)

        await accountStore.save(AccountResponse(displayName: "", isLoggedIn: false))
        viewController.viewWillAppear(false)
        try await waitUntil { settingsRow("settings-logout-cell", in: viewController) == nil }
        #expect(settingsRow("settings-logout-cell", in: viewController) == nil)
    }

    @Test func settingsPageHidesLogoutWhenNotLoggedIn() async throws {
        let defaults = try #require(UserDefaults(suiteName: "settings-account-\(UUID().uuidString)"))
        let accountStore = CurrentAccountStore(userDefaults: defaults, storageKey: "account")
        let vaultStore = AccountVaultStore(userDefaults: defaults)
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 4_096),
            sessionManager: FakeSettingsSessionManager(),
            currentAccountStore: accountStore,
            accountVaultStore: vaultStore,
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )

        viewController.loadViewIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(viewController.tableView.numberOfSections == 5)
        #expect(settingsRow("settings-logout-cell", in: viewController) == nil)
        #expect(settingsRow("settings-account-management-cell", in: viewController) == nil)
    }

    @Test func imageDimmingDefaultsOnAndLevelRowFollowsSwitch() throws {
        let suiteName = "settings-image-dimming-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = DetailImageDimmingSettings(userDefaults: defaults)
        let controller = AppearanceSettingsViewController(imageDimmingSettings: settings)
        controller.loadViewIfNeeded()
        let tableView = try #require(controller.tableView)
        let row = try #require(settingsRow("settings-image-dimming-cell", in: controller))
        let control = try #require(row.cell.accessoryView as? UISwitch)
        #expect(row.title == "图片变暗")
        #expect(control.isOn)
        #expect(tableView.numberOfRows(inSection: 1) == 2)

        let levelRow = try #require(settingsRow("settings-image-dimming-level-cell", in: controller))
        let levelControl = try #require(levelRow.cell.accessoryView as? UISegmentedControl)
        #expect(levelRow.title == "变暗程度")
        #expect(levelControl.numberOfSegments == 3)
        #expect(levelControl.selectedSegmentIndex == 1)
        levelControl.selectedSegmentIndex = 2
        levelControl.sendActions(for: .valueChanged)
        #expect(DetailImageDimmingSettings(userDefaults: defaults).level == .strong)

        control.isOn = false
        control.sendActions(for: .valueChanged)
        #expect(!DetailImageDimmingSettings(userDefaults: defaults).isEnabled)
        #expect(tableView.numberOfRows(inSection: 1) == 1)
        control.isOn = true
        control.sendActions(for: .valueChanged)
        #expect(DetailImageDimmingSettings(userDefaults: defaults).isEnabled)
        #expect(tableView.numberOfRows(inSection: 1) == 2)
        #expect(DetailImageDimmingSettings(userDefaults: defaults).level == .strong)
    }

    @Test func accountAgeSwitchDefaultsOffAndPersists() throws {
        let suite = "settings-account-age-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RegistrationIndexStore(defaults: defaults, file: nil, loader: { _ in
            throw URLError(.notConnectedToInternet)
        })
        let controller = SettingsPostsMessagesViewController(registrationStore: store)
        controller.loadViewIfNeeded()
        let row = try #require(settingsRow("settings-account-age-cell", in: controller))
        let toggle = try #require(row.cell.accessoryView as? UISwitch)
        #expect(!toggle.isOn)
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        #expect(RegistrationIndexStore(defaults: defaults).enabled)
        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        #expect(!store.enabled)
    }

    @Test func postSignatureDisplayDefaultsToEnabledWhenUnset() throws {
        let suiteName = "settings-signature-display-default-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let signatureSettings = PostSignatureDisplaySettings(userDefaults: defaults, storageKey: "show-signatures")

        #expect(defaults.object(forKey: "show-signatures") == nil)
        #expect(signatureSettings.showsSignatures == true)
    }

    @Test func directMessagePeerUnreadSwitchDefaultsOnAndPersists() throws {
        let suiteName = "settings-dm-peer-unread-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = DirectMessagePeerReadSettings(userDefaults: defaults, storageKey: "peer-unread")
        #expect(settings.showsPeerUnread == true)
        let controller = SettingsPostsMessagesViewController(
            peerReadSettings: settings
        )
        controller.loadViewIfNeeded()
        let row = try #require(settingsRow("settings-dm-peer-unread-cell", in: controller))
        let toggle = try #require(row.cell.accessoryView as? UISwitch)
        #expect(toggle.isOn)
        #expect(row.title == "显示对方未读")

        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        #expect(settings.showsPeerUnread == false)
        #expect(DirectMessagePeerReadSettings(userDefaults: defaults, storageKey: "peer-unread").showsPeerUnread == false)
    }

    @Test func clipboardLinkSwitchDefaultsOnAndPersists() throws {
        let suite = "settings-clipboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ClipboardLinkSettings(userDefaults: defaults)
        let controller = SettingsPostsMessagesViewController(clipboardSettings: settings)
        controller.loadViewIfNeeded()
        let row = try #require(settingsRow("settings-clipboard-link-cell", in: controller))
        let toggle = try #require(row.cell.accessoryView as? UISwitch)
        #expect(toggle.isOn)
        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        #expect(!ClipboardLinkSettings(userDefaults: defaults).isEnabled)
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        #expect(ClipboardLinkSettings(userDefaults: defaults).isEnabled)
    }

    @Test func replyPaginationSwitchDefaultsOnAndPersists() throws {
        let suiteName = "settings-reply-pagination-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = ReplyPaginationDisplaySettings(userDefaults: defaults, storageKey: "reply-pagination")
        #expect(settings.showsInlineBar == true)
        let controller = SettingsPostsMessagesViewController(
            replyPaginationSettings: settings
        )
        controller.loadViewIfNeeded()
        let row = try #require(settingsRow("settings-reply-pagination-cell", in: controller))
        let control = try #require(row.cell.accessoryView as? UISwitch)
        #expect(row.title == "主帖下方显示回复页码")
        #expect(control.isOn)

        control.isOn = false
        control.sendActions(for: .valueChanged)
        #expect(ReplyPaginationDisplaySettings(userDefaults: defaults, storageKey: "reply-pagination").showsInlineBar == false)
    }

    @Test func togglingSignatureDisplaySwitchPersistsPreference() throws {
        let suiteName = "settings-signature-display-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let signatureSettings = PostSignatureDisplaySettings(userDefaults: defaults, storageKey: "show-signatures")
        let viewController = SettingsPostsMessagesViewController(
            signatureDisplaySettings: signatureSettings
        )
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-post-signature-cell", in: viewController))
        let signatureSwitch = try #require(row.cell.accessoryView as? UISwitch)
        #expect(signatureSwitch.isOn == true)

        signatureSwitch.isOn = false
        signatureSwitch.sendActions(for: .valueChanged)

        #expect(signatureSettings.showsSignatures == false)
    }

    @Test func homeSortPreferencesPersistIndependentlyAndReflectExternalChanges() throws {
        let suite = "settings-sort-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PostListSortPreferenceStore(userDefaults: defaults)
        let controller = PostListSortSettingsViewController(store: store)
        controller.loadViewIfNeeded()
        let table = try #require(controller.tableView)
        #expect(table.tintColor == .label)
        #expect(table.accessibilityIdentifier == "settings-post-list-sort-table-view")
        let switchRow = controller.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        let toggle = try #require(switchRow.accessoryView as? UISwitch)
        #expect(toggle.accessibilityIdentifier == "settings-post-list-sort-show-switch")
        #expect(toggle.isOn)
        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        let postRow = IndexPath(row: 0, section: 1)
        controller.tableView(table, didSelectRowAt: postRow)
        let reopenedStore = PostListSortPreferenceStore(userDefaults: defaults)
        #expect(!reopenedStore.showsHomeControl)
        #expect(reopenedStore.sortMode == .postTime)
        #expect(controller.tableView(table, cellForRowAt: postRow).accessoryType == .checkmark)
        reopenedStore.sortMode = .replyTime
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        #expect(controller.tableView(table, cellForRowAt: postRow).accessoryType == .none)
        #expect(controller.tableView(table, cellForRowAt: IndexPath(row: 1, section: 1)).accessoryType == .checkmark)
    }

    @Test func settingsPageShowsHomeSortSummaryAndPushesSortSettingsWithInjectedStore() throws {
        let sortStore = InMemoryPostListSortPreferenceStore()
        sortStore.sortMode = .postTime
        let viewController = SettingsHomeViewController(
            sortPreferenceStore: sortStore
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-post-list-sort-cell", in: viewController))
        #expect(row.content.textProperties.color == ReadingColors.text)
        #expect(row.value == PostListSortMode.postTime.accessibilityTitle)
        #expect(row.cell.accessoryType == .disclosureIndicator)

        try selectSettingsRow("settings-post-list-sort-cell", in: viewController)
        let pushed = try #require(navigationController.topViewController as? PostListSortSettingsViewController)
        pushed.loadViewIfNeeded()
        let pushedTable = try #require(pushed.tableView)
        pushed.tableView(pushedTable, didSelectRowAt: IndexPath(row: 1, section: 1))
        #expect(sortStore.sortMode == .replyTime)

        viewController.viewWillAppear(false)
        let refreshed = try #require(settingsRow("settings-post-list-sort-cell", in: viewController))
        #expect(refreshed.value == PostListSortMode.replyTime.accessibilityTitle)
    }

    @Test func postListSearchEntryDefaultsToEnabledWhenUnset() throws {
        let suiteName = "settings-home-search-entry-default-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let searchEntrySettings = PostListSearchEntrySettings(userDefaults: defaults, storageKey: "home-search-entry")

        #expect(defaults.object(forKey: "home-search-entry") == nil)
        #expect(searchEntrySettings.showsTopSearchEntry == true)
    }

    @Test func togglingPostListSearchEntrySwitchPersistsPreferenceAndPostsNotification() throws {
        let suiteName = "settings-home-search-entry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let searchEntrySettings = PostListSearchEntrySettings(userDefaults: defaults, storageKey: "home-search-entry")
        let viewController = SettingsHomeViewController(
            searchEntrySettings: searchEntrySettings
        )
        var notificationCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PostListSearchEntrySettings.didChangeNotification,
            object: searchEntrySettings,
            queue: nil
        ) { _ in
            notificationCount += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-home-search-entry-cell", in: viewController))
        #expect(row.title == "搜索入口")
        let searchEntrySwitch = try #require(row.cell.accessoryView as? UISwitch)
        #expect(searchEntrySwitch.isOn == true)

        searchEntrySwitch.isOn = false
        searchEntrySwitch.sendActions(for: .valueChanged)

        #expect(searchEntrySettings.showsTopSearchEntry == false)
        #expect(defaults.object(forKey: "home-search-entry") as? Bool == false)
        #expect(notificationCount == 1)
    }

    @Test func textSizeSliderPersistsOffsetAndUpdatesPreview() throws {
        let suiteName = "settings-text-size-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let textSizeSettings = AppTextSizeSettings(userDefaults: defaults, storageKey: "text-size")
        let viewController = SettingsTextSizeViewController(textSizeSettings: textSizeSettings)
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let adjustmentCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ) as? SettingsTextSizeAdjustmentCell)
        let previewCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 0)
        ) as? SettingsTextSizePreviewCell)

        adjustmentCell.slider.value = 2
        adjustmentCell.slider.sendActions(for: .valueChanged)
        previewCell.configure(pointOffset: textSizeSettings.pointOffset)

        #expect(textSizeSettings.pointOffset == 2)
        #expect(previewCell.debugListTitleFont?.pointSize == 19)
        #expect(previewCell.debugCommentBodyFont?.pointSize == 19)
    }

    @Test func selectingTextSizePushesTextSizeSettingsScreen() throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-text-size-cell", in: viewController)

        #expect(navigationController.topViewController is SettingsTextSizeViewController)
    }

    @Test func textSizePreviewCellRecalculatesFlexibleHeightForLargeFont() {
        let cell = SettingsTextSizePreviewCell(style: .default, reuseIdentifier: nil)
        cell.bounds = CGRect(x: 0, y: 0, width: 390, height: 1)
        cell.contentView.bounds = CGRect(x: 0, y: 0, width: 390, height: 1)

        cell.configure(pointOffset: 0)
        let standardHeight = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: 390, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height

        cell.configure(pointOffset: AppTextSizeSettings.maximumPointOffset)
        let largeHeight = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: 390, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height

        #expect(largeHeight > standardHeight)
        #expect(cell.debugCommentActionNumberOfLines == 0)
    }

    @Test func textSizeSettingsUsesExpandedAdjustmentRange() {
        #expect(AppTextSizeSettings.normalizedPointOffset(-100) == -4)
        #expect(AppTextSizeSettings.normalizedPointOffset(100) == 8)
        #expect(AppTextSizeSettings.displayText(for: 8) == "+8")
    }

    @Test func settingsPageShowsSpecialFollowCountAndPushesKeywordList() throws {
        let store = makeSpecialFollowStore()
        try store.save(keyword: "NodeImage")
        try store.save(keyword: "mist", colorHex: "#34C759")
        let viewController = SettingsHomeViewController(
            specialFollowKeywordStore: store
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-special-follow-cell", in: viewController))
        #expect(row.title == "特别关注")
        #expect(row.value == "2 个关键字")
        #expect(row.cell.accessoryType == .disclosureIndicator)

        try selectSettingsRow("settings-special-follow-cell", in: viewController)

        #expect(navigationController.topViewController is SpecialFollowKeywordsViewController)
    }

    @Test func settingsPageShowsPostCategoryPreferencesSummaryAndPushesEditor() throws {
        let categoryStore = makeCategoryPreferenceStore()
        categoryStore.hideCategory(.tech)
        let viewController = SettingsHomeViewController(
            categoryPreferenceStore: categoryStore
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-post-category-preferences-cell", in: viewController))
        #expect(row.title == "分类")
        #expect(row.value == "显示 15 个，隐藏 1 个")
        #expect(row.cell.accessoryType == .disclosureIndicator)

        try selectSettingsRow("settings-post-category-preferences-cell", in: viewController)

        #expect(navigationController.topViewController is PostCategoryPreferencesViewController)
    }

    @Test func homeSettingsRefreshCategorySummaryWhenReturning() throws {
        let categoryStore = makeCategoryPreferenceStore()
        let viewController = SettingsHomeViewController(categoryPreferenceStore: categoryStore)
        viewController.loadViewIfNeeded()
        viewController.viewWillAppear(false)
        #expect(settingsRow("settings-post-category-preferences-cell", in: viewController)?.value == "16 个")

        categoryStore.hideCategory(.tech)
        viewController.viewWillAppear(false)
        #expect(settingsRow("settings-post-category-preferences-cell", in: viewController)?.value == "显示 15 个，隐藏 1 个")
    }

    @Test func selectingGroupedRowsPushesSubpagesWithInjectedStores() throws {
        let sortStore = InMemoryPostListSortPreferenceStore()
        sortStore.sortMode = .postTime
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
            sortPreferenceStore: sortStore
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-home-cell", in: viewController)
        let home = try #require(navigationController.topViewController as? SettingsHomeViewController)
        home.loadViewIfNeeded()
        #expect(settingsRow("settings-post-list-sort-cell", in: home)?.value == PostListSortMode.postTime.accessibilityTitle)

        navigationController.popViewController(animated: false)
        try selectSettingsRow("settings-posts-messages-cell", in: viewController)
        #expect(navigationController.topViewController is SettingsPostsMessagesViewController)

        navigationController.popViewController(animated: false)
        try selectSettingsRow("settings-appearance-cell", in: viewController)
        #expect(navigationController.topViewController is AppearanceSettingsViewController)
    }

    @Test func selectingAboutPushesAboutScreen() throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            buildInfo: .testFlightFixture,
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-about-cell", in: viewController)

        #expect(navigationController.topViewController is SettingsAboutViewController)
    }

    @Test func aboutScreenShowsBuildInfo() throws {
        let viewController = SettingsAboutViewController(buildInfo: .testFlightFixture, showsWhatsNew: true)
        viewController.loadViewIfNeeded()

        #expect(viewController.title == "关于")
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 7)

        let appVersionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let whatsNewCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 0)
        ))
        let buildNumberCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 2, section: 0)
        ))
        let gitCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 3, section: 0)
        ))
        let repositoryCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 4, section: 0)
        ))
        let workflowCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 5, section: 0)
        ))
        let githubCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 6, section: 0)
        ))

        #expect(appVersionCell.textLabel?.text == "版本")
        #expect(appVersionCell.detailTextLabel?.text == "1.0.1")
        #expect(whatsNewCell.textLabel?.text == "新功能")
        #expect(buildNumberCell.textLabel?.text == "Build")
        #expect(buildNumberCell.detailTextLabel?.text == "42")
        #expect(gitCell.textLabel?.text == "Git")
        #expect(gitCell.detailTextLabel?.text == "abcdef1")
        #expect(repositoryCell.textLabel?.text == "仓库")
        #expect(repositoryCell.detailTextLabel?.text == "https://github.com/tyrad/nodeseek")
        #expect(repositoryCell.accessoryType == .disclosureIndicator)
        #expect(workflowCell.textLabel?.text == "Workflow")
        #expect(workflowCell.detailTextLabel?.text == "TestFlight #25443881348")
        #expect(githubCell.textLabel?.text == "GitHub")
        #expect(githubCell.detailTextLabel?.text == "https://github.com/tyrad/nodeseek/actions/runs/25443881348")
    }

    @Test func aboutScreenHidesWhatsNewWithoutContent() throws {
        let viewController = SettingsAboutViewController(buildInfo: .testFlightFixture, showsWhatsNew: false)
        viewController.loadViewIfNeeded()

        #expect(viewController.tableView.numberOfRows(inSection: 0) == 6)
        let secondCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 0)
        ))
        #expect(secondCell.textLabel?.text == "Build")
    }

    @Test func selectingAutoCheckInPushesModuleSettingsScreen() throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-auto-check-in-cell", in: viewController)

        #expect(navigationController.topViewController is AutoCheckInSettingsViewController)
    }

    @Test func selectingPushNotificationPushesSettingsScreen() throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-push-notification-cell", in: viewController)

        #expect(navigationController.topViewController is PushNotificationSettingsViewController)
    }

    @Test func settingsPageShowsClosedPushNotificationSummaryWhenDenied() async throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
            pushAuthorizationStatusProvider: { .denied }
        )
        viewController.loadViewIfNeeded()
        try await waitUntil {
            settingsRow("settings-push-notification-cell", in: viewController)?.value == "系统已关闭"
        }
    }

    @Test func returningToSettingsRefreshesAutoCheckInSummary() throws {
        let summary = AutoCheckInSummaryBox("未开启")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
            autoCheckInSummaryProvider: { summary.value }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
        }
        viewController.loadViewIfNeeded()
        viewController.view.frame = window.bounds
        viewController.view.layoutIfNeeded()
        #expect(settingsRow("settings-auto-check-in-cell", in: viewController)?.value == "未开启")

        summary.value = "已开启 · 试试手气"
        viewController.viewWillAppear(false)
        let indexPath = try #require(settingsRow("settings-auto-check-in-cell", in: viewController)).indexPath
        viewController.tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
        viewController.tableView.layoutIfNeeded()
        let visibleCell = try #require(viewController.tableView.cellForRow(at: indexPath))
        #expect((visibleCell.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "已开启 · 试试手气")
    }

    @Test func specialFollowKeywordListEditsAndDeletesKeywords() throws {
        let store = makeSpecialFollowStore()
        let viewController = SpecialFollowKeywordsViewController(store: store)
        viewController.loadViewIfNeeded()

        #expect(viewController.title == "特别关注")
        try viewController.saveKeywordForTesting(keyword: "NodeImage", colorHex: "#34C759")

        #expect(viewController.tableView.numberOfRows(inSection: 0) == 1)
        let cell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        #expect(cell.textLabel?.text == "NodeImage")
        #expect(cell.detailTextLabel?.text == "#34C759")
        #expect(cell.imageView?.image?.renderingMode == .alwaysOriginal)
        let footerText = viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 0
        )
        #expect(footerText?.contains("滑动删除") == true)

        try viewController.saveKeywordForTesting(keyword: "nodeimage", colorHex: "#007AFF")
        #expect(store.keywords == [
            SpecialFollowKeyword(keyword: "nodeimage", colorHex: "#007AFF")
        ])

        viewController.deleteKeywordForTesting(keyword: "nodeimage")
        #expect(store.keywords.isEmpty)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 0)
    }

    @Test func selectingCacheRowOpensStorageAnalysisWithoutClearing() async throws {
        let cacheManager = FakeSettingsCacheManager(cacheByteSize: 4_096)
        let viewController = SettingsViewController(
            cacheManager: cacheManager,
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
            confirmsActionsImmediately: true
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-clear-cache-cell", in: viewController)
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(navigationController.topViewController is StorageAnalysisViewController)
        #expect(cacheManager.clearCount == 0)
    }

    @Test func storageAnalysisListsUsageAndClearsWithoutLoggingOut() async throws {
        let cacheManager = FakeSettingsCacheManager(usage: StorageUsage(
            items: [
                StorageUsageItem(kind: .postImages, bytes: 3_000_000),
                StorageUsageItem(kind: .postThumbnails, bytes: 1_000_000),
                StorageUsageItem(kind: .avatars, bytes: 0),
                StorageUsageItem(kind: .otherImages, bytes: 0),
                StorageUsageItem(kind: .webPages, bytes: 2_000_000)
            ],
            logBytes: 5_000
        ))
        var clearedCallbackCount = 0
        let sessionManager = FakeSettingsSessionManager()
        let viewController = StorageAnalysisViewController(
            cacheManager: cacheManager,
            confirmsActionsImmediately: true,
            onCacheCleared: { clearedCallbackCount += 1 }
        )
        viewController.loadViewIfNeeded()
        try await waitUntil { viewController.tableView.numberOfRows(inSection: 1) == 1 }
        let tableView = viewController.tableView!

        #expect(tableView.numberOfRows(inSection: 0) == StorageUsageItem.Kind.allCases.count)
        let firstRow = try #require(tableView.dataSource?.tableView(tableView, cellForRowAt: IndexPath(row: 0, section: 0)))
        #expect(firstRow.accessibilityLabel?.contains("帖子原图") == true)
        #expect((firstRow.accessoryView as? UILabel)?.text == ByteCountFormatter.string(fromByteCount: 3_000_000, countStyle: .file))
        let footer = viewController.tableView(tableView, titleForFooterInSection: 0)
        #expect(footer?.contains(ByteCountFormatter.string(fromByteCount: 6_000_000, countStyle: .file)) == true)

        tableView.delegate?.tableView?(tableView, didSelectRowAt: IndexPath(row: 0, section: 2))
        try await waitUntil { cacheManager.clearCount == 1 && clearedCallbackCount == 1 }

        #expect(sessionManager.logoutCount == 0)
        // 清除后日志仍保留，缓存合计归零。
        #expect(tableView.numberOfRows(inSection: 1) == 1)
        let zero = ByteCountFormatter.string(fromByteCount: 0, countStyle: .file)
        #expect(viewController.tableView(tableView, titleForFooterInSection: 0)?.contains(zero) == true)
    }

    @Test func selectingLogoutLogsOutAndRunsCallback() async throws {
        let cacheManager = FakeSettingsCacheManager(cacheByteSize: 4_096)
        let sessionManager = FakeSettingsSessionManager()
        let defaults = try #require(UserDefaults(suiteName: "settings-account-\(UUID().uuidString)"))
        let accountStore = CurrentAccountStore(userDefaults: defaults, storageKey: "account")
        await accountStore.save(AccountResponse(displayName: "mistj", isLoggedIn: true))
        var logoutCallbackCount = 0
        let viewController = SettingsViewController(
            cacheManager: cacheManager,
            sessionManager: sessionManager,
            currentAccountStore: accountStore,
            accountVaultStore: AccountVaultStore(userDefaults: defaults),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(),
            confirmsActionsImmediately: true,
            onLogout: {
                logoutCallbackCount += 1
            }
        )
        viewController.loadViewIfNeeded()
        try await waitUntil { viewController.tableView.numberOfSections == 7 }

        try selectSettingsRow("settings-logout-cell", in: viewController)
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(cacheManager.clearCount == 0)
        #expect(sessionManager.logoutCount == 1)
        #expect(logoutCallbackCount == 1)
    }

    @Test func selectingDebugPushesDebugSettingsScreen() throws {
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore()
        )
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-debug-cell", in: viewController)

        #expect(navigationController.topViewController is SettingsDebugViewController)
    }

    @Test func selectingDebugRowsRunsDebugCallbacks() throws {
        var logFileTapCount = 0
        var detailTestTapCount = 0
        let viewController = SettingsDebugViewController(
            onLogFile: {
                logFileTapCount += 1
            },
            onDetailTest: {
                detailTestTapCount += 1
            }
        )
        viewController.loadViewIfNeeded()

        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 1, section: 0)
        )
        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 2, section: 0)
        )

        #expect(logFileTapCount == 1)
        #expect(detailTestTapCount == 1)
    }

    @Test func selectingDetailTestKeepsSettingsOnNavigationStack() throws {
        var detailTestTapCount = 0
        let rootViewController = UIViewController()
        let viewController = SettingsDebugViewController(
            onDetailTest: {
                detailTestTapCount += 1
            }
        )
        let navigationController = UINavigationController(rootViewController: rootViewController)
        navigationController.pushViewController(viewController, animated: false)
        viewController.loadViewIfNeeded()

        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 2, section: 0)
        )

        #expect(detailTestTapCount == 1)
        #expect(navigationController.viewControllers == [rootViewController, viewController])
    }

    @Test func selectingDebugLinksPushesDebugListFromSettings() throws {
        let viewController = SettingsDebugViewController()
        let navigationController = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()

        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 3, section: 0)
        )

        #expect(navigationController.viewControllers.count == 2)
        #expect(navigationController.topViewController is PostDetailDebugLinksViewController)
    }

    @Test func detailDebugLinksListShowsFixedCasesAndReturnsSelectedTarget() throws {
        var selectedTarget: PostDetailTestTarget?
        let viewController = PostDetailDebugLinksViewController { target, _ in
            selectedTarget = target
        }
        viewController.loadViewIfNeeded()

        #expect(viewController.title == "调试链接")
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 2)

        let quoteCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let svgCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 0)
        ))

        #expect(quoteCell.textLabel?.text == "qute嵌套")
        #expect(quoteCell.detailTextLabel?.text == "https://www.nodeseek.com/post-720543-1")
        #expect(svgCell.textLabel?.text == "svg兼容问题")
        #expect(svgCell.detailTextLabel?.text == "https://www.nodeseek.com/post-720369-1")

        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 1, section: 0)
        )

        #expect(selectedTarget?.post.id == "720369")
        #expect(selectedTarget?.page == 1)
    }

    @Test func togglingFileLoggingSwitchUpdatesRuntimeConfig() async throws {
        try await withFileLoggingConfigIsolation {
            NodeSeekDebugConfig.enableFileLogging = false
            let viewController = SettingsDebugViewController()
            viewController.loadViewIfNeeded()

            let cell = try #require(viewController.tableView.dataSource?.tableView(
                viewController.tableView,
                cellForRowAt: IndexPath(row: 0, section: 0)
            ))
            let loggingSwitch = try #require(cell.accessoryView as? UISwitch)
            loggingSwitch.isOn = true
            loggingSwitch.sendActions(for: .valueChanged)

            #expect(NodeSeekDebugConfig.enableFileLogging == true)
        }
    }

    @Test func nodeImageCellShowsAuthorizedStateWhenAPIKeyExists() throws {
        let nodeImageAPIKeyStore = FakeNodeImageAPIKeyStore()
        nodeImageAPIKeyStore.save(apiKey: "nodeimage-key")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: nodeImageAPIKeyStore
        )
        viewController.loadViewIfNeeded()

        let row = try #require(settingsRow("settings-nodeimage-authorization-cell", in: viewController))

        #expect(row.value == "已授权")
        #expect(row.content.textProperties.color == ReadingColors.text)
    }

    @Test func selectingNodeImageAuthorizationStoresAPIKeyAndRefreshesCell() throws {
        let nodeImageAPIKeyStore = FakeNodeImageAPIKeyStore()
        let authorizationPresenter = FakeNodeImageAuthorizationPresenter(apiKeyToReturn: "new-nodeimage-key")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: nodeImageAPIKeyStore,
            nodeImageAuthorizationPresenter: authorizationPresenter,
            confirmsActionsImmediately: true
        )
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-nodeimage-authorization-cell", in: viewController)

        #expect(authorizationPresenter.presentCount == 1)
        #expect(nodeImageAPIKeyStore.apiKey() == "new-nodeimage-key")
        let row = try #require(settingsRow("settings-nodeimage-authorization-cell", in: viewController))
        #expect(row.value == "已授权")
    }

    @Test func selectingNodeImageAuthorizationDoesNotShowSuccessAlertAfterSavingAPIKey() throws {
        let nodeImageAPIKeyStore = FakeNodeImageAPIKeyStore()
        let authorizationPresenter = FakeNodeImageAuthorizationPresenter(apiKeyToReturn: "new-nodeimage-key")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: nodeImageAPIKeyStore,
            nodeImageAuthorizationPresenter: authorizationPresenter
        )
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-nodeimage-authorization-cell", in: viewController)

        #expect(nodeImageAPIKeyStore.apiKey() == "new-nodeimage-key")
        #expect(viewController.presentedViewController == nil)
    }

    @Test func selectingCancelNodeImageAuthorizationClearsAPIKeyAndRefreshesCell() throws {
        let nodeImageAPIKeyStore = FakeNodeImageAPIKeyStore()
        nodeImageAPIKeyStore.save(apiKey: "nodeimage-key")
        let viewController = SettingsViewController(
            cacheManager: FakeSettingsCacheManager(cacheByteSize: 0),
            sessionManager: FakeSettingsSessionManager(),
            nodeImageAPIKeyStore: nodeImageAPIKeyStore,
            confirmsActionsImmediately: true
        )
        viewController.loadViewIfNeeded()

        try selectSettingsRow("settings-nodeimage-authorization-cell", in: viewController)

        #expect(nodeImageAPIKeyStore.clearCount == 1)
        #expect(nodeImageAPIKeyStore.apiKey() == nil)
        let row = try #require(settingsRow("settings-nodeimage-authorization-cell", in: viewController))
        #expect(row.value == "未授权")
    }

    @Test func logoutCleansSessionAgainAtLaunchUnlessLoginSucceeded() async throws {
        let nodeImageAPIKeyStore = FakeNodeImageAPIKeyStore()
        nodeImageAPIKeyStore.save(apiKey: "nodeimage-key")
        let defaults = try #require(UserDefaults(suiteName: "settings-session-\(UUID().uuidString)"))
        let accountStore = CurrentAccountStore(userDefaults: defaults, storageKey: "account")
        let cookieStorage = try #require(URLSessionConfiguration.ephemeral.httpCookieStorage)
        let manager = DefaultSettingsSessionManager(
            cookieBridge: CookieBridge(
                webCookieStore: FakeWebCookieStore(),
                urlCookieStorage: cookieStorage,
                allowedDomains: []
            ),
            currentAccountStore: accountStore,
            nodeImageAPIKeyStore: nodeImageAPIKeyStore,
            defaults: defaults
        )

        #expect(manager.startPendingCleanup() == nil)
        await manager.logout()
        // 退出登录不清空全局共用的 NodeImage API Key。
        #expect(nodeImageAPIKeyStore.clearCount == 0)
        #expect(nodeImageAPIKeyStore.apiKey() == "nodeimage-key")

        let member = AccountResponse(displayName: "测试账号", isLoggedIn: true)
        await accountStore.save(AccountResponse(displayName: "游客", isLoggedIn: false))
        let cleanup = try #require(manager.startPendingCleanup())
        await cleanup.value
        #expect(await accountStore.snapshot() == nil)
        #expect(manager.startPendingCleanup() == nil)

        await manager.logout()
        await accountStore.save(member)
        #expect(manager.startPendingCleanup() == nil)
        #expect(await accountStore.snapshot()?.account == member)
    }
}

private extension SettingsBuildInfo {
    static let testFlightFixture = SettingsBuildInfo(
        appVersion: "1.0.1",
        buildNumber: "42",
        gitSHA: "abcdef1234567890",
        workflowName: "TestFlight",
        githubRunID: "25443881348",
        githubRunURL: URL(string: "https://github.com/tyrad/nodeseek/actions/runs/25443881348")
    )
}

private func makeSpecialFollowStore() -> SpecialFollowKeywordStore {
    let suiteName = "settings-special-follow-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return SpecialFollowKeywordStore(userDefaults: defaults, storageKey: "keywords")
}

private func makeCategoryPreferenceStore() -> PostCategoryPreferenceStore {
    let suiteName = "settings-category-preferences-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return PostCategoryPreferenceStore(userDefaults: defaults, storageKey: "categories")
}

private struct SettingsRowSnapshot {
    let indexPath: IndexPath
    let cell: UITableViewCell
    let content: UIListContentConfiguration
    var title: String? { content.text }
    var value: String? { content.secondaryText }
}

/// 按标识查找行，分组和顺序调整时不用逐个改测试里的行号。
@MainActor
private func settingsRow(_ identifier: String, in viewController: UITableViewController) -> SettingsRowSnapshot? {
    guard let tableView = viewController.tableView else { return nil }
    for section in 0..<tableView.numberOfSections {
        for row in 0..<tableView.numberOfRows(inSection: section) {
            let indexPath = IndexPath(row: row, section: section)
            let cell = viewController.tableView(tableView, cellForRowAt: indexPath)
            guard cell.accessibilityIdentifier == identifier,
                  let content = cell.contentConfiguration as? UIListContentConfiguration else { continue }
            return SettingsRowSnapshot(indexPath: indexPath, cell: cell, content: content)
        }
    }
    return nil
}

@MainActor
private func selectSettingsRow(_ identifier: String, in viewController: UITableViewController) throws {
    let row = try #require(settingsRow(identifier, in: viewController))
    viewController.tableView(viewController.tableView, didSelectRowAt: row.indexPath)
}

@MainActor
private func withFileLoggingConfigIsolation(_ body: () async throws -> Void) async throws {
    try await FileLoggingTestGate.shared.withExclusiveAccess {
        let previousFileLogging = NodeSeekDebugConfig.enableFileLogging
        let previousAvatarLogging = NodeSeekDebugConfig.enableAvatarImageLogs
        defer {
            NodeSeekDebugConfig.enableFileLogging = previousFileLogging
            NodeSeekDebugConfig.enableAvatarImageLogs = previousAvatarLogging
        }
        try await body()
    }
}

private func makeSettingsPostListSearchEntrySettings() -> PostListSearchEntrySettings {
    let suiteName = "settings-post-list-search-entry-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return PostListSearchEntrySettings(userDefaults: defaults, storageKey: "shows-top-search-entry")
}

@MainActor
private final class AutoCheckInSummaryBox {
    var value: String

    init(_ value: String) {
        self.value = value
    }
}

@MainActor
private final class FakeSettingsCacheManager: SettingsCacheManaging {
    private(set) var clearCount = 0
    private var usage: StorageUsage

    init(cacheByteSize: UInt64) {
        usage = StorageUsage(items: [StorageUsageItem(kind: .postImages, bytes: cacheByteSize)], logBytes: 0)
    }

    init(usage: StorageUsage) {
        self.usage = usage
    }

    func storageUsage() async -> StorageUsage {
        usage
    }

    func clearPreservingCookies() async throws {
        clearCount += 1
        usage.items = usage.items.map { StorageUsageItem(kind: $0.kind, bytes: 0) }
    }
}

@MainActor
private final class FakeSettingsSessionManager: SettingsSessionManaging {
    private(set) var logoutCount = 0

    func logout() async {
        logoutCount += 1
    }
}

final class FakeNodeImageAPIKeyStore: NodeImageAPIKeyStoring {
    private(set) var clearCount = 0
    private var storedAPIKey: String?

    func apiKey() -> String? {
        storedAPIKey
    }

    func save(apiKey: String) {
        storedAPIKey = apiKey
    }

    func clear() {
        clearCount += 1
        storedAPIKey = nil
    }
}

@MainActor
private final class FakeNodeImageAuthorizationPresenter: NodeImageAuthorizationPresenting {
    private(set) var presentCount = 0
    private let apiKeyToReturn: String

    init(apiKeyToReturn: String) {
        self.apiKeyToReturn = apiKeyToReturn
    }

    func presentAuthorization(
        from presentingViewController: UIViewController,
        onAPIKey: @escaping @MainActor (String) -> Void
    ) {
        presentCount += 1
        onAPIKey(apiKeyToReturn)
    }
}

@MainActor
private final class FakeWebCookieStore: WebCookieStore {
    func allCookies() async -> [HTTPCookie] {
        []
    }

    func setCookie(_ cookie: HTTPCookie) async {}

    func deleteCookie(_ cookie: HTTPCookie) async {}
}

@MainActor
private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping @MainActor () -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
}
