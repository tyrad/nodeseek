//
//  AutoCheckInSettingsViewController.swift
//  nodeseek
//

import UIKit

final class AutoCheckInSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case enable
        case mode
    }

    private let settingsStore: AutoCheckInSettingsStore
    private let onEnabledChanged: @MainActor (Bool, UIViewController) async -> Void

    init(
        settingsStore: AutoCheckInSettingsStore = .shared,
        onEnabledChanged: @escaping @MainActor (Bool, UIViewController) async -> Void = { enabled, context in
            guard enabled else { return }
            await AutoCheckInModule.runIfNeeded(
                presentationContext: context,
                trigger: .settingsEnabled
            )
        }
    ) {
        self.settingsStore = settingsStore
        self.onEnabledChanged = onEnabledChanged
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = SettingsL10n.text("自动签到")
        // 黑白主题：勾选标记跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "auto-check-in-settings-table-view"
    }

    private enum EnableRow: Int, CaseIterable {
        case enabled
        case allAccounts
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .enable:
            return EnableRow.allCases.count
        case .mode:
            return AutoCheckInMode.allCases.count
        case .none:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .enable:
            return SettingsL10n.text("开关")
        case .mode:
            return SettingsL10n.text("签到方式")
        case .none:
            return nil
        }
    }

    /// 不少用户以为 App 关闭后也会签到（#50），在开关下直接写明触发时机。
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .enable else { return nil }
        return SettingsL10n.text("auto-check-in.how-it-works")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .enable:
            switch EnableRow(rawValue: indexPath.row) {
            case .enabled:
                return enableCell()
            case .allAccounts:
                return allAccountsCell()
            case .none:
                return UITableViewCell()
            }
        case .mode:
            return modeCell(for: indexPath)
        case .none:
            return UITableViewCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .mode else { return }
        settingsStore.setMode(AutoCheckInMode.allCases[indexPath.row])
        tableView.reloadSections(IndexSet(integer: Section.mode.rawValue), with: .none)
    }

    private func enableCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = SettingsL10n.text("自动签到")
        let toggle = UISwitch()
        toggle.isOn = settingsStore.settings.isEnabled
        toggle.accessibilityIdentifier = "auto-check-in-enabled-switch"
        toggle.addTarget(self, action: #selector(enabledSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "auto-check-in-enabled-cell"
        return cell
    }

    private func allAccountsCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = AccountsL10n.text("为全部已保存账号依次签到")
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = AccountsL10n.text("按顺序在独立会话中完成签到，不打断当前账号")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 0
        let toggle = UISwitch()
        toggle.isOn = settingsStore.settings.checkInAllAccounts
        toggle.accessibilityIdentifier = "auto-check-in-all-accounts-switch"
        toggle.addTarget(self, action: #selector(allAccountsSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "auto-check-in-all-accounts-cell"
        return cell
    }

    private func modeCell(for indexPath: IndexPath) -> UITableViewCell {
        let mode = AutoCheckInMode.allCases[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = mode.displayName
        cell.accessoryType = settingsStore.settings.mode == mode ? .checkmark : .none
        cell.accessibilityIdentifier = "auto-check-in-mode-\(mode.rawValue)-cell"
        return cell
    }

    @objc private func enabledSwitchChanged(_ sender: UISwitch) {
        settingsStore.setEnabled(sender.isOn)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.onEnabledChanged(sender.isOn, self)
        }
    }

    @objc private func allAccountsSwitchChanged(_ sender: UISwitch) {
        settingsStore.setCheckInAllAccounts(sender.isOn)
    }
}
