import UIKit

final class AppearanceSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case mode
        case imageDimming
    }

    private let imageDimmingSettings: DetailImageDimmingSettings

    init(imageDimmingSettings: DetailImageDimmingSettings = .shared) {
        self.imageDimmingSettings = imageDimmingSettings
        super.init(style: .insetGrouped)
        title = NSLocalizedString("appearance.title", comment: "")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "settings-appearance-table-view"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .mode:
            return AppAppearance.allCases.count
        case .imageDimming:
            // 变暗程度仅在开启后显示
            return imageDimmingSettings.isEnabled ? 2 : 1
        case .none:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .imageDimming ? SettingsL10n.text("深色模式") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell: UITableViewCell
        if Section(rawValue: indexPath.section) == .mode {
            cell = modeCell(at: indexPath)
        } else {
            cell = indexPath.row == 0 ? imageDimmingCell() : imageDimmingLevelCell()
        }
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func modeCell(at indexPath: IndexPath) -> UITableViewCell {
        let mode = AppAppearance.allCases[indexPath.row]
        let cell = SettingsCells.make(mode.title, symbol: nil, identifier: "settings-appearance-\(mode.rawValue)")
        if mode == AppAppearance.saved() {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        return cell
    }

    private func imageDimmingCell() -> UITableViewCell {
        SettingsCells.toggle(
            SettingsL10n.text("图片变暗"),
            symbol: nil,
            isOn: imageDimmingSettings.isEnabled,
            identifier: "settings-image-dimming-cell",
            switchIdentifier: "settings-image-dimming-switch"
        ) { [weak self] in self?.setImageDimmingEnabled($0) }
    }

    private func imageDimmingLevelCell() -> UITableViewCell {
        let title = SettingsL10n.text("变暗程度")
        let cell = SettingsCells.make(title, symbol: nil, identifier: "settings-image-dimming-level-cell")
        let levels = DetailImageDimmingSettings.Level.allCases
        let control = UISegmentedControl(items: levels.map(\.title))
        control.selectedSegmentIndex = levels.firstIndex(of: imageDimmingSettings.level) ?? UISegmentedControl.noSegment
        control.accessibilityLabel = title
        control.accessibilityIdentifier = "settings-image-dimming-level-control"
        control.addTarget(self, action: #selector(imageDimmingLevelChanged(_:)), for: .valueChanged)
        // 英文选项长短不一，按内容分配宽度，给左侧标题留空间
        control.apportionsSegmentWidthsByContent = true
        control.sizeToFit()
        cell.accessoryView = control
        cell.selectionStyle = .none
        return cell
    }

    private func setImageDimmingEnabled(_ enabled: Bool) {
        guard enabled != imageDimmingSettings.isEnabled else { return }
        imageDimmingSettings.setEnabled(enabled)
        let levelIndexPath = IndexPath(row: 1, section: Section.imageDimming.rawValue)
        if enabled {
            tableView.insertRows(at: [levelIndexPath], with: .fade)
        } else {
            tableView.deleteRows(at: [levelIndexPath], with: .fade)
        }
    }

    @objc private func imageDimmingLevelChanged(_ sender: UISegmentedControl) {
        let levels = DetailImageDimmingSettings.Level.allCases
        guard levels.indices.contains(sender.selectedSegmentIndex) else { return }
        imageDimmingSettings.setLevel(levels[sender.selectedSegmentIndex])
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .mode else { return }
        let mode = AppAppearance.allCases[indexPath.row]
        mode.save()
        for scene in UIApplication.shared.connectedScenes {
            (scene.delegate as? SceneDelegate)?.window?.overrideUserInterfaceStyle = mode.interfaceStyle
        }
        tableView.reloadData()
    }
}
