import UIKit

/// 添加 / 编辑探针：填写地址后自动测试连接，确认能读到服务器后才能保存。
final class ProbeInstanceEditorViewController: UITableViewController {
    private var keyboardDismissCoordinator: KeyboardDismissCoordinator?
    private enum Section: Int, CaseIterable {
        case panel, connection, servers, delete
    }

    private enum PanelRow: Int, CaseIterable {
        case type, url, name, apiKey
    }

    private enum ConnectionState: Equatable {
        case idle
        case testing
        case success(version: String?, count: Int)
        case failure(ProbeFetchError)
        case invalidURL
    }

    private let store: ProbeInstanceStore
    private let service: ProbeFetching
    private let registry: ProbeAdapterRegistry
    private let existing: ProbeInstance?
    private var adapterID: String
    private var urlText: String
    private var nameText: String
    private var apiKeyText = ""
    private var savedAPIKey: String?
    private var nodes: [ProbeNode] = []
    private var hiddenNodeIDs: Set<String>
    private var connection = ConnectionState.idle
    /// 测试成功时的地址；地址改动后需要重新测试。
    private var verifiedURL: URL?
    private var testTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?

    init(instance: ProbeInstance?, store: ProbeInstanceStore = .shared,
         service: ProbeFetching = ProbeService.shared, registry: ProbeAdapterRegistry = .shared) {
        self.existing = instance
        self.store = store
        self.service = service
        self.registry = registry
        adapterID = instance?.adapterID ?? registry.engines.first?.spec.id ?? "komari"
        urlText = instance?.baseURL.absoluteString ?? ""
        nameText = instance?.name ?? ""
        hiddenNodeIDs = instance?.hiddenNodeIDs ?? []
        super.init(style: .insetGrouped)
        title = instance == nil ? AppL10n.text("添加探针") : AppL10n.text("编辑探针")
        if let instance, let snapshot = store.snapshot(for: instance.id) {
            nodes = ProbeServer.ordered(
                snapshot: snapshot, instance: ProbeInstance(id: instance.id, name: instance.name, baseURL: instance.baseURL,
                                                            adapterID: instance.adapterID, nodeOrder: instance.nodeOrder)
            ).map(\.node)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboardDismissCoordinator = KeyboardDismissCoordinator(rootView: view, backgrounds: [view])
        tableView.register(ProbeTextFieldCell.self, forCellReuseIdentifier: ProbeTextFieldCell.reuseIdentifier)
        tableView.keyboardDismissMode = .onDrag
        tableView.insetsContentViewsToSafeArea = true
        // 服务器分组始终可拖动排序。
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let save = UIBarButtonItem(title: AppL10n.text("保存"), primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        save.accessibilityIdentifier = "probe-editor-save"
        navigationItem.rightBarButtonItem = save
        isModalInPresentation = true
        if let existing {
            do {
                savedAPIKey = try store.apiKey(for: existing)
                apiKeyText = savedAPIKey ?? ""
                if adapterID != "nezha" { testConnection() }
                else if existing.authMode == .token && savedAPIKey == nil { connection = .failure(.credentialUnavailable) }
            } catch {
                connection = .failure(.credentialUnavailable)
            }
        }
        updateSaveButton()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if existing == nil, let cell = tableView.cellForRow(at: IndexPath(row: PanelRow.url.rawValue, section: Section.panel.rawValue)) as? ProbeTextFieldCell {
            cell.textField.becomeFirstResponder()
        }
    }

    // MARK: - 连接

    private var normalizedURL: URL? {
        ProbeAdapterEngine.normalizedBaseURL(urlText)
    }

    private var usesAPIKey: Bool { adapterID == "komari" || adapterID == "nezha" }

    private var apiKey: String? {
        let trimmed = apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        return usesAPIKey && !trimmed.isEmpty ? trimmed : nil
    }

    private var canClearSavedAPIKey: Bool {
        adapterID == "komari" && existing?.adapterID == adapterID && savedAPIKey != nil && apiKey == nil && existing?.baseURL == normalizedURL
    }

    private func restoreAPIKeyForEndpoint(updateVisibleCell: Bool = true) {
        apiKeyText = usesAPIKey && existing?.adapterID == adapterID && existing?.baseURL == normalizedURL ? savedAPIKey ?? "" : ""
        guard updateVisibleCell, usesAPIKey else { return }
        let index = IndexPath(row: PanelRow.apiKey.rawValue, section: Section.panel.rawValue)
        if let cell = tableView.cellForRow(at: index) as? ProbeTextFieldCell {
            cell.textField.text = apiKeyText
        }
    }

    private func scheduleTest() {
        debounceTask?.cancel()
        testTask?.cancel()
        verifiedURL = nil
        connection = .idle
        reloadConnection()
        guard adapterID != "nezha" else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.testConnection()
        }
    }

    private func testConnection() {
        debounceTask?.cancel()
        testTask?.cancel()
        verifiedURL = nil
        guard let url = normalizedURL else {
            connection = urlText.trimmingCharacters(in: .whitespaces).isEmpty ? .idle : .invalidURL
            reloadConnection()
            return
        }
        connection = .testing
        reloadConnection()
        let adapterID = adapterID
        let apiKey = apiKey
        let service = service
        testTask = Task { [weak self] in
            do {
                let info = try await service.testConnection(baseURL: url, adapterID: adapterID, apiKey: apiKey)
                guard !Task.isCancelled, let self else { return }
                verifiedURL = url
                connection = .success(version: info.version, count: info.nodes.count)
                if nameText.trimmingCharacters(in: .whitespaces).isEmpty, let host = url.host {
                    nameText = host
                    // 直接改输入框，不重载这一行，避免打断正在编辑的地址输入。
                    let nameIndex = IndexPath(row: PanelRow.name.rawValue, section: Section.panel.rawValue)
                    (tableView.cellForRow(at: nameIndex) as? ProbeTextFieldCell)?.textField.text = host
                }
                // 服务器数量会变，数据和表格刷新必须放在同一次更新里，否则行数校验会失败。
                applyNodes(info.nodes)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                connection = .failure(ProbeFetchError.from(error))
            }
            self?.reloadConnectionAndServers()
        }
    }

    /// 保留用户已排好的顺序，新出现的节点接在后面。
    private func applyNodes(_ fresh: [ProbeNode]) {
        let freshByID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = nodes.compactMap { freshByID[$0.id] }
        let keptIDs = Set(kept.map(\.id))
        nodes = kept + fresh.sorted { ($0.weight, $0.name) < ($1.weight, $1.name) }.filter { !keptIDs.contains($0.id) }
    }

    private func reloadConnectionAndServers() {
        tableView.reloadSections(IndexSet([Section.connection.rawValue, Section.servers.rawValue]), with: .automatic)
        updateSaveButton()
    }

    private func reloadConnection() {
        tableView.reloadSections(IndexSet(integer: Section.connection.rawValue), with: .none)
        updateSaveButton()
    }

    private func updateSaveButton() {
        navigationItem.rightBarButtonItem?.isEnabled = (verifiedURL != nil && verifiedURL == normalizedURL)
            || canClearSavedAPIKey
    }

    private func save() {
        guard let url = normalizedURL, url == verifiedURL || canClearSavedAPIKey else { return }
        let name = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let panelOrder = nodes.map(\.id)
        var instance = existing ?? ProbeInstance(name: name, baseURL: url, adapterID: adapterID)
        instance.name = name.isEmpty ? (url.host ?? AppL10n.text("探针")) : name
        if instance.baseURL != url {
            // 换了面板地址，旧的别名和顺序不再对应。
            instance.aliases = [:]
        }
        instance.baseURL = url
        if existing?.adapterID != adapterID {
            // 换了探针类型后，节点 ID 对不上，旧别名不再使用。
            instance.aliases = [:]
        }
        instance.adapterID = adapterID
        if adapterID == "nezha" {
            let mode: ProbeInstance.AuthMode = apiKey == nil ? .guest : .token
            if existing?.baseURL != url || existing?.adapterID != adapterID || mode != instance.authMode
                || savedAPIKey != apiKey || instance.configurationID == nil || instance.nezhaFailure != nil {
                instance.configurationID = UUID()
            }
            instance.authMode = mode
        } else {
            instance.authMode = nil
            instance.configurationID = nil
        }
        if url == verifiedURL {
            instance.hiddenNodeIDs = hiddenNodeIDs.intersection(panelOrder)
            instance.nodeOrder = panelOrder
        }
        do {
            try store.save(instance, apiKey: apiKey)
        } catch {
            connection = .failure(.credentialUnavailable)
            reloadConnection()
            return
        }
        Task { [service] in await service.forget(instanceID: instance.id) }
        dismiss(animated: true)
    }

    private func adapterName(_ engine: ProbeAdapterEngine) -> String {
        engine.spec.id == "nezha" ? NSLocalizedString("哪吒", tableName: "Probe", comment: "") : engine.spec.name
    }

    /// 换类型后节点 ID 不再对应，需要重新测试。
    private func presentTypePicker() {
        let engines = registry.engines
        guard engines.count > 1 else { return }
        let alert = UIAlertController(title: AppL10n.text("探针类型"), message: nil, preferredStyle: .actionSheet)
        for engine in engines {
            let id = engine.spec.id
            alert.addAction(UIAlertAction(title: adapterName(engine), style: .default) { [weak self] _ in
                self?.selectAdapter(id)
            })
        }
        alert.addAction(UIAlertAction(title: AppL10n.text("取消"), style: .cancel))
        let typeIndex = IndexPath(row: PanelRow.type.rawValue, section: Section.panel.rawValue)
        if let cell = tableView.cellForRow(at: typeIndex) {
            alert.popoverPresentationController?.sourceView = cell
            alert.popoverPresentationController?.sourceRect = cell.bounds
        } else {
            alert.popoverPresentationController?.sourceView = tableView
        }
        present(alert, animated: true)
    }

    func selectAdapter(_ id: String) {
        guard id != adapterID, registry.engine(id: id) != nil else { return }
        adapterID = id
        restoreAPIKeyForEndpoint(updateVisibleCell: false)
        verifiedURL = nil
        nodes = []
        hiddenNodeIDs = []
        // 类型行和服务器列表一起刷新。只刷名称行时，服务器从有到无会触发表格行数校验失败。
        tableView.reloadSections(IndexSet([Section.panel.rawValue, Section.servers.rawValue]), with: .none)
        scheduleTest()
    }

    private func connectionDetail(version: String?, count: Int) -> String {
        let name = registry.engine(id: adapterID).map(adapterName)
        let versionText = version.map { value in name.map { "\($0) \(value)" } ?? value }
        return [versionText, AppL10n.format("%@ 台服务器", count)].compactMap { $0 }.joined(separator: " · ")
    }

    private func confirmDelete() {
        guard let existing else { return }
        let alert = UIAlertController(title: AppL10n.format("删除“%@”？", existing.name), message: AppL10n.text("只删除本机的配置和缓存，不影响面板。"), preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: AppL10n.text("删除探针"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            guard store.remove(id: existing.id) else {
                connection = .failure(.credentialUnavailable)
                reloadConnection()
                return
            }
            Task { [service] in await service.forget(instanceID: existing.id) }
            dismiss(animated: true)
        })
        alert.addAction(UIAlertAction(title: AppL10n.text("取消"), style: .cancel))
        alert.popoverPresentationController?.sourceView = tableView
        present(alert, animated: true)
    }

    // MARK: - 表格

    override func numberOfSections(in tableView: UITableView) -> Int {
        existing == nil ? Section.allCases.count - 1 : Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .panel: return usesAPIKey ? PanelRow.allCases.count : PanelRow.allCases.count - 1
        case .connection: return 1
        case .servers: return nodes.count
        case .delete: return 1
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .servers: return nodes.isEmpty ? nil : AppL10n.format("服务器 · 显示 %1$@/%2$@", nodes.count - hiddenNodeIDs.intersection(nodes.map(\.id)).count, nodes.count)
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .panel:
            if adapterID == "nezha" {
                return NSLocalizedString("公开面板只需 HTTPS 地址。私有面板需填写哪吒 V2 API Token，并授予清单读取权限。", tableName: "Probe", comment: "")
            }
            if usesAPIKey {
                return NSLocalizedString("Komari 支持公开面板或使用 API Key 的私有面板。面板需要使用 HTTPS。", tableName: "Probe", comment: "")
            }
            let summary = registry.engine(id: adapterID)?.spec.summary.map(AppL10n.text) ?? AppL10n.text("只读取游客可见的数据，不需要账号密码。")
            return AppL10n.format("%@面板需要使用 HTTPS。", summary)
        case .servers: return nodes.isEmpty ? nil : AppL10n.text("点按切换是否显示，拖动调整顺序。")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .panel: return panelCell(PanelRow(rawValue: indexPath.row) ?? .type, indexPath: indexPath)
        case .connection: return connectionCell()
        case .servers: return serverCell(nodes[indexPath.row])
        case .delete, .none:
            let cell = UITableViewCell()
            var content = cell.defaultContentConfiguration()
            content.text = AppL10n.text("删除探针")
            content.textProperties.color = .systemRed
            content.textProperties.alignment = .center
            cell.contentConfiguration = content
            cell.accessibilityIdentifier = "probe-editor-delete"
            return cell
        }
    }

