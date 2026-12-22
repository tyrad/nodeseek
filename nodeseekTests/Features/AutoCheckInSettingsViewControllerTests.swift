//
//  AutoCheckInSettingsViewControllerTests.swift
//  nodeseekTests
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
struct AutoCheckInSettingsViewControllerTests {
    @Test func settingsScreenShowsSwitchAndModeRows() throws {
        let store = makeStore()
        let viewController = AutoCheckInSettingsViewController(settingsStore: store, onEnabledChanged: { _, _ in })
        viewController.loadViewIfNeeded()

        #expect(viewController.title == "自动签到")
        #expect(viewController.tableView.numberOfSections == 2)
        #expect(viewController.tableView.numberOfRows(inSection: 0) == 2)
        #expect(viewController.tableView.numberOfRows(inSection: 1) == 2)
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 0
        ) == "开关")
        #expect(viewController.tableView.dataSource?.tableView?(
            viewController.tableView,
            titleForHeaderInSection: 1
        ) == "签到方式")
        // 开关下方要说清触发时机：App 关闭或在后台时不会签到（#50）
        let footer = try #require(viewController.tableView(viewController.tableView, titleForFooterInSection: 0))
        #expect(footer.contains("App 关闭或在后台时不会签到"))
        #expect(footer.contains("每天需要打开一次 App"))
        #expect(viewController.tableView(viewController.tableView, titleForFooterInSection: 1) == nil)

        let enableCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let enableSwitch = try #require(enableCell.accessoryView as? UISwitch)
        #expect(enableCell.textLabel?.text == "自动签到")
        #expect(enableSwitch.isOn == false)

        let fixedModeCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))
        let randomModeCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 1)
        ))
        #expect(fixedModeCell.textLabel?.text == "鸡腿 x 5")
        #expect(fixedModeCell.accessoryType == .checkmark)
        #expect(randomModeCell.textLabel?.text == "试试手气")
        #expect(randomModeCell.accessoryType == .none)
    }

    @Test func togglingSwitchPersistsEnabledSetting() throws {
        let store = makeStore()
        let viewController = AutoCheckInSettingsViewController(settingsStore: store, onEnabledChanged: { _, _ in })
        viewController.loadViewIfNeeded()

        let enableCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let enableSwitch = try #require(enableCell.accessoryView as? UISwitch)
        enableSwitch.isOn = true
        enableSwitch.sendActions(for: .valueChanged)

        #expect(store.settings.isEnabled == true)
    }

    @Test func turningSwitchOnRequestsImmediateCheckIn() async throws {
        let store = makeStore()
        var enabledValues: [Bool] = []
        weak var expectedContext: AutoCheckInSettingsViewController?
        let viewController = AutoCheckInSettingsViewController(settingsStore: store) { enabled, context in
            enabledValues.append(enabled)
            #expect(context === expectedContext)
        }
        expectedContext = viewController
        viewController.loadViewIfNeeded()

        let enableCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        ))
        let enableSwitch = try #require(enableCell.accessoryView as? UISwitch)
        enableSwitch.isOn = true
        enableSwitch.sendActions(for: .valueChanged)

        try await waitUntil { enabledValues == [true] }
        #expect(store.settings.isEnabled == true)
    }

    @Test func selectingRandomModePersistsSettingAndMovesCheckmark() throws {
        let store = makeStore()
        let viewController = AutoCheckInSettingsViewController(settingsStore: store, onEnabledChanged: { _, _ in })
        viewController.loadViewIfNeeded()

        viewController.tableView.delegate?.tableView?(
            viewController.tableView,
            didSelectRowAt: IndexPath(row: 1, section: 1)
        )

        #expect(store.settings == AutoCheckInSettings(isEnabled: false, mode: .random))
        let fixedModeCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        ))
        let randomModeCell = try #require(viewController.tableView.dataSource?.tableView(
            viewController.tableView,
            cellForRowAt: IndexPath(row: 1, section: 1)
        ))
        #expect(fixedModeCell.accessoryType == .none)
        #expect(randomModeCell.accessoryType == .checkmark)
    }

    private func makeStore() -> AutoCheckInSettingsStore {
        let suiteName = "auto-check-in-ui-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return AutoCheckInSettingsStore(userDefaults: defaults, storageKey: "settings")
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let step: UInt64 = 25_000_000
        var waited: UInt64 = 0
        while waited < 1_000_000_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: step)
            waited += step
        }
        Issue.record("waitUntil timed out")
    }
}
