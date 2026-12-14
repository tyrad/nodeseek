import UIKit

/// 只共享明细列表需要的加载状态，页码、游标和记录合并规则由各自的模型处理。
@MainActor
protocol BalanceHistoryModel: AnyObject {
    associatedtype Record
    var records: [Record] { get }
    var hasMore: Bool { get }
    var hasLoaded: Bool { get }
    var isLoading: Bool { get }
    var failedRefresh: Bool { get }
    var errorMessage: String? { get }
    var onChange: (() -> Void)? { get set }
    func load(refresh: Bool) async
    func refreshProfile() async
}

@MainActor
class BalanceHistoryViewController<Model: BalanceHistoryModel>: UIViewController, UITableViewDelegate {
    let model: Model
    let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let header: BalanceHistoryHeaderView
    private let emptyMessage: String
    private let refreshControl = UIRefreshControl()
    private let footerButton = UIButton(type: .system)
    private let footerSpinner = UIActivityIndicatorView(style: .medium)
    private let skeletonView: UserListSkeletonView
    private var listTask: Task<Void, Never>?
    private var profileTask: Task<Void, Never>?

    init(model: Model, header: BalanceHistoryHeaderView, emptyMessage: String, skeleton: UserListSkeletonView.Style) {
        self.model = model
        self.header = header
        self.emptyMessage = emptyMessage
        skeletonView = UserListSkeletonView(style: skeleton)
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        listTask?.cancel()
        profileTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.titleTextAttributes = [.foregroundColor: ReadingColors.text]
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        view.backgroundColor = UIColor.systemGroupedBackground
        tableView.backgroundColor = UIColor.systemGroupedBackground
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(reload), for: .valueChanged)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        tableView.tableHeaderView = header
        setupFooter()
        model.onChange = { [weak self] in self?.render() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(textSizeChanged(_:)), name: AppTextSizeSettings.didChangeNotification, object: nil
        )
        reload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeader()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            listTask?.cancel()
            profileTask?.cancel()
        }
    }

    private func sizeHeader() {
        guard tableView.bounds.width > 0 else { return }
        let size = header.systemLayoutSizeFitting(
            CGSize(width: tableView.bounds.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        if header.frame.size != size {
            header.frame.size = size
            tableView.tableHeaderView = header
        }
    }

    private func setupFooter() {
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 64))
        footerButton.tintColor = .secondaryLabel
        footerButton.translatesAutoresizingMaskIntoConstraints = false
        footerSpinner.translatesAutoresizingMaskIntoConstraints = false
        footerButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if model.failedRefresh { reload() } else { loadMore() }
        }, for: .touchUpInside)
        footer.addSubview(footerButton)
        footer.addSubview(footerSpinner)
        NSLayoutConstraint.activate([
            footerButton.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            footerButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footerButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            footerSpinner.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            footerSpinner.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
        tableView.tableFooterView = footer
    }

    @objc private func reload() {
        listTask?.cancel()
        profileTask?.cancel()
        let model = model
        listTask = Task { await model.load(refresh: true) }
        profileTask = Task { await model.refreshProfile() }
    }

    private func loadMore() {
        guard !model.isLoading, model.hasLoaded, model.hasMore else { return }
        let model = model
        listTask = Task { await model.load(refresh: false) }
    }

    @objc private func textSizeChanged(_ notification: Notification) { render() }

    private func render() {
        footerButton.titleLabel?.font = AppTypography.font(.footnote)
        let skeleton = showsSkeleton
        header.update(loading: skeleton)
        tableView.reloadData()
        sizeHeader()
        if !model.isLoading { refreshControl.endRefreshing() }
        let isEmpty = model.records.isEmpty && !skeleton
        tableView.backgroundView = isEmpty ? makeMessageView() : nil
        let footerVisible = !model.records.isEmpty && !skeleton
        footerButton.isHidden = !footerVisible || model.isLoading
        footerButton.isEnabled = model.hasMore || model.failedRefresh
        footerButton.setTitle(model.errorMessage ?? (model.hasMore ? "加载更多" : "没有更多记录"), for: .normal)
        footerButton.setTitleColor(.secondaryLabel, for: .disabled)
        if footerVisible && model.isLoading { footerSpinner.startAnimating() } else { footerSpinner.stopAnimating() }
    }

    private func makeMessageView() -> UIView {
        let container = UIView()
        let label = UILabel()
        label.text = model.errorMessage ?? emptyMessage
        label.font = AppTypography.font(.body)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        let button = UIButton(type: .system)
        button.setTitle("重试", for: .normal)
        button.tintColor = .label
        button.isHidden = model.errorMessage == nil
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in self?.reload() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: 60),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24)
        ])
        return container
    }

    private var showsSkeleton: Bool { !model.hasLoaded && model.isLoading }

    var visibleRecordCount: Int { showsSkeleton ? 0 : model.records.count }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        showsSkeleton ? skeletonView : nil
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        guard showsSkeleton else { return UITableView.automaticDimension }
        return skeletonView.intrinsicContentSize.height
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging, model.errorMessage == nil,
              scrollView.contentSize.height > 0,
              scrollView.contentOffset.y + scrollView.bounds.height > scrollView.contentSize.height - 150 else { return }
        loadMore()
    }
}
