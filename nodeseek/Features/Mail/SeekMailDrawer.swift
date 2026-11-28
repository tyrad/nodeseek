import UIKit

/// 邮箱侧栏，布局对照网页手机版：账号、邮箱切换、写邮件、邮件文件夹、自定义文件夹和标签。
/// 面板依附于实际安全区，系统移到侧面的标签栏不计入可用宽度。
final class SeekMailDrawer: SeekMailNativeTable {
    override class var tableStyle: UITableView.Style { .plain }
    var current: SeekMailDestination = .inbox
    var selectedMailbox: Int64?
    var boxes: [Record] = []
    var folders: [Record] = []
    var tags: [Record] = []
    var account = ""
    var choose: ((SeekMailDestination, Int64?) -> Void)?
    var manage: (() -> Void)?
    var settings: (() -> Void)?
    var compose: (() -> Void)?
    var markRead: (() -> Void)?
    var keyProvider: SeekMailProvider<SeekMailAPI>?
    var counts: [String: Int] = [:]
    private var failure: String?
    private var collapsed = Set<String>()
    private let shade = UIButton(type: .custom)
    private let surface = UIView()
    private var panel: UIView { table }
    private var didAnimate = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        shade.accessibilityLabel = tr("关闭")
        shade.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        shade.frame = view.bounds
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(shade, belowSubview: table)
        let area = view.safeAreaLayoutGuide
        let trailing = view.constraints.filter { ($0.firstItem as? UIView) === table && $0.firstAttribute == .trailing }
        NSLayoutConstraint.deactivate(trailing)
        // 网页手机版：屏宽 85%，最宽 320。
        let preferred = table.widthAnchor.constraint(equalTo: area.widthAnchor, multiplier: 0.85)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([preferred, table.widthAnchor.constraint(lessThanOrEqualToConstant: 320)])
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.backgroundColor = .systemBackground
        surface.isUserInteractionEnabled = false
        view.insertSubview(surface, belowSubview: table)
        NSLayoutConstraint.activate([surface.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: table.trailingAnchor), surface.topAnchor.constraint(equalTo: view.topAnchor),
            surface.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        table.backgroundColor = .systemBackground
        table.accessibilityIdentifier = "seek-mail-drawer"
        table.tintColor = .label
        table.separatorStyle = .none
        table.register(DrawerCell.self, forCellReuseIdentifier: DrawerCell.reuseIdentifier)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(close))
        swipe.direction = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        table.addGestureRecognizer(swipe)
        table.sectionHeaderTopPadding = 0
        table.contentInsetAdjustmentBehavior = .never
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didAnimate else { return }
        didAnimate = true
        let offset = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? surface.bounds.width : -surface.bounds.width
        panel.transform = CGAffineTransform(translationX: offset, y: 0)
        surface.transform = panel.transform
        shade.alpha = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22) {
            self.panel.transform = .identity
            self.surface.transform = .identity
            self.shade.alpha = 1
        }
        UIAccessibility.post(notification: .screenChanged, argument: table)
    }

    @objc private func close() { dismiss(animated: false) }
    private func finish(_ action: (() -> Void)?) { dismiss(animated: false, completion: action) }

    override func reload() {
        display()
        load { [self] in
            if let keyProvider {
                let items = try await keyProvider.request(.tags, as: [SeekMailTag].self)
                tags = items.map { ["id": $0.id, "name": $0.name, "color": $0.color ?? ""] }
                display()
                // 账号名只在网页授权时能取到，取不到就保持 Key 的说明。
                if let profile = try? await session.request("user/profile") as? Record,
                   let name = profile["username"] as? String { account = name }
            } else {
                let value = try await session.request("mailboxes")
                boxes = try SeekMailSiteSession.records(value, key: "owned")
                if let selectedMailbox, !boxes.contains(where: { $0.mailID == selectedMailbox }) { self.selectedMailbox = nil }
                folders = try SeekMailSiteSession.records(try await session.request("folders"))
                tags = try SeekMailSiteSession.records(try await session.request("tags"))
                let query = selectedMailbox.map { ["mailbox_id": String($0)] } ?? [:]
                if let value = try? await session.request("mails/counts", query: query) as? [String: Int] { counts = value }
                if let profile = try await session.request("user/profile") as? Record,
                   let name = profile["username"] as? String { account = name }
            }
            try Task.checkCancellation()
            failure = nil
            display()
        }
    }
    override func showLoadError(_ error: Error) {
        failure = error.localizedDescription
        display()
    }

    private func select(_ item: SeekMailDestination, mailbox: Int64?) {
        let callback = choose
        finish { callback?(item, mailbox) }
    }

    private func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        display()
    }

    private func display() {
        updateHeader()
        var result = [Section(tr("邮件"), SeekMailDestination.standard.map { item in
            let count = counts[String(describing: item)] ?? 0
            return Row(title: item.name, icon: item.label.1, checked: item == current, count: count) { [weak self] in
                self?.select(item, mailbox: self?.selectedMailbox)
            }
        })]
        for (key, icon, records) in [("文件夹", "folder", folders), ("标签", "tag", tags)] {
            var rows: [Row] = []
            if !collapsed.contains(key) {
                rows = records.compactMap { record in
                    guard let id = record.mailID else { return nil }
                    let name = record.mailText("name")
                    let item: SeekMailDestination = key == "文件夹" ? .folder(id, name) : .tag(id, name)
                    // 标签用圆点颜色区分，subtitle 暂存颜色值交给单元格。
                    return Row(title: name, subtitle: key == "标签" ? record.mailText("color") : nil, icon: icon,
                               checked: current == item) { [weak self] in self?.select(item, mailbox: self?.selectedMailbox) }
                }
                if rows.isEmpty { rows.append(Row(title: tr(key == "文件夹" ? "暂无自定义文件夹" : "暂无标签"))) }
            }
            result.append(Section(tr(key), rows))
        }
        var tools: [Row] = []
        if let markRead { tools.append(Row(title: tr("全部标为已读"), icon: "envelope.open") { [weak self] in self?.finish(markRead) }) }
        tools.append(Row(title: tr("邮箱管理"), icon: "tray.full") { [weak self] in self?.finish(self?.manage) })
        if let failure { tools.append(Row(title: failure, icon: "arrow.clockwise", action: { [weak self] in self?.reload() })) }
        result.append(Section(" ", tools))
        sections = result
    }

    // MARK: - 顶部：账号、邮箱切换、写邮件

    private func updateHeader() {
        guard isViewLoaded else { return }
        let name = account.isEmpty ? "SeekMail" : account
        let avatar = UILabel()
        avatar.text = String(name.prefix(1)).uppercased()
        avatar.font = SeekMailFont.system(13, weight: .semibold)
        avatar.textColor = .systemBackground
        avatar.backgroundColor = .label
        avatar.textAlignment = .center
        avatar.layer.cornerRadius = 16
        avatar.clipsToBounds = true
        avatar.isAccessibilityElement = false
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: 32), avatar.heightAnchor.constraint(equalToConstant: 32)])
        let nameLabel = UILabel()
        nameLabel.text = name
        nameLabel.font = SeekMailFont.system(15, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var gearConfig = UIButton.Configuration.plain()
        gearConfig.image = UIImage(systemName: "gearshape")
        gearConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: SeekMailFont.system(16))
        gearConfig.baseForegroundColor = .secondaryLabel
        let gear = UIButton(configuration: gearConfig, primaryAction: UIAction { [weak self] _ in self?.finish(self?.settings) })
        gear.accessibilityLabel = tr("邮箱设置")
        gear.accessibilityIdentifier = "seek-mail-drawer-settings"
        gear.setContentHuggingPriority(.required, for: .horizontal)
        let accountRow = UIStackView(arrangedSubviews: [avatar, nameLabel, gear])
        accountRow.spacing = 10
        accountRow.alignment = .center

        let boxButton = makeMailboxButton()
        var composeConfig = UIButton.Configuration.filled()
        composeConfig.baseBackgroundColor = .label
        composeConfig.baseForegroundColor = .systemBackground
        composeConfig.cornerStyle = .medium
        composeConfig.image = UIImage(systemName: "square.and.pencil")
        composeConfig.imagePadding = 6
        composeConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: SeekMailFont.system(14, weight: .semibold))
        var composeTitle = AttributedString(tr("写邮件"))
        composeTitle.font = SeekMailFont.system(15, weight: .semibold)
        composeConfig.attributedTitle = composeTitle
        composeConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        let composeButton = UIButton(configuration: composeConfig, primaryAction: UIAction { [weak self] _ in self?.finish(self?.compose) })
        composeButton.accessibilityIdentifier = "seek-mail-drawer-compose"
        composeButton.isHidden = compose == nil

        let stack = UIStackView(arrangedSubviews: [accountRow, boxButton, composeButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12)
        stack.accessibilityIdentifier = "seek-mail-drawer-header"
        let width = table.bounds.width > 0 ? table.bounds.width : 320
        let size = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                                 verticalFittingPriority: .fittingSizeLevel)
        stack.frame = CGRect(origin: .zero, size: CGSize(width: width, height: size.height))
        table.tableHeaderView = stack
    }

    /// 和网页一样的下拉框：点开列出「全部邮箱」和每个地址，选中后回到当前文件夹。
    private func makeMailboxButton() -> UIButton {
        let selected = boxes.first { $0.mailID == selectedMailbox }?.mailText("address")
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "envelope")
        config.imagePadding = 8
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: SeekMailFont.system(14))
        config.baseForegroundColor = .label
        var title = AttributedString(selected ?? tr("全部邮箱"))
        title.font = SeekMailFont.system(15)
        config.attributedTitle = title
        config.titleLineBreakMode = .byTruncatingMiddle
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 32)
        config.background.strokeColor = .separator
        config.background.strokeWidth = 1
        config.background.cornerRadius = 8
        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .leading
        let chevron = UIImageView(image: UIImage(systemName: "chevron.down"))
        chevron.tintColor = .secondaryLabel
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: SeekMailFont.system(12, weight: .semibold))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(chevron)
        NSLayoutConstraint.activate([chevron.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -12),
                                     chevron.centerYAnchor.constraint(equalTo: button.centerYAnchor)])
        var actions = [UIAction(title: tr("全部邮箱"), state: selectedMailbox == nil ? .on : .off) { [weak self] _ in
            guard let self else { return }
            select(current, mailbox: nil)
        }]
        actions += boxes.compactMap { box in
            guard let id = box.mailID else { return nil }
            return UIAction(title: box.mailText("address"), state: id == selectedMailbox ? .on : .off) { [weak self] _ in
                guard let self else { return }
                select(current, mailbox: id)
            }
        }
        var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: actions)]
        if let selected {
            children.append(UIAction(title: tr("复制地址"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = selected
            })
        }
        button.menu = UIMenu(children: children)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = SeekMailL10n.format("切换邮箱：%@", selected ?? tr("全部邮箱"))
        button.accessibilityIdentifier = "seek-mail-drawer-mailbox"
        return button
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let header = table.tableHeaderView, abs(header.bounds.width - table.bounds.width) > 1 { updateHeader() }
    }

    // MARK: - 列表样式

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: DrawerCell.reuseIdentifier, for: indexPath) as! DrawerCell
        let isTag = sections[indexPath.section].title == tr("标签") && row.action != nil
        cell.configure(row: row, tagColor: isTag ? UIColor(seekMailHex: row.subtitle ?? "") ?? .secondaryLabel : nil)
        return cell
    }

    @objc func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let title = sections[section].title else { return nil }
        let label = UILabel()
        label.text = title.trimmingCharacters(in: .whitespaces)
        label.font = SeekMailFont.system(12, weight: .semibold)
        label.textColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [label])
        row.alignment = .center
        row.spacing = 4
        row.backgroundColor = .systemBackground
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 8)
        let key = title == tr("文件夹") ? "文件夹" : title == tr("标签") ? "标签" : nil
        if let key {
            let chevron = UIImageView(image: UIImage(systemName: collapsed.contains(key) ? "chevron.right" : "chevron.down"))
            chevron.tintColor = .secondaryLabel
            chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: SeekMailFont.system(10, weight: .semibold))
            row.insertArrangedSubview(chevron, at: 0)
            row.addArrangedSubview(UIView())
            var plus = UIButton.Configuration.plain()
            plus.image = UIImage(systemName: "plus")
            plus.baseForegroundColor = .secondaryLabel
            plus.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: SeekMailFont.system(14))
            let add = UIButton(configuration: plus, primaryAction: UIAction { [weak self] _ in self?.addCollection(folder: key == "文件夹") })
            add.accessibilityLabel = tr(key == "文件夹" ? "新建文件夹" : "新建标签")
            row.addArrangedSubview(add)
            let tap = UITapGestureRecognizer(target: self, action: #selector(headerTapped(_:)))
            row.addGestureRecognizer(tap)
            row.accessibilityIdentifier = "seek-mail-drawer-section-\(key)"
        }
        return row
    }

    @objc private func headerTapped(_ gesture: UITapGestureRecognizer) {
        guard let id = gesture.view?.accessibilityIdentifier else { return }
        toggle(id.hasSuffix("文件夹") ? "文件夹" : "标签")
    }

    private func addCollection(folder: Bool) {
        prompt(tr(folder ? "新建文件夹" : "新建标签"), fields: [tr("名称")]) { [weak self] values in
            guard let self, let name = values.first, !name.isEmpty else { return }
            mutate {
                if let keyProvider = self.keyProvider {
                    _ = try await keyProvider.request(folder ? .createFolder(name) : .createTag(name))
                    if folder { self.folders = try await keyProvider.folders().map { ["id": $0.id, "name": $0.name] } }
                } else {
                    _ = try await self.session.request(folder ? "folders" : "tags", method: "POST", body: ["name": name])
                }
            }
        }
    }
}

