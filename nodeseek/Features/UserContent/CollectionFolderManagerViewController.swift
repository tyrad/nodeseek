//
//  CollectionFolderManagerViewController.swift
//  nodeseek
//

import UIKit

typealias CollectionFolderUpdate = ((inout CollectionFolderLibrary) throws -> Void) -> CollectionFolderLibrary?

/// 管理分类：新建、改名、删除、拖动排序。「未分类」固定显示，不能操作。
final class CollectionFolderManagerViewController: UITableViewController {
    private(set) var library: CollectionFolderLibrary
    private let updateLibrary: CollectionFolderUpdate
    private var promptedForFirstFolder = false

    private enum Section: Int, CaseIterable {
        case fixed
        case folders
    }

    init(library: CollectionFolderLibrary, updateLibrary: @escaping CollectionFolderUpdate) {
        self.library = library
        self.updateLibrary = updateLibrary
        super.init(style: .insetGrouped)
        title = UserContentL10n.text("管理分类")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

    private func commit(_ change: (inout CollectionFolderLibrary) throws -> Void) {
        if let updated = updateLibrary(change) { library = updated }
        tableView.reloadData()
    }

    // MARK: 数据源

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Section(rawValue: section) == .fixed ? 1 : folders.count + 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .folders ? UserContentL10n.text("我的分类") : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .folders else { return nil }
        return UserContentL10n.text("分类只保存在本机，并按当前账号分开。点名称改名，拖动右侧调整顺序。")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        cell.tintColor = .label
        if Section(rawValue: indexPath.section) == .fixed {
            content.text = UserContentL10n.text("未分类")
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
        // 只能在自建分类之间移动，不能越过「新建分类」或进入固定区
        guard proposed.section == Section.folders.rawValue else { return IndexPath(row: 0, section: Section.folders.rawValue) }
        return IndexPath(row: min(proposed.row, folders.count - 1), section: proposed.section)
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
}
