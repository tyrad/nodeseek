//
//  CollectionFolderPickerViewController.swift
//  nodeseek
//

import UIKit

/// 「移至分类」面板：点一个分类立即生效并关闭；也可以新建分类后直接移入。
final class CollectionFolderPickerViewController: UITableViewController {
    /// nil 表示移回未分类。
    var onPick: ((String?) -> Void)?
    private let library: CollectionFolderLibrary
    private let postCount: Int
    /// 选中的帖子都在同一个分类时打勾；混合时不打勾。
    private let currentFolderID: String??
    private let updateLibrary: CollectionFolderUpdate

    init(
        library: CollectionFolderLibrary,
        postCount: Int,
        currentFolderID: String??,
        updateLibrary: @escaping CollectionFolderUpdate
    ) {
        self.library = library
        self.postCount = postCount
        self.currentFolderID = currentFolderID
        self.updateLibrary = updateLibrary
        super.init(style: .insetGrouped)
        title = UserContentL10n.text("移至分类")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "collection-folder-picker"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    private var folders: [CollectionFolder] { library.activeFolders }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? folders.count + 1 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        return String(format: UserContentL10n.text("%ld 篇帖子"), postCount)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        cell.accessoryType = .none
        if indexPath.section == 1 {
            content = .cell()
            content.text = UserContentL10n.text("新建分类…")
            content.image = UIImage(systemName: "plus.circle.fill")
            content.imageProperties.tintColor = .label
            cell.accessibilityIdentifier = "collection-folder-picker-new"
        } else if indexPath.row == 0 {
            content.text = UserContentL10n.text("未分类")
            if case .some(.none) = currentFolderID { cell.accessoryType = .checkmark }
            cell.accessibilityIdentifier = "collection-folder-picker-uncategorized"
        } else {
            let folder = folders[indexPath.row - 1]
            content.text = folder.name
            content.secondaryText = library.count(in: folder.id).formatted()
            if case .some(.some(let id)) = currentFolderID, id == folder.id { cell.accessoryType = .checkmark }
            cell.accessibilityIdentifier = "collection-folder-picker-\(indexPath.row - 1)"
        }
        cell.tintColor = .label
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            promptNewFolder()
            return
        }
        let folderID = indexPath.row == 0 ? nil : folders[indexPath.row - 1].id
        finish(with: folderID)
    }

    private func finish(with folderID: String?) {
        let onPick = onPick
        dismiss(animated: true) { onPick?(folderID) }
    }

    private func promptNewFolder() {
        CollectionFolderNamePrompt.present(on: self, title: UserContentL10n.text("新建分类"), initialName: nil) { [weak self] name in
            guard let self else { return }
            var id: String?
            guard updateLibrary({ id = try $0.createFolder(name: name).id }) != nil, let id else { return }
            finish(with: id)
        }
    }
}

/// 新建和改名共用的输入框；名称为空时「保存」不可点。
enum CollectionFolderNamePrompt {
    @MainActor
    static func present(
        on presenter: UIViewController,
        title: String,
        initialName: String?,
        onSave: @escaping (String) -> Void
    ) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        let save = UIAlertAction(title: UserContentL10n.text("保存"), style: .default) { [weak alert] _ in
            onSave(alert?.textFields?.first?.text ?? "")
        }
        alert.addTextField { field in
            field.text = initialName
            field.placeholder = UserContentL10n.text("分类名称")
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.accessibilityIdentifier = "collection-folder-name-field"
            field.addAction(UIAction { [weak field] _ in
                save.isEnabled = !(field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }, for: .editingChanged)
        }
        save.isEnabled = !(initialName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        alert.addAction(UIAlertAction(title: UserContentL10n.text("取消"), style: .cancel))
        alert.addAction(save)
        alert.preferredAction = save
        presenter.present(alert, animated: true)
    }
}
