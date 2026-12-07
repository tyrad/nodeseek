import UIKit

final class AppearanceSettingsViewController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("appearance.title", comment: "")
        tableView.tintColor = .label
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        AppAppearance.allCases.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        let mode = AppAppearance.allCases[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = mode.title
        cell.contentConfiguration = content
        if mode == AppAppearance.saved() {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        cell.accessibilityIdentifier = "settings-appearance-\(mode.rawValue)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let mode = AppAppearance.allCases[indexPath.row]
        mode.save()
        for scene in UIApplication.shared.connectedScenes {
            (scene.delegate as? SceneDelegate)?.window?.overrideUserInterfaceStyle = mode.interfaceStyle
        }
        tableView.reloadData()
    }
}
