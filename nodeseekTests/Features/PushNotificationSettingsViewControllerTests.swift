import Testing
import UIKit
import UserNotifications
@testable import nodeseek

@MainActor
struct PushNotificationSettingsViewControllerTests {
    @Test func screenShowsPermissionTokenAndNsApnsSections() throws {
        let viewController = makeViewController(authorizationStatus: .notDetermined)
        viewController.loadViewIfNeeded()

        #expect(viewController.title == PushNotificationSettingsCopy.title)
        #expect(viewController.tableView.numberOfSections == 5)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 1)
        #expect(viewController.tableView.numberOfRows(inSection: 2) == 2)
        #expect(viewController.tableView.numberOfRows(inSection: 3) == 3)
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 1)
        #expect(viewController.tableView.numberOfRows(inSection: 4) == 1)
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 0
        ) == PushNotificationL10n.text("push.settings.section.steps"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 2
        ) == PushNotificationL10n.text("push.settings.section.permission"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 3
        ) == PushNotificationL10n.text("push.settings.section.token"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 1
        ) == PushNotificationL10n.text("push.settings.section.nsApns"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 2
        ) == PushNotificationL10n.text("push.settings.footer.permission"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 3
        ) == PushNotificationL10n.text("push.settings.footer.token"))
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForFooterInSection: 1
        ) == PushNotificationL10n.text("push.settings.footer.nsApns"))

        let stepsCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let enableCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        let tokenCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))
        let fetchCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 3)
        ))
        let copyCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 2, section: 3)
        ))
        let githubCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))

        #expect(stepsCell.textLabel?.text == PushNotificationSettingsCopy.setupSteps)
        #expect(stepsCell.selectionStyle == .none)
        #expect(statusCell.textLabel?.text == PushNotificationL10n.text("push.settings.permission.status"))
        #expect(statusCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.status.notDetermined"))
        #expect(enableCell.textLabel?.text == PushNotificationL10n.text("push.settings.permission.enable"))
        #expect(enableCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.permission.enable.detail"))
        #expect(tokenCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.current"))
        #expect(tokenCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.token.empty.notDetermined"))
        #expect(fetchCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.fetch"))
        #expect(fetchCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.token.fetch.detail"))
        #expect(copyCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.copy"))
        #expect(copyCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.token.copy.empty"))
        #expect(githubCell.textLabel?.text == "GitHub")
        #expect(githubCell.detailTextLabel?.text == "https://github.com/tyrad/ns-apns")
        #expect(githubCell.accessoryType == .disclosureIndicator)
    }

    @Test func diagnosisRowOpensDiagnosisPage() throws {
        let viewController = makeViewController(authorizationStatus: .authorized)
        let navigation = UINavigationController(rootViewController: viewController)
        viewController.loadViewIfNeeded()
        let indexPath = IndexPath(row: 0, section: 4)
        let cell = viewController.tableView(viewController.tableView, cellForRowAt: indexPath)
        #expect(cell.textLabel?.text == PushNotificationL10n.text("push.diagnosis.title"))
        viewController.tableView(viewController.tableView, didSelectRowAt: indexPath)
        #expect(navigation.viewControllers.last is PushDiagnosisViewController)
    }

    @Test func deniedStatusReplacesEnableRowWithSystemSettings() throws {
        let viewController = makeViewController(authorizationStatus: .denied)
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.denied)

        #expect(viewController.tableView.numberOfRows(inSection: 2) == 2)
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let settingsCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 2)
        ))
        #expect(statusCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.status.denied"))
        #expect(settingsCell.textLabel?.text == PushNotificationL10n.text("push.settings.permission.openSettings"))
        #expect(settingsCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.permission.openSettings.detail"))
    }

    @Test func authorizedWithoutTokenDoesNotPromptToEnableNotifications() throws {
        let viewController = makeViewController(authorizationStatus: .authorized)
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.authorized)

        let tokenCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))
        #expect(tokenCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.token.empty.authorized"))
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
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.fetching"))

        // 获取中再次点击提示仍在获取，不重复发起注册
        viewController.triggerFetchTokenForTesting()
        #expect(registerCount == 1)
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.alreadyFetching"))
        let fetchingValueCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))
        let fetchingActionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 3)
        ))
        #expect(fetchingValueCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.token.fetchingDetail"))
        #expect(fetchingActionCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.fetching"))
        #expect(fetchingActionCell.accessoryView is UIActivityIndicatorView)

        store.update(deviceToken: Data([0xAB, 0xCD]))
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.updated"))
        let loadedValueCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))
        let idleActionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 3)
        ))
        #expect(loadedValueCell.detailTextLabel?.text == "abcd")
        #expect(idleActionCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.fetch"))
        #expect(idleActionCell.accessoryView == nil)

        // 刷新返回相同 Token 时给出明确提示
        viewController.triggerFetchTokenForTesting()
        store.update(deviceToken: Data([0xAB, 0xCD]))
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.refreshedSame"))

        // 已有旧 Token 时注册失败也不吞掉错误，并在单元格保留失败说明
        viewController.triggerFetchTokenForTesting()
        store.updateRegistrationError(NSError(domain: "APNsTest", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "网络连接失败"
        ]))
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.format("push.settings.toast.fetchFailedFormat", "网络连接失败"))
        let failedValueCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        ))
        let expectedError = PushNotificationL10n.format("push.settings.token.fetchFailedFormat", "网络连接失败")
        #expect(failedValueCell.detailTextLabel?.text == "abcd\n\(expectedError)")
    }

    @Test func timeoutStopsSpinnerAndStillNotifiesLateTokenArrival() async throws {
        let suiteName = "push-notification-timeout-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = PushNotificationTokenStore(defaults: defaults)
        let viewController = PushNotificationSettingsViewController(
            tokenStore: store,
            authorizationStatusProvider: { .authorized },
            registerRemoteNotificationsAction: {},
            fetchTimeout: 0.05
        )
        viewController.loadViewIfNeeded()
        viewController.applyAuthorizationStatusForTesting(.authorized)

        viewController.triggerFetchTokenForTesting()
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.timeout"))
        let idleActionCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 3)
        ))
        #expect(idleActionCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.fetch"))
        #expect(idleActionCell.accessoryView == nil)

        // 超时后迟到的 Token 回调仍会给出成功提示
        store.update(deviceToken: Data([0x12, 0x34]))
        #expect(viewController.lastToastMessageForTesting == PushNotificationL10n.text("push.settings.toast.updated"))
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
        defer { window.isHidden = true }
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        viewController.view.layoutIfNeeded()
        #expect(viewController.tableView.numberOfRows(inSection: 2) == 2)

        viewController.handleAuthorizationRequestResultForTesting(granted: true)
        viewController.view.layoutIfNeeded()

        #expect(registerCount == 1)
        #expect(viewController.tableView.numberOfRows(inSection: 2) == 1)
        let statusCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 2)
        ))
        let fetchCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 3)
        ))
        #expect(statusCell.detailTextLabel?.text == PushNotificationL10n.text("push.settings.status.authorized"))
        #expect(fetchCell.textLabel?.text == PushNotificationL10n.text("push.settings.token.fetching"))
    }

    @Test func copyMappingUsesShortStatusForListAndDetail() {
        #expect(PushNotificationSettingsCopy.listSummary(for: .notDetermined) == PushNotificationL10n.text("push.settings.summary.notDetermined"))
        #expect(PushNotificationSettingsCopy.listSummary(for: .denied) == PushNotificationL10n.text("push.settings.summary.denied"))
        #expect(PushNotificationSettingsCopy.listSummary(for: .authorized) == PushNotificationL10n.text("push.settings.summary.enabled"))
        #expect(PushNotificationSettingsCopy.listSummary(for: .provisional) == PushNotificationL10n.text("push.settings.summary.enabled"))
        #expect(PushNotificationSettingsCopy.statusText(for: .notDetermined) == PushNotificationL10n.text("push.settings.status.notDetermined"))
        #expect(PushNotificationSettingsCopy.statusText(for: .denied) == PushNotificationL10n.text("push.settings.status.denied"))
        #expect(PushNotificationSettingsCopy.statusText(for: .authorized) == PushNotificationL10n.text("push.settings.status.authorized"))
        #expect(PushNotificationSettingsCopy.statusText(for: .provisional) == PushNotificationL10n.text("push.settings.status.provisional"))
        #expect(PushNotificationSettingsCopy.statusText(for: .ephemeral) == PushNotificationL10n.text("push.settings.status.provisional"))
        #expect(PushNotificationSettingsCopy.nsApnsRepositoryURL.absoluteString == "https://github.com/tyrad/ns-apns")
        #expect(PushNotificationSettingsCopy.setupSteps == PushNotificationL10n.text("push.settings.steps.body"))
    }

    @Test func allPushSettingsLocalizationKeysExistInAllSupportedLanguages() throws {
        let keys = [
            "push.settings.title",
            "push.settings.steps.body",
            "push.settings.summary.notDetermined",
            "push.settings.summary.denied",
            "push.settings.summary.enabled",
            "push.settings.status.notDetermined",
            "push.settings.status.denied",
            "push.settings.status.authorized",
            "push.settings.status.provisional",
            "push.settings.status.unknown",
            "push.settings.section.steps",
            "push.settings.section.permission",
            "push.settings.section.token",
            "push.settings.section.nsApns",
            "push.settings.footer.permission",
            "push.settings.footer.token",
            "push.settings.footer.nsApns",
            "push.settings.permission.status",
            "push.settings.permission.enable",
            "push.settings.permission.enable.detail",
            "push.settings.permission.openSettings",
            "push.settings.permission.openSettings.detail",
            "push.settings.token.current",
            "push.settings.token.fetchingDetail",
            "push.settings.token.fetchFailedFormat",
            "push.settings.token.empty.notDetermined",
            "push.settings.token.empty.denied",
            "push.settings.token.empty.authorized",
            "push.settings.token.fetch",
            "push.settings.token.fetching",
            "push.settings.token.fetch.detail",
            "push.settings.token.fetching.detail",
            "push.settings.token.copy",
            "push.settings.token.copy.detail",
            "push.settings.token.copy.empty",
            "push.settings.toast.permissionFailedFormat",
            "push.settings.toast.permissionDenied",
            "push.settings.toast.alreadyFetching",
            "push.settings.toast.fetching",
            "push.settings.toast.timeout",
            "push.settings.toast.copied",
            "push.settings.toast.fetchFailedFormat",
            "push.settings.toast.refreshedSame",
            "push.settings.toast.updated"
        ]
        for language in ["en", "zh-Hans", "zh-Hant"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
                #expect(value != "__MISSING__", "Missing \(key) in \(language)")
                #expect(value != key, "Untranslated \(key) in \(language)")
            }
        }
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