    private func panelCell(_ row: PanelRow, indexPath: IndexPath) -> UITableViewCell {
        switch row {
        case .type:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.textLabel?.text = AppL10n.text("类型")
            cell.detailTextLabel?.text = registry.engine(id: adapterID).map(adapterName) ?? adapterID
            cell.accessibilityIdentifier = "probe-editor-type"
            if registry.engines.count > 1 {
                cell.selectionStyle = .default
                cell.accessoryType = .disclosureIndicator
            } else {
                cell.selectionStyle = .none
            }
            return cell
        case .url, .name, .apiKey:
            let cell = tableView.dequeueReusableCell(withIdentifier: ProbeTextFieldCell.reuseIdentifier, for: indexPath) as! ProbeTextFieldCell
            switch row {
            case .url:
                cell.configure(title: AppL10n.text("地址"), text: urlText, placeholder: "probe.example.com", keyboard: .URL) { [weak self] text in
                    guard let self else { return }
                    let previousURL = normalizedURL
                    urlText = text
                    if normalizedURL != previousURL { restoreAPIKeyForEndpoint() }
                    scheduleTest()
                }
                cell.textField.accessibilityIdentifier = "probe-editor-url"
            case .name:
                cell.configure(title: AppL10n.text("名称"), text: nameText, placeholder: AppL10n.text("默认使用域名"), keyboard: .default) { [weak self] text in
                    self?.nameText = text
                }
                cell.textField.accessibilityIdentifier = "probe-editor-name"
            case .apiKey:
                cell.configure(
                    title: NSLocalizedString(adapterID == "nezha" ? "API Token" : "API Key", tableName: "Probe", comment: ""),
                    text: apiKeyText,
                    placeholder: NSLocalizedString("可选", tableName: "Probe", comment: ""),
                    keyboard: .asciiCapable,
                    isSecure: true
                ) { [weak self] text in
                    self?.apiKeyText = text
                    self?.scheduleTest()
                }
                cell.textField.accessibilityIdentifier = "probe-editor-api-key"
            case .type:
                break
            }
            return cell
        }
    }

