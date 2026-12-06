//
//  CollectionFolderManagerViewController.swift
//  nodeseek
//

import UIKit

typealias CollectionFolderUpdate = ((inout CollectionFolderLibrary) throws -> Void) -> CollectionFolderLibrary?

/// 管理分类：新建、改名、删除、拖动排序。「未分类」固定显示，不能操作。
/// 底部提供「清理已取消的收藏」，重新拉一遍站点列表，确认后移出分类里已不在收藏中的帖子。
final class CollectionFolderManagerViewController: UITableViewController {
    private(set) var library: CollectionFolderLibrary
    private let updateLibrary: CollectionFolderUpdate
    private let cleanup: CollectionFolderCleanup?
    private var cleanupTask: Task<Void, Never>?
    private var promptedForFirstFolder = false

    private enum Section: Int, CaseIterable {
        case fixed
        case folders
        case cleanup
    }

    init(library: CollectionFolderLibrary, cleanup: CollectionFolderCleanup? = nil, updateLibrary: @escaping CollectionFolderUpdate) {
        self.library = library
        self.cleanup = cleanup
        self.updateLibrary = updateLibrary
        super.init(style: .insetGrouped)
        title = UserContentL10n.text("管理分类")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { cleanupTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "collection-folder-manager"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.allowsSelectionDuringEditing = true
        tableView.setEditing(true, animated: false)
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 第一次使用时直接进入输入，少点一步
        if !library.hasFolders, !promptedForFirstFolder {
            promptedForFirstFolder = true
            promptNewFolder()
        }
    }

    private var folders: [CollectionFolder] { library.activeFolders }

    private var showsCleanup: Bool { cleanup != nil && library.hasFolders }

    private func commit(_ change: (inout CollectionFolderLibrary) throws -> Void) {
        if let updated = updateLibrary(change) { library = updated }
        tableView.reloadData()
    }

    // MARK: 数据源

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .fixed: return 1
        case .folders: return folders.count + 1
        case .cleanup: return showsCleanup ? 1 : 0
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .folders ? UserContentL10n.text("我的分类") : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .folders:
            return UserContentL10n.text("本机各账号共用分类，各自整理自己的收藏。分类保存在本机和你的 iCloud，不会上传到 NodeSeek。")
        case .cleanup where showsCleanup:
            return UserContentL10n.text("在网页端或其他设备取消收藏的帖子不会自动移出分类。清理时会重新读取全部收藏，确认后再移出。")
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        cell.tintColor = .label
        cell.accessibilityIdentifier = nil
        cell.accessibilityHint = nil
        if Section(rawValue: indexPath.section) == .cleanup {
            content = .cell()
            content.text = UserContentL10n.text("清理已取消的收藏")
            content.textProperties.color = .label
            content.image = UIImage(systemName: "arrow.triangle.2.circlepath")
            content.imageProperties.tintColor = .secondaryLabel
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "collection-folder-manager-cleanup"
        } else if Section(rawValue: indexPath.section) == .fixed {
            content.text = UserContentL10n.text("未分类")
            content.image = CollectionFolderStyle.listIcon(color: CollectionFolderStyle.uncategorizedColor, symbolName: "tray.fill")
            content.textProperties.color = .secondaryLabel
            content.secondaryText = UserContentL10n.text("固定")
            content.secondaryTextProperties.color = .tertiaryLabel
            cell.selectionStyle = .none
        } else if isNewFolderRow(indexPath) {
            content = .cell()
            content.text = UserContentL10n.text("新建分类")
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "collection-folder-manager-new"
        } else {
            let folder = folders[indexPath.row]
            content.text = folder.name
            content.image = CollectionFolderStyle.listIcon(color: CollectionFolderStyle.color(forName: folder.name))
            content.secondaryText = library.count(in: folder.id).formatted()
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "collection-folder-manager-\(indexPath.row)"
            cell.accessibilityHint = UserContentL10n.text("轻点改名")
        }
        cell.contentConfiguration = content
        return cell
    }

    private func isNewFolderRow(_ indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .folders && indexPath.row == folders.count
    }