/// 侧栏行：选中项浅灰圆角底，和网页一致；标签用彩色圆点。
private final class DrawerCell: UITableViewCell {
    static let reuseIdentifier = "SeekMailDrawerCell"

    func configure(row: SeekMailNativeTable.Row, tagColor: UIColor?) {
        var content = UIListContentConfiguration.cell()
        content.text = row.title
        content.textProperties.font = SeekMailFont.system(15, weight: row.checked ? .semibold : .regular)
        content.textProperties.color = row.action == nil ? .secondaryLabel : .label
        content.textProperties.numberOfLines = 1
        content.imageToTextPadding = 12
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8)
        if let tagColor {
            content.image = UIImage(systemName: "circle.fill")
            content.imageProperties.tintColor = tagColor
            content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 9)
        } else if let icon = row.icon, row.action != nil {
            content.image = UIImage(systemName: icon)
            content.imageProperties.tintColor = .label
            content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: SeekMailFont.system(15))
        }
        content.imageProperties.reservedLayoutSize = CGSize(width: 20, height: 0)
        contentConfiguration = content
        var background = UIBackgroundConfiguration.listPlainCell()
        background.backgroundColor = row.checked ? .tertiarySystemFill : .clear
        background.cornerRadius = 8
        background.backgroundInsets = NSDirectionalEdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8)
        backgroundConfiguration = background
        if row.count > 0 {
            let count = UILabel()
            count.text = row.count > 999 ? "999+" : row.count.formatted()
            count.font = SeekMailFont.system(12, weight: .medium)
            count.textColor = .secondaryLabel
            count.sizeToFit()
            accessoryView = count
        } else {
            accessoryView = nil
        }
        accessoryType = .none
        selectionStyle = row.action == nil ? .none : .default
        accessibilityTraits = row.action == nil ? .staticText : row.checked ? [.button, .selected] : .button
    }
}

private extension UIColor {
    /// 网站给标签存的是 #RRGGBB。
    convenience init?(seekMailHex: String) {
        var hex = seekMailHex.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
