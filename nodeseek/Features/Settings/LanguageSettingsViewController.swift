import UIKit

/// 设置 › 语言
final class LanguageSettingsViewController: UITableViewController {
    private let defaults: UserDefaults
    private let domain: String
    private let runningLanguage: AppLanguage

    init(
        defaults: UserDefaults = .standard,
        domain: String = AppLanguage.mainDomain,
        runningLanguage: AppLanguage = .running
    ) {
        self.defaults = defaults
        self.domain = domain
        self.runningLanguage = runningLanguage
        super.init(style: .insetGrouped)
        title = SettingsL10n.text("语言")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        // 黑白主题：勾选标记跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "settings-language-table-view"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        AppLanguage.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        SettingsL10n.text("切换后需要重新打开 App 才会生效。部分页面还没有翻译，会继续显示中文。")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let language = AppLanguage.allCases[indexPath.row]
        let cell = SettingsCells.make(
            language.title,
            symbol: nil,
            identifier: "settings-language-\(language.rawValue)"
        )
        if language == AppLanguage.saved(in: defaults, domain: domain) {
            cell.accessoryType = .checkmark
            cell.accessibilityTraits.insert(.selected)
        }
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let language = AppLanguage.allCases[indexPath.row]
        guard language != AppLanguage.saved(in: defaults, domain: domain) else { return }
        language.save(in: defaults, domain: domain)
        tableView.reloadData()

        let next = AppLanguage.effective(in: defaults)
        guard next != runningLanguage else { return }
        presentRestartHint(for: next)
    }

    /// 用目标语言提示，看不懂当前界面语言的用户也能读懂。
    private func presentRestartHint(for language: AppLanguage) {
        let bundle = language.bundle
        let alert = UIAlertController(
            title: SettingsL10n.text("重新打开 App 后生效", bundle: bundle),
            message: SettingsL10n.text("请从多任务界面关闭 NS Connect，再重新打开。", bundle: bundle),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: SettingsL10n.text("确定", bundle: bundle), style: .default))
        present(alert, animated: true)
    }
}
