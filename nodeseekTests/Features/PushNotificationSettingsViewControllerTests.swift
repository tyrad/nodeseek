import Testing
import UIKit
import UserNotifications
@testable import nodeseek

@MainActor
struct PushNotificationSettingsViewControllerTests {
    @Test func screenShowsPermissionTokenAndNsApnsSections() throws {
        let viewController = makeViewController(authorizationStatus: .notDetermined)
        viewController.loadViewIfNeeded()

        #expect(viewController.title == "推送通知")
        #expect(viewController.tableView.numberOfSections == 4)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 1)
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 2)
        #expect(viewController.tableView.numberOfRows(inSection: 2) == 3)
        #expect(viewController.tableView.numberOfRows(inSection: 3) == 1)
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 0
        ) == "使用步骤")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 1
        ) == "系统权限")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 2
        ) == "Device Token")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 3
        ) == "ns-apns")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 1
        ) == "不会在打开本页时弹窗，只有点「开启通知」才会向系统申请。")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 2
        ) == "复制后粘贴到 ns-apns 设置页的 Device Token。换机或重装后需要重新获取。")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 3
        ) == "本 App 不托管推送。部署完成后，把上方 Token 填进 ns-apns 设置页。")

        let stepsCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))
        let enableCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 1)
        ))
        let tokenCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let fetchCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        let copyCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 2, section: 2)
        ))
        let githubCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))

        #expect(stepsCell.textLabel?.text == PushNotificationSettingsCopy.setupSteps)
        #expect(stepsCell.selectionStyle == .none)
        #expect(statusCell.textLabel?.text == "当前状态")
        #expect(statusCell.detailTextLabel?.text == "尚未开启")
        #expect(enableCell.textLabel?.text == "开启通知")
        #expect(enableCell.detailTextLabel?.text == "允许显示横幅、声音和标记")
        #expect(tokenCell.textLabel?.text == "当前 Token")
        #expect(tokenCell.detailTextLabel?.text == "还没有，请先开启通知")
        #expect(fetchCell.textLabel?.text == "获取 Token")
        #expect(fetchCell.detailTextLabel?.text == "注册本机，成功后显示在上方")
        #expect(copyCell.textLabel?.text == "复制 Token")
        #expect(copyCell.detailTextLabel?.text == "还没有可复制的内容")
        #expect(githubCell.textLabel?.text == "GitHub")
        #expect(githubCell.detailTextLabel?.text == "https://github.com/tyrad/ns-apns")
        #expect(githubCell.accessoryType == .disclosureIndicator)
    }

    @Test func deniedStatusReplacesEnableRowWithSystemSettings() throws {
        let viewController = makeViewController(authorizationStatus: .denied)
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.denied)

        #expect(viewController.tableView.numberOfRows(inSection: 1) == 2)
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))
        let settingsCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 1)
        ))
        #expect(statusCell.detailTextLabel?.text == "已关闭")
        #expect(settingsCell.textLabel?.text == "前往系统设置")
        #expect(settingsCell.detailTextLabel?.text == "通知已被关闭，需要在系统设置中重新打开")
    }

    @Test func authorizedWithoutTokenDoesNotPromptToEnableNotifications() throws {
        let viewController = makeViewController(authorizationStatus: .authorized)
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.authorized)

        let tokenCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        #expect(tokenCell.detailTextLabel?.text == "通知已开启，点击下方「获取 Token」向系统获取")
    }

    @Test func fetchingTokenShowsProgressAndToastsForNewSameAndError() throws {
        let suiteName = "push-notification-fetch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = PushNotificationTokenStore(defaults: defaults)
        var registerCount = 0
        let viewController = PushNotificationSettingsViewController(
            tokenStore: store,
            authorizationStatusProvider: { .authorized },
            registerRemoteNotificationsAction: { registerCount += 1 }
        )
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.authorized)

        viewController.triggerFetchTokenForTesting()
        #expect(registerCount == 1)
        #expect(viewController.lastToastMessageForTesting == "正在获取 Token，首次可能需要十几秒…")
        let fetchingValueCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let fetchingActionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        #expect(fetchingValueCell.detailTextLabel?.text == "正在向系统获取，首次可能需要十几秒…")
        #expect(fetchingActionCell.textLabel?.text == "正在获取 Token…")
        #expect(fetchingActionCell.accessoryView is UIActivityIndicatorView)

        store.update(deviceToken: Data([0xAB, 0xCD]))
        #expect(viewController.lastToastMessageForTesting == "已获取最新 Token")
        let loadedValueCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let idleActionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        #expect(loadedValueCell.detailTextLabel?.text == "abcd")
        #expect(idleActionCell.textLabel?.text == "获取 Token")
        #expect(idleActionCell.accessoryView == nil)

        // 刷新返回相同 Token 时给出明确提示
        viewController.triggerFetchTokenForTesting()
        store.update(deviceToken: Data([0xAB, 0xCD]))
        #expect(viewController.lastToastMessageForTesting == "Token 已刷新（与当前一致）")

        // 已有旧 Token 时注册失败也不吞掉错误
        viewController.triggerFetchTokenForTesting()
        store.updateRegistrationError(NSError(domain: "APNsTest", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "网络连接失败"
        ]))
        #expect(viewController.lastToastMessageForTesting == "获取 Token 失败：网络连接失败")
    }

    @Test func grantingPermissionAfterInitialLayoutUpdatesTableWithoutBatchCrash() throws {
        let suiteName = "push-notification-grant-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = PushNotificationTokenStore(defaults: defaults)
        var registerCount = 0
        let viewController = PushNotificationSettingsViewController(
            tokenStore: store,
            authorizationStatusProvider: { .authorized },
            registerRemoteNotificationsAction: { registerCount += 1 }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        viewController.view.layoutIfNeeded()
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 2)

        viewController.handleAuthorizationRequestResultForTesting(granted: true)
        viewController.view.layoutIfNeeded()

        #expect(registerCount == 1)
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 1)
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))
        let fetchCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        #expect(statusCell.detailTextLabel?.text == "已开启")
        #expect(fetchCell.textLabel?.text == "正在获取 Token…")
    }

    @Test func copyMappingUsesShortStatusForListAndDetail() {
        #expect(PushNotificationSettingsCopy.listSummary(for: .notDetermined) == "未开启")
        #expect(PushNotificationSettingsCopy.listSummary(for: .denied) == "系统已关闭")
        #expect(PushNotificationSettingsCopy.listSummary(for: .authorized) == "已开启")
        #expect(PushNotificationSettingsCopy.listSummary(for: .provisional) == "已开启")
        #expect(PushNotificationSettingsCopy.statusText(for: .notDetermined) == "尚未开启")
        #expect(PushNotificationSettingsCopy.statusText(for: .denied) == "已关闭")
        #expect(PushNotificationSettingsCopy.statusText(for: .authorized) == "已开启")
        #expect(PushNotificationSettingsCopy.statusText(for: .provisional) == "临时开启")
        #expect(PushNotificationSettingsCopy.statusText(for: .ephemeral) == "临时开启")
        #expect(PushNotificationSettingsCopy.nsApnsRepositoryURL.absoluteString == "https://github.com/tyrad/ns-apns")
        #expect(PushNotificationSettingsCopy.setupSteps.contains("绑定官方 Bot"))
        #expect(PushNotificationSettingsCopy.setupSteps.contains("在本 App 开启推送通知"))
        #expect(PushNotificationSettingsCopy.setupSteps.contains("自行私有部署 ns-apns"))
    }
}

@MainActor
private func makeViewController(
    authorizationStatus: UNAuthorizationStatus
) -> PushNotificationSettingsViewController {
    let suiteName = "push-notification-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return PushNotificationSettingsViewController(
        tokenStore: PushNotificationTokenStore(defaults: defaults),
        authorizationStatusProvider: { authorizationStatus }
    )
}
