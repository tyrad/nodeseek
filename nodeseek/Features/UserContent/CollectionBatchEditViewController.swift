import UIKit

/// 只管理本页的选择。收藏页负责分页和写入，两页使用同一份收藏列表。
final class CollectionBatchEditViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    enum Mode { case batchEdit, importUncategorized }

    private let mode: Mode
    var onConfirmImport: (([UserCollectionRecord]) -> Void)?
    let tableView = UITableView(frame: .zero, style: .plain)
    var onMove: (([UserCollectionRecord]) -> Void)?
    var onLoadMore: (() -> Void)?

    private var records: [UserCollectionRecord]
    var isSubmitting = false {
        didSet {
            tableView.isUserInteractionEnabled = !isSubmitting
            updateActions()
        }
    }
    private var selectedIDs = Set<Int>()
    private let moreButton = UIButton(type: .system)

    private lazy var importEmptyLabel: UILabel = {
        let label = UILabel()
        label.text = UserContentL10n.text("没有未分类的帖子")
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        label.font = AppTypography.preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        return label
    }()
    private lazy var importSpinner = UIActivityIndicatorView(style: .medium)

    init(records: [UserCollectionRecord], scopeTitle: String, mode: Mode = .batchEdit) {
        self.mode = mode
        self.records = records
        super.init(nibName: nil, bundle: nil)
        title = scopeTitle
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tableView.accessibilityIdentifier = mode == .batchEdit ? "collection-batch-list" : "collection-import-list"
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: safe.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        tableView.register(UserCollectionCell.self, forCellReuseIdentifier: "collection")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelectionDuringEditing = true
        tableView.setEditing(true, animated: false)
        moreButton.frame.size.height = 48
        moreButton.addAction(UIAction { [weak self] _ in self?.onLoadMore?() }, for: .touchUpInside)
        if #available(iOS 27.1, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                self.updateActions()
            }
        }
        if mode == .importUncategorized {
            let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
            cancel.accessibilityIdentifier = "collection-import-cancel"
            navigationItem.leftBarButtonItem = cancel
        }
        updateActions()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateActions()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent { navigationController?.setToolbarHidden(true, animated: animated) }
    }

    func update(records updated: [UserCollectionRecord], scopeTitle: String? = nil) {
        if let scopeTitle, title != scopeTitle { title = scopeTitle }
        guard records != updated else { return }
        let previousCount = records.count
        let appended = updated.count > previousCount && updated.starts(with: records)
        records = updated
        guard isViewLoaded else { return }
        if appended {
            tableView.insertRows(at: (previousCount..<updated.count).map { IndexPath(row: $0, section: 0) }, with: .none)
        } else {
            selectedIDs.formIntersection(updated.map(\.postID))
            tableView.reloadData()
            for (row, record) in updated.enumerated() where selectedIDs.contains(record.postID) {
                tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
            }
        }
        updateActions()
    }

    func setPagingButton(title: String?) {
        moreButton.setTitle(title, for: .normal)
        tableView.tableFooterView = title == nil ? nil : moreButton
    }

    func updateImportPaging(hasMore: Bool, loading: Bool, moreTitle: String) {
        tableView.backgroundView = records.isEmpty && !hasMore ? importEmptyLabel : nil
        if hasMore && loading {
            importSpinner.frame.size.height = 48
            tableView.tableFooterView = importSpinner
            importSpinner.startAnimating()
        } else {
            importSpinner.stopAnimating()
            setPagingButton(title: hasMore ? moreTitle : nil)
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { records.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "collection", for: indexPath) as! UserCollectionCell
        cell.configure(records[indexPath.row])
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        selectedIDs.insert(records[indexPath.row].postID)
        updateActions()
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        selectedIDs.remove(records[indexPath.row].postID)
        updateActions()
    }

    private var selection: [UserCollectionRecord] { records.filter { selectedIDs.contains($0.postID) } }

    private func toggleAll() {
        let select = selectedIDs.count < records.count
        selectedIDs = select ? Set(records.map(\.postID)) : []
        for row in records.indices {
            let path = IndexPath(row: row, section: 0)
            if select { tableView.selectRow(at: path, animated: false, scrollPosition: .none) }
            else { tableView.deselectRow(at: path, animated: false) }
        }
        updateActions()
    }

    private func updateActions() {
        let selectionStatus = selectedIDs.isEmpty ? UserContentL10n.text(mode == .batchEdit ? "批量编辑" : "从未分类导入")
            : String(format: UserContentL10n.text("已选择 %ld 项"), selectedIDs.count)
        if #available(iOS 26.0, *) {
            navigationItem.subtitle = selectionStatus
        } else {
            navigationItem.prompt = selectionStatus
        }
        if mode == .importUncategorized {
            let confirm = UIBarButtonItem(title: UserContentL10n.text("确定"), primaryAction: UIAction { [weak self] _ in
                guard let self, !selectedIDs.isEmpty, !isSubmitting else { return }
                onConfirmImport?(selection)
            })
            confirm.style = .done
            confirm.accessibilityIdentifier = "collection-import-confirm"
            confirm.isEnabled = !selectedIDs.isEmpty && !isSubmitting
            navigationItem.rightBarButtonItem = confirm
            return
        }
        let all = UIBarButtonItem(
            title: UserContentL10n.text(!records.isEmpty && selectedIDs.count == records.count ? "取消全选" : "全选"),
            primaryAction: UIAction { [weak self] _ in self?.toggleAll() }
        )
        all.isEnabled = !records.isEmpty && !isSubmitting
        let canAct = !selectedIDs.isEmpty && !isSubmitting
        let move = UIAction(title: UserContentL10n.text("移至分类"), image: UIImage(systemName: "folder"),
                            attributes: canAct ? [] : .disabled) { [weak self] _ in
            guard let self else { return }
            onMove?(selection)
        }
        let moveItem = UIBarButtonItem(title: move.title, primaryAction: move)
        moveItem.isEnabled = canAct
        moveItem.accessibilityIdentifier = "collection-edit-move"
        if #available(iOS 27.1, *), traitCollection.verticalBarEdge != .unspecified {
            moveItem.image = move.image
            moveItem.accessibilityLabel = move.title
            navigationItem.rightBarButtonItems = [moveItem, all]
            toolbarItems = nil
        } else {
            moveItem.image = nil
            navigationItem.rightBarButtonItems = [all]
            toolbarItems = [moveItem]
        }
        if navigationController?.topViewController === self {
            navigationController?.setToolbarHidden(toolbarItems == nil, animated: false)
        }
    }
}