    // MARK: 编辑

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        guard Section(rawValue: indexPath.section) == .folders else { return .none }
        return isNewFolderRow(indexPath) ? .insert : .delete
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .folders
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .folders && !isNewFolderRow(indexPath)
    }

    override func tableView(
        _ tableView: UITableView,
        targetIndexPathForMoveFromRowAt source: IndexPath,
        toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
        // 只能在自建分类之间移动：拖到上方固定区停在第一位，拖过「新建分类」或进入清理区停在最后一位
        let section = Section.folders.rawValue
        if proposed.section < section { return IndexPath(row: 0, section: section) }
        if proposed.section > section { return IndexPath(row: folders.count - 1, section: section) }
        return IndexPath(row: min(proposed.row, folders.count - 1), section: section)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let movingID = folders[source.row].id
        let targetID = folders[destination.row].id
        commit { library in
            let order = library.activeFolders.map(\.id)
            guard let from = order.firstIndex(of: movingID), let to = order.firstIndex(of: targetID) else { return }
            library.moveFolder(from: from, to: to)
        }
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        switch editingStyle {
        case .insert:
            promptNewFolder()
        case .delete:
            confirmDelete(at: indexPath)
        default:
            break
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if Section(rawValue: indexPath.section) == .cleanup {
            startCleanup()
            return
        }
        guard Section(rawValue: indexPath.section) == .folders else { return }
        if isNewFolderRow(indexPath) {
            promptNewFolder()
            return
        }
        let folder = folders[indexPath.row]
        CollectionFolderNamePrompt.present(on: self, title: UserContentL10n.text("重命名分类"), initialName: folder.name) { [weak self] name in
            self?.commit { try $0.renameFolder(id: folder.id, to: name) }
        }
    }

    private func promptNewFolder() {
        CollectionFolderNamePrompt.present(on: self, title: UserContentL10n.text("新建分类"), initialName: nil) { [weak self] name in
            self?.commit { _ = try $0.createFolder(name: name) }
        }
    }

    /// 空分类直接删除；有帖子时说明它们会回到未分类。
    private func confirmDelete(at indexPath: IndexPath) {
        let folder = folders[indexPath.row]
        let count = library.count(in: folder.id)
        let delete = { [weak self] in
            self?.commit { $0.deleteFolder(id: folder.id) }
        }
        guard count > 0 else {
            delete()
            return
        }
        let alert = UIAlertController(
            title: String(format: UserContentL10n.text("删除「%@」？"), folder.name),
            message: String(format: UserContentL10n.text("其中 %ld 篇帖子会移到「未分类」，收藏不受影响。"), count),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: UserContentL10n.text("删除"), style: .destructive) { _ in delete() })
        present(alert, animated: true)
    }

    // MARK: 清理

    private func startCleanup() {
        guard let cleanup, cleanupTask == nil else { return }
        let progress = UIAlertController(title: UserContentL10n.text("正在核对收藏…"), message: " ", preferredStyle: .alert)
        progress.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel) { [weak self] _ in
            self?.cleanupTask?.cancel()
            self?.cleanupTask = nil
        })
        present(progress, animated: true)
        let snapshot = library
        cleanupTask = Task { [weak self, weak progress] in
            let outcome: Swift.Result<CollectionFolderCleanup.Result, Error>
            do {
                outcome = .success(try await cleanup.scan(library: snapshot) { page in
                    progress?.message = String(format: UserContentL10n.text("已读取 %ld 页"), page)
                })
            } catch {
                outcome = .failure(error)
            }
            // 用户已点取消时不再弹任何结果
            guard let self, !Task.isCancelled else { return }
            cleanupTask = nil
            let show: () -> Void = { [weak self] in self?.showCleanupOutcome(outcome) }
            if let progress, progress.presentingViewController != nil {
                progress.dismiss(animated: true, completion: show)
            } else {
                show()
            }
        }
    }

    private func showCleanupOutcome(_ outcome: Swift.Result<CollectionFolderCleanup.Result, Error>) {
        switch outcome {
        case .success(let result) where result.stale.isEmpty:
            commit { $0.cachedTotalCount = result.total }
            presentNotice(title: UserContentL10n.text("分类都已同步"), message: UserContentL10n.text("没有需要清理的帖子。"))
        case .success(let result):
            confirmCleanup(result)
        case .failure(let error) where UserFacingError.isCancellation(error):
            break
        case .failure(CollectionFolderCleanupError.listChanged):
            presentNotice(title: UserContentL10n.text("未能完成清理"), message: UserContentL10n.text("核对期间收藏有变化，请稍后再试。"))
        case .failure(let error):
            presentNotice(
                title: UserContentL10n.text("未能完成清理"),
                message: UserFacingError.message(for: error, fallback: UserContentL10n.text("操作未完成，请刷新后再试。"))
            )
        }
    }

    /// 列出要移出的帖子，确认后才改动本地分类，不影响站点收藏。
    private func confirmCleanup(_ result: CollectionFolderCleanup.Result) {
        let shown = 8
        var lines = result.stale.prefix(shown).map { "· " + $0.title }
        if result.stale.count > shown {
            lines.append(String(format: UserContentL10n.text("等 %ld 篇"), result.stale.count))
        }
        let alert = UIAlertController(
            title: String(format: UserContentL10n.text("移出 %ld 篇已取消的收藏？"), result.stale.count),
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: UserContentL10n.text("移出"), style: .destructive) { [weak self] _ in
            let ids = Set(result.stale.map(\.postID))
            self?.commit {
                $0.removePosts(ids)
                $0.cachedTotalCount = result.total
            }
            guard let self else { return }
            BottomToast.show(String(format: UserContentL10n.text("已移出 %ld 篇"), ids.count), in: view)
        })
        present(alert, animated: true)
    }

    private func presentNotice(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: UserContentL10n.text("好"), style: .default))
        present(alert, animated: true)
    }
}
