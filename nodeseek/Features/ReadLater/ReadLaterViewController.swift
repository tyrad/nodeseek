//
//  ReadLaterViewController.swift
//  nodeseek
//

import UIKit

/// 稍后阅读清单：最新加入的在最上面，左滑移除，打开过的帖子标题变灰。
final class ReadLaterViewController: UITableViewController {
    private let store: ReadLaterStore
    private let settings: ReadLaterSettings
    private var records: [ReadLaterRecord] = []
    /// 左滑移除时由表格自己做动画，不再整表刷新。
    private var isRemovingRow = false
    private let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: AppL10n.language)
        formatter.unitsStyle = .short
        return formatter
    }()
    private lazy var emptyContent = EmptyStateView(symbol: "eyeglasses", title: emptyTitle, message: emptyMessage)
    private lazy var emptyView: UIView = {
        let content = emptyContent
        content.accessibilityIdentifier = "read-later-empty-view"
        content.translatesAutoresizingMaskIntoConstraints = false
        // 表格背景铺满整屏；提示要对齐安全区，避免在 iPhone Duo 外屏偏到侧栏下。
        let container = UIView()
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }()

    init(store: ReadLaterStore? = nil, settings: ReadLaterSettings? = nil) {
        self.store = store ?? .shared
        self.settings = settings ?? .shared
        super.init(style: .plain)
        title = AppL10n.text("稍后阅读")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tableView.backgroundColor = .systemBackground
        tableView.accessibilityIdentifier = "read-later-table-view"
        tableView.register(RecentVisitedPostCell.self, forCellReuseIdentifier: Self.cellIdentifier)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        navigationItem.largeTitleDisplayMode = .never
        for name in [ReadLaterStore.didChangeNotification, AppTextSizeSettings.didChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 作为底部 Tab 常驻时，「几分钟前」要跟着更新。
        reload()
    }

    @objc private func reload() {
        guard !isRemovingRow else { return }
        records = store.records
        tableView.reloadData()
        updateEmptyState()
    }

    private var emptyTitle: String { AppL10n.text("还没有稍后阅读的帖子") }

    /// 只介绍当前能用的添加方式。
    var emptyMessage: String {
        AppL10n.text(settings.addsOnSwipeBack
            ? "在帖子右上角菜单里添加，或右滑返回时拖到右下角。"
            : "在帖子右上角菜单里添加。")
    }

    private func updateEmptyState() {
        if records.isEmpty { emptyContent.update(symbol: "eyeglasses", title: emptyTitle, message: emptyMessage) }
        tableView.backgroundView = records.isEmpty ? emptyView : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        records.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellIdentifier, for: indexPath) as? RecentVisitedPostCell
            ?? RecentVisitedPostCell(style: .default, reuseIdentifier: Self.cellIdentifier)
        let record = records[indexPath.row]
        let added = relativeDateFormatter.localizedString(for: record.addedAt, relativeTo: Date())
        cell.configure(
            postID: record.postID,
            title: record.title,
            avatarURL: record.avatarURL,
            detail: AppL10n.format("%1$@加入 · 看到第 %2$@ 页", added, record.page),
            isDimmed: record.openedAt != nil
        )
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard records.indices.contains(indexPath.row) else { return }
        let record = records[indexPath.row]
        store.markOpened(postID: record.postID)
        navigationController?.pushViewController(Self.makeDetail(for: record), animated: true)
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let action = UIContextualAction(style: .destructive, title: AppL10n.text("移除")) { [weak self] _, _, completion in
            completion(self?.removeRow(at: indexPath) ?? false)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    func removeRow(at indexPath: IndexPath) -> Bool {
        guard records.indices.contains(indexPath.row) else { return false }
        isRemovingRow = true
        defer { isRemovingRow = false }
        guard store.remove(postID: records[indexPath.row].postID) else { return false }
        records.remove(at: indexPath.row)
        tableView.deleteRows(at: [indexPath], with: .automatic)
        updateEmptyState()
        return true
    }

    static func makeDetail(for record: ReadLaterRecord) -> UIViewController {
        let post = PostSummary(
            id: record.postID,
            title: record.title,
            url: record.url,
            authorName: "",
            nodeName: nil,
            replyCount: 0,
            lastActivityText: nil,
            avatarURL: record.avatarURL
        )
        return PostDetailRouter.createModule(post: post, page: record.page, opensFromReadLater: true)
    }

    private static let cellIdentifier = "ReadLaterCell"
}
