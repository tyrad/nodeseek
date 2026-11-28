import UIKit

/// 邮箱目录和管理页共享系统列表的字号、可访问性和刷新状态。
class SeekMailNativeTable: UIViewController, UITableViewDataSource, UITableViewDelegate {
    struct Row {
        let title: String
        var subtitle: String? = nil
        var icon: String? = nil
        var checked = false
        var count = 0
        var action: (() -> Void)? = nil
    }
    struct Section {
        let title: String?
        var rows: [Row]
        init(_ title: String? = nil, _ rows: [Row]) { self.title = title; self.rows = rows }
    }
    /// 邮件列表用平铺样式，和 Key 收件箱一致；设置类页面用分组卡片。
    class var tableStyle: UITableView.Style { .insetGrouped }
    lazy var table = UITableView(frame: .zero, style: Self.tableStyle)
    var sections: [Section] = [] { didSet { if isViewLoaded { table.reloadData() } } }
    var loadTask: Task<Void, Never>?
    var submitting = false
    let session = SeekMailSiteSession.shared
    typealias Record = SeekMailSiteSession.Record
    func tr(_ key: String) -> String { SeekMailL10n.text(key) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.tableStyle == .plain ? .systemBackground : .systemGroupedBackground
        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 52
        view.addSubview(table)
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            table.leadingAnchor.constraint(equalTo: area.leadingAnchor), table.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            table.topAnchor.constraint(equalTo: area.topAnchor), table.bottomAnchor.constraint(equalTo: area.bottomAnchor)
        ])
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        table.refreshControl = refresh
        NotificationCenter.default.addObserver(self, selector: #selector(fontChanged),
            name: AppTextSizeSettings.didChangeNotification, object: nil)
        reload()
    }

    @objc private func fontChanged() { table.reloadData() }
    func reload() {}
    func load(_ block: @escaping () async throws -> Void) {
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do { try await block() }
            catch where Task.isCancelled { return }
            catch { showLoadError(error) }
            if !Task.isCancelled { table.refreshControl?.endRefreshing() }
        }
    }
    func showLoadError(_ error: Error) {
        let message = (error as? SeekMailError)?.userMessage ?? error.localizedDescription
        sections = [Section(nil, [Row(title: message),
                                  Row(title: tr("重试"), icon: "arrow.clockwise", action: { [weak self] in self?.reload() }),
                                  Row(title: tr("登录 SeekMail"), icon: "person.crop.circle", action: { [weak self] in self?.authorize() })])]
    }
    func authorize() {
        let auth = SeekMailManagementViewController { [weak self] in self?.reload() }
        navigationController?.pushViewController(auth, animated: true)
    }
    func mutate(_ block: @escaping () async throws -> Void, completion: (() -> Void)? = nil) {
        guard !submitting else { return }
        submitting = true
        Task {
            defer { submitting = false }
            do { try await block(); completion?() }
            catch {
                let message = (error as? SeekMailError)?.userMessage ?? error.localizedDescription
                let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: tr("确定"), style: .default))
                present(alert, animated: true)
            }
            reload()
        }
    }

    func prompt(_ title: String, message: String? = nil, fields: [String] = [], destructive: Bool = false,
                perform: @escaping ([String]) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for field in fields { alert.addTextField { $0.placeholder = field; $0.autocapitalizationType = .none } }
        alert.addAction(UIAlertAction(title: tr("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: tr("确定"), style: destructive ? .destructive : .default) { [weak alert] _ in
            perform(alert?.textFields?.map { ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) } ?? [])
        })
        present(alert, animated: true)
    }
    func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "row")
        let row = sections[indexPath.section].rows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = row.title
        content.secondaryText = row.subtitle
        content.textProperties.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: SeekMailFont.of(.body))
        content.secondaryTextProperties.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: SeekMailFont.of(.footnote))
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 3
        content.image = row.icon.flatMap { UIImage(systemName: $0) }
        content.imageProperties.tintColor = .label
        cell.contentConfiguration = content
        cell.accessoryView = nil
        cell.accessoryType = row.checked ? .checkmark : .none
        if row.count > 0 {
            let count = UILabel()
            count.text = row.count.formatted()
            count.font = .preferredFont(forTextStyle: .footnote)
            count.textColor = .secondaryLabel
            count.sizeToFit()
            cell.accessoryView = count
        }
        cell.selectionStyle = row.action == nil ? .none : .default
        cell.accessibilityTraits = row.action == nil ? .staticText : .button
        if row.checked { cell.accessibilityTraits.insert(.selected) }
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].rows[indexPath.row].action?()
    }
}
