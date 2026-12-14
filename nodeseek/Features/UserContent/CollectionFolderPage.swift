import UIKit

/// 每个分类有自己的列表，系统分页器可以同时展示正在拖动的两页。
final class CollectionFolderPage: UIViewController, UITableViewDataSource {
    let filter: CollectionFolderFilter
    let table = UITableView(frame: .zero, style: .plain)
    let contextBar = CollectionFolderContextBar()
    private(set) lazy var emptyView: EmptyStateView = {
        let state: EmptyStateView
        switch filter {
        case .all:
            state = EmptyStateView(
                symbol: "star", title: UserContentL10n.text("还没有收藏"),
                message: UserContentL10n.text("在帖子页点「收藏」，之后可以在这里找到。")
            )
            state.accessibilityIdentifier = "user-collections-empty-view"
            state.verticalOffset = -24
        case .uncategorized:
            state = EmptyStateView(symbol: "folder", title: UserContentL10n.text("没有未分类的帖子"))
        case .folder:
            let action = UIAction(title: UserContentL10n.text("从未分类导入")) { [weak self] _ in self?.onImport?() }
            state = EmptyStateView(symbol: "folder", title: "", action: action, actionStyle: .secondary)
            state.button?.accessibilityIdentifier = "collection-empty-import-button"
        }
        if filter != .all {
            state.accessibilityIdentifier = "collection-folder-empty-view"
            state.verticalOffset = 12
        }
        state.isHidden = true
        return state
    }()

    var rows: [UserCollectionRecord] = []
    var library: CollectionFolderLibrary?
    var initialOffset: CGPoint?
    var onImport: (() -> Void)?

    init(filter: CollectionFolderFilter) {
        self.filter = filter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.estimatedRowHeight = 68
        table.rowHeight = UITableView.automaticDimension
        table.register(UserCollectionCell.self, forCellReuseIdentifier: "collection")
        table.register(UserCollectionSkeletonCell.self, forCellReuseIdentifier: "skeleton")
        table.separatorColor = .separator
        table.backgroundColor = .systemBackground
        table.dataSource = self
        table.frame = view.bounds
        table.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(table)
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyView)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            emptyView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            emptyView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            emptyView.topAnchor.constraint(equalTo: safe.topAnchor),
            emptyView.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeaderToFit()
        guard let initialOffset, table.bounds.height > 0 else { return }
        self.initialOffset = nil
        table.layoutIfNeeded()
        let top = -table.adjustedContentInset.top
        let bottom = max(top, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
        table.setContentOffset(CGPoint(x: 0, y: min(max(initialOffset.y, top), bottom)), animated: false)
    }

    func sizeHeaderToFit() {
        guard let header = table.tableHeaderView, table.bounds.width > 0 else { return }
        let width = table.bounds.width
        let height = header.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height.rounded(.up)
        guard header.frame.size != CGSize(width: width, height: height) else { return }
        header.frame.size = CGSize(width: width, height: height)
        table.tableHeaderView = header
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "collection", for: indexPath) as! UserCollectionCell
        let record = rows[indexPath.row]
        if case .folder = filter {
            cell.configure(record, index: indexPath.row + 1)
        } else {
            let folder = CollectionFolderPresentation.folderName(for: record.postID, filter: filter, library: library)
                .map { UserCollectionCell.Folder(name: $0, color: CollectionFolderStyle.color(forName: $0)) }
            cell.configure(record, folder: folder)
        }
        return cell
    }
}
