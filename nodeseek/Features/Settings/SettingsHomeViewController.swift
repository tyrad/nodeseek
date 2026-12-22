import UIKit

/// 设置 › 首页
final class SettingsHomeViewController: UITableViewController {
    private enum Row: Int, CaseIterable {
        case categories
        case sort
        case searchEntry
        case specialFollow
    }

    private let searchEntrySettings: PostListSearchEntrySettings
    private let sortPreferenceStore: PostListSortPreferenceStoring
    private let categoryPreferenceStore: PostCategoryPreferenceStore
    private let specialFollowKeywordStore: SpecialFollowKeywordStore

    init(
        searchEntrySettings: PostListSearchEntrySettings = .shared,
        sortPreferenceStore: PostListSortPreferenceStoring = PostListSortPreferenceStore.shared,
        categoryPreferenceStore: PostCategoryPreferenceStore = .shared,
        specialFollowKeywordStore: SpecialFollowKeywordStore = .shared
    ) {
        self.searchEntrySettings = searchEntrySettings
        self.sortPreferenceStore = sortPreferenceStore
        self.categoryPreferenceStore = categoryPreferenceStore
        self.specialFollowKeywordStore = specialFollowKeywordStore
        super.init(style: .insetGrouped)
        title = SettingsL10n.text("首页")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.accessibilityIdentifier = "settings-home-table-view"
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从下一级页面返回时更新右侧的当前值
        UIView.performWithoutAnimation {
            tableView.reloadData()
            tableView.layoutIfNeeded()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Row.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        SettingsL10n.text("「特别关注」会在帖子列表中高亮显示匹配的关键字。")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(at indexPath: IndexPath) -> UITableViewCell {
        switch Row(rawValue: indexPath.row) {
        case .categories:
            return SettingsCells.disclosure(
                SettingsL10n.text("分类"),
                value: categorySummary,
                symbol: "list.bullet.rectangle",
                identifier: "settings-post-category-preferences-cell"
            )
        case .sort:
            return SettingsCells.disclosure(
                SettingsL10n.text("排序"),
                value: sortPreferenceStore.sortMode.accessibilityTitle,
                symbol: "arrow.up.arrow.down",
                identifier: "settings-post-list-sort-cell"
            )
        case .searchEntry:
            return SettingsCells.toggle(
                SettingsL10n.text("搜索入口"),
                symbol: "magnifyingglass",
                isOn: searchEntrySettings.showsTopSearchEntry,
                identifier: "settings-home-search-entry-cell",
                switchIdentifier: "settings-home-search-entry-switch"
            ) { [searchEntrySettings] in searchEntrySettings.setShowsTopSearchEntry($0) }
        case .specialFollow:
            let count = specialFollowKeywordStore.count
            return SettingsCells.disclosure(
                SettingsL10n.text("特别关注"),
                value: count > 0 ? SettingsL10n.format("%d 个关键字", count) : SettingsL10n.text("未设置"),
                symbol: "star.circle",
                identifier: "settings-special-follow-cell"
            )
        case .none:
            return UITableViewCell()
        }
    }

    private var categorySummary: String {
        let visibleCount = categoryPreferenceStore.visibleCategoryItems.count
        let hiddenCount = categoryPreferenceStore.hiddenCategoryItems.count
        guard hiddenCount > 0 else { return SettingsL10n.format("%d 个", visibleCount) }
        return SettingsL10n.format("显示 %1$d 个，隐藏 %2$d 个", visibleCount, hiddenCount)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let viewController: UIViewController
        switch Row(rawValue: indexPath.row) {
        case .categories:
            viewController = PostCategoryPreferencesViewController(store: categoryPreferenceStore)
        case .sort:
            viewController = PostListSortSettingsViewController(store: sortPreferenceStore)
        case .specialFollow:
            viewController = SpecialFollowKeywordsViewController(store: specialFollowKeywordStore)
        case .searchEntry, .none:
            return
        }
        navigationController?.pushViewController(viewController, animated: true)
    }
}