    private func connectionCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessoryView = nil
        switch connection {
        case .idle:
            cell.textLabel?.text = AppL10n.text("测试连接")
            cell.textLabel?.textColor = .label
            cell.detailTextLabel?.text = adapterID == "nezha" ? nil : AppL10n.text("填写地址后会自动测试")
            cell.imageView?.image = UIImage(systemName: "bolt.horizontal.circle")
        case .testing:
            cell.textLabel?.text = AppL10n.text("正在连接…")
            cell.textLabel?.textColor = .secondaryLabel
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
            cell.imageView?.image = UIImage(systemName: "bolt.horizontal.circle")
        case .success(let version, let count):
            cell.textLabel?.text = AppL10n.text("连接成功")
            cell.textLabel?.textColor = .label
            cell.detailTextLabel?.text = connectionDetail(version: version, count: count)
            cell.imageView?.image = UIImage(systemName: "checkmark.circle.fill")
            cell.imageView?.tintColor = .systemGreen
        case .failure(let error):
            cell.textLabel?.text = AppL10n.text("连接失败，点按重试")
            cell.textLabel?.textColor = .systemRed
            cell.detailTextLabel?.text = error.message(forAdapter: adapterID)
            cell.imageView?.image = UIImage(systemName: "exclamationmark.triangle.fill")
            cell.imageView?.tintColor = .systemRed
        case .invalidURL:
            cell.textLabel?.text = AppL10n.text("地址无效")
            cell.textLabel?.textColor = .systemRed
            cell.detailTextLabel?.text = AppL10n.text("请填写 HTTPS 面板地址，例如 probe.example.com")
            cell.imageView?.image = UIImage(systemName: "link.badge.plus")
            cell.imageView?.tintColor = .systemRed
        }
        if case .success = connection {} else if case .failure = connection {} else {
            cell.imageView?.tintColor = .secondaryLabel
        }
        cell.accessibilityIdentifier = "probe-editor-connection"
        return cell
    }

    private func serverCell(_ node: ProbeNode) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let hidden = hiddenNodeIDs.contains(node.id)
        cell.textLabel?.text = [node.region, node.name].compactMap { $0 }.joined(separator: " ")
        cell.textLabel?.textColor = hidden ? .secondaryLabel : .label
        cell.detailTextLabel?.text = [node.group, node.os].compactMap { $0 }.joined(separator: " · ")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: hidden ? "circle" : "checkmark.circle.fill")
        cell.imageView?.tintColor = hidden ? .tertiaryLabel : .label
        cell.accessibilityTraits = hidden ? .button : [.button, .selected]
        cell.accessibilityHint = hidden ? AppL10n.text("点按显示") : AppL10n.text("点按隐藏")
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        switch Section(rawValue: indexPath.section) {
        case .panel:
            return indexPath.row == PanelRow.type.rawValue && registry.engines.count > 1
        case .connection:
            if case .testing = connection { return false }
            return true
        default: return true
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .panel:
            if indexPath.row == PanelRow.type.rawValue { presentTypePicker() }
        case .connection: testConnection()
        case .servers:
            let id = nodes[indexPath.row].id
            if hiddenNodeIDs.remove(id) == nil { hiddenNodeIDs.insert(id) }
            tableView.reloadSections(IndexSet(integer: Section.servers.rawValue), with: .none)
        case .delete: confirmDelete()
        default: break
        }
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == Section.servers.rawValue
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        guard proposed.section == Section.servers.rawValue else {
            return IndexPath(row: proposed.section < Section.servers.rawValue ? 0 : nodes.count - 1, section: Section.servers.rawValue)
        }
        return proposed
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let node = nodes.remove(at: source.row)
        nodes.insert(node, at: destination.row)
    }
}

