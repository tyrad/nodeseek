//
//  StorageAnalysisViewController.swift
//  nodeseek
//

import UIKit

/// 缓存管理：先列出各类缓存的占用和自动清理规则，确认后再清除。
final class StorageAnalysisViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case cache, log, action
    }

    private let cacheManager: SettingsCacheManaging
    private let confirmsActionsImmediately: Bool
    private let onCacheCleared: () -> Void
    private var usage: StorageUsage?
    private var isClearing = false

    init(
        cacheManager: SettingsCacheManaging,
        confirmsActionsImmediately: Bool = false,
        onCacheCleared: @escaping () -> Void = {}
    ) {
        self.cacheManager = cacheManager
        self.confirmsActionsImmediately = confirmsActionsImmediately
        self.onCacheCleared = onCacheCleared
        super.init(style: .insetGrouped)
        title = "缓存管理"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.tintColor = .label
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.accessibilityIdentifier = "storage-analysis-table-view"
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
                self.tableView.reloadData()
            }
        }
        refreshUsage()
    }

    @available(iOS, introduced: 2.0, deprecated: 17.0)
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            tableView.reloadData()
        }
    }

    // MARK: - Data

    private func refreshUsage() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            usage = await cacheManager.storageUsage()
            tableView.reloadData()
        }
    }

    private func sizeText(_ bytes: UInt64?) -> String {
        guard let bytes else { return "计算中" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var showsLogSection: Bool {
        (usage?.logBytes ?? 0) > 0
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .cache: StorageUsageItem.Kind.allCases.count
        case .log: showsLogSection ? 1 : 0
        case .action: 1
        case .none: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .cache: "可清除的缓存"
        case .log: showsLogSection ? "其他" : nil
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .cache:
            "合计 \(sizeText(usage?.cacheBytes))。图片会按上面的规则自动清理，一般不需要手动清除。"
        case .log:
            showsLogSection ? "调试日志不随清除缓存删除，超过 10 MB 时只保留最新内容，可在日志页删除。" : nil
        case .action:
            "清除后会保留登录状态，图片再次打开时重新下载。"
        case .none:
            nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .cache:
            let kind = StorageUsageItem.Kind.allCases[indexPath.row]
            let bytes = usage?.items.first { $0.kind == kind }?.bytes
            return usageCell(title: kind.title, detail: kind.detail, size: sizeText(bytes),
                             identifier: "storage-analysis-item-\(indexPath.row)")
        case .log:
            return usageCell(title: "调试日志", detail: nil, size: sizeText(usage?.logBytes),
                             identifier: "storage-analysis-log")
        case .action, .none:
            return clearCell()
        }
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == Section.action.rawValue && !isClearing
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == Section.action.rawValue else { return }
        confirmClear()
    }

    private func usageCell(title: String, detail: String?, size: String, identifier: String) -> UITableViewCell {
        let cell = UITableViewCell()
        // 辅助功能大字号下右侧放不下大小，改为放在标题下方，避免标题被挤成一字一行。
        let stacksSize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        var content = UIListContentConfiguration.subtitleCell()
        content.text = title
        content.textProperties.color = ReadingColors.text
        content.secondaryText = stacksSize ? [size, detail].compactMap { $0 }.joined(separator: "\n") : detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.textToSecondaryTextVerticalPadding = 4
        cell.contentConfiguration = content

        if !stacksSize {
            let sizeLabel = UILabel()
            sizeLabel.text = size
            sizeLabel.font = AppTypography.font(.body)
            sizeLabel.textColor = .secondaryLabel
            sizeLabel.sizeToFit()
            cell.accessoryView = sizeLabel
        }
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = identifier
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = [title, size, detail].compactMap { $0 }.joined(separator: "，")
        return cell
    }

    private func clearCell() -> UITableViewCell {
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = isClearing ? "正在清除缓存..." : "清除全部缓存"
        // 破坏性操作沿用系统红色语义。
        content.textProperties.color = isClearing ? .secondaryLabel : .systemRed
        content.textProperties.alignment = .center
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "storage-analysis-clear-cell"
        cell.accessibilityTraits = isClearing ? [.button, .notEnabled] : .button
        return cell
    }

    // MARK: - Clear

    private func confirmClear() {
        guard !isClearing else { return }
        guard !confirmsActionsImmediately else {
            performClear()
            return
        }
        let alert = UIAlertController(
            title: "清除全部缓存",
            message: "将清除图片、网页和网络缓存，但会保留登录状态。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
            self?.performClear()
        })
        present(alert, animated: true)
    }

    private func performClear() {
        isClearing = true
        tableView.reloadSections(IndexSet(integer: Section.action.rawValue), with: .none)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await cacheManager.clearPreservingCookies()
                usage = await cacheManager.storageUsage()
                isClearing = false
                tableView.reloadData()
                onCacheCleared()
                showAlert(title: "已清除缓存", message: "登录状态已保留。")
            } catch {
                isClearing = false
                tableView.reloadData()
                showAlert(title: "清除失败", message: error.localizedDescription)
            }
        }
    }

    private func showAlert(title: String, message: String) {
        guard !confirmsActionsImmediately else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}
