import UIKit

/// 每个分类有自己的列表，系统分页器可以同时展示正在拖动的两页。
final class CollectionFolderPage: UIViewController, UITableViewDataSource {
    let filter: CollectionFolderFilter
    let table = UITableView(frame: .zero, style: .plain)
    let contextBar = CollectionFolderContextBar()
    let emptyView = UserContentEmptyView(
        symbolName: "star", title: UserContentL10n.text("还没有收藏"),
        message: UserContentL10n.text("在帖子页点「收藏」，之后可以在这里找到。"),
        accessibilityIdentifier: "user-collections-empty-view"
    )
    let folderEmptyView = UserContentEmptyView(
        symbolName: "folder", title: "", message: "",
        accessibilityIdentifier: "collection-folder-empty-view"
    )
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
        if case .folder = filter {
            var config = UIButton.Configuration.tinted()
            config.title = UserContentL10n.text("从未分类导入")
            config.baseForegroundColor = .label
            config.baseBackgroundColor = .secondarySystemFill
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = AppTypography.font(.body)
                return outgoing
            }
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onImport?() })
            button.accessibilityIdentifier = "collection-empty-import-button"
            let minimumHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            minimumHeight.priority = .defaultHigh
            minimumHeight.isActive = true
            folderEmptyView.addActionButton(button)
        }
        for empty in [emptyView, folderEmptyView] {
            view.addSubview(empty)
            let safe = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                empty.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                empty.centerYAnchor.constraint(equalTo: safe.centerYAnchor, constant: empty === emptyView ? -24 : 12),
                empty.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 40),
                empty.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -40)
            ])
        }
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