/// 标题 + 输入框的表单行。
final class ProbeTextFieldCell: UITableViewCell {
    static let reuseIdentifier = "ProbeTextFieldCell"

    let textField = UITextField()
    private let titleLabel = UILabel()
    private lazy var stack = UIStackView(arrangedSubviews: [titleLabel, textField])
    private var onChange: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        titleLabel.font = AppTypography.font(.body)
        titleLabel.numberOfLines = 0
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        textField.font = AppTypography.font(.body)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.clearButtonMode = .whileEditing
        textField.addAction(UIAction { [weak self] _ in self?.onChange?(self?.textField.text ?? "") }, for: .editingChanged)
        textField.addAction(UIAction { [weak self] _ in self?.textField.resignFirstResponder() }, for: .editingDidEndOnExit)
        stack.axis = .horizontal
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, text: String, placeholder: String, keyboard: UIKeyboardType,
                   isSecure: Bool = false, onChange: @escaping (String) -> Void) {
        titleLabel.text = title
        textField.isSecureTextEntry = isSecure
        textField.text = text
        textField.placeholder = placeholder
        textField.keyboardType = keyboard
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.textContentType = keyboard == .URL ? .URL : nil
        textField.spellCheckingType = isSecure ? .no : .default
        textField.returnKeyType = .done
        textField.accessibilityLabel = title
        self.onChange = onChange
    }
}
