import UIKit

/// 面板依附于实际安全区，系统移到侧面的标签栏不计入可用宽度。
final class SeekMailDrawer: SeekMailNativeTable {
    var current: SeekMailDestination = .inbox
    var selectedMailbox: Int64?
    var boxes: [Record] = []
    var folders: [Record] = []
    var tags: [Record] = []
    var account = "SeekMail"
    var choose: ((SeekMailDestination, Int64?) -> Void)?
    var manage: (() -> Void)?
    var bindKey: (() -> Void)?
    var login: (() -> Void)?
    var create: (() -> Void)?
    var markRead: (() -> Void)?
    var preferences: (() -> Void)?
    var keyProvider: SeekMailProvider<SeekMailAPI>?
    private var expanded = Set<String>()
    private var groups: [Record] = []
    var counts: [String: Int] = [:]
    private var failure: String?
    private let shade = UIButton(type: .custom)
    private let surface = UIView()
    private var panel: UIView { table }
    private var didAnimate = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        shade.backgroundColor = .label.withAlphaComponent(0.22)
        shade.accessibilityLabel = tr("关闭")
        shade.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        shade.frame = view.bounds
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(shade, belowSubview: table)
        let area = view.safeAreaLayoutGuide
        let trailing = view.constraints.filter { ($0.firstItem as? UIView) === table && $0.firstAttribute == .trailing }
        NSLayoutConstraint.deactivate(trailing)
        let preferred = table.widthAnchor.constraint(equalToConstant: 340)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([preferred, table.widthAnchor.constraint(lessThanOrEqualTo: area.widthAnchor, multiplier: 0.88)])
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.backgroundColor = .systemGroupedBackground
        surface.isUserInteractionEnabled = false
        view.insertSubview(surface, belowSubview: table)
        NSLayoutConstraint.activate([surface.leadingAnchor.constraint(equalTo: table.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: table.trailingAnchor), surface.topAnchor.constraint(equalTo: view.topAnchor),
            surface.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        table.backgroundColor = .systemGroupedBackground
        table.accessibilityIdentifier = "seek-mail-drawer"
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
        panel.transform = CGAffineTransform(translationX: view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? panel.bounds.width : -panel.bounds.width, y: 0)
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
                tags = try await keyProvider.request(.tags, as: [SeekMailTag].self).map { ["id": $0.id, "name": $0.name] }
            } else {
                let value = try await session.request("mailboxes")
                boxes = try SeekMailSiteSession.records(value, key: "owned")
                if let selectedMailbox, !boxes.contains(where: { $0.mailID == selectedMailbox }) { self.selectedMailbox = nil }
                folders = try SeekMailSiteSession.records(try await session.request("folders"))
                tags = try SeekMailSiteSession.records(try await session.request("tags"))
                groups = try SeekMailSiteSession.records(try await session.request("mailbox-groups"), key: "groups")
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

    private func toggle(_ key: String) {
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
        display()
    }
    private func select(_ item: SeekMailDestination, mailbox: Int64?) {
        let callback = choose
        finish { callback?(item, mailbox) }
    }
    private func display() {
        let box = boxes.first { $0.mailID == selectedMailbox }
        var first = [Row(title: account, icon: "person.crop.circle", action: { [weak self] in self?.finish(self?.manage) }),
                     Row(title: box?.mailText("address") ?? tr("全部邮箱"), icon: "tray.2", action: { [weak self] in self?.toggle("boxes") })]
        if let box { first.append(Row(title: tr("复制地址"), icon: "doc.on.doc", action: { UIPasteboard.general.string = box.mailText("address") })) }
        var result = [Section(nil, first)]
        if expanded.contains("boxes") {
            result.append(Section(nil, [Row(title: tr("全部邮箱"), checked: selectedMailbox == nil) { [weak self] in self?.select(.inbox, mailbox: nil) }]))
            let groupIDs = groups.compactMap(\.mailID)
            for group in [Int64?.none] + groupIDs.map({ Optional($0) }) {
                let members = boxes.filter {
                    let assigned = ($0["groupId"] as? NSNumber)?.int64Value
                    return group == (assigned.flatMap { groupIDs.contains($0) ? $0 : nil })
                }
                if !members.isEmpty {
                    result.append(Section(groups.first { $0.mailID == group }?.mailText("name"), members.map { item in
                        Row(title: item.mailText("address"), checked: selectedMailbox == item.mailID) { [weak self] in
                            self?.select(.inbox, mailbox: item.mailID)
                        }
                    }))
                }
            }
        }
        result.append(Section(nil, SeekMailDestination.standard.map { item in
            let count = counts[String(describing: item)] ?? 0
            return Row(title: item.name, icon: item.label.1, checked: item == current, count: count) { [weak self] in
                self?.select(item, mailbox: self?.selectedMailbox)
            }
        }))
        for (key, icon, records) in [("文件夹", "folder", folders), ("标签", "tag", tags)] {
            var rows = [Row(title: tr(key), icon: expanded.contains(key) ? "chevron.down" : "chevron.forward", action: { [weak self] in self?.toggle(key) })]
            if expanded.contains(key) {
                rows += records.compactMap { record in
                    guard let id = record.mailID else { return nil }
                    let name = record.mailText("name")
                    let item: SeekMailDestination = key == "文件夹" ? .folder(id, name) : .tag(id, name)
                    return Row(title: name, icon: icon, checked: current == item) { [weak self] in self?.select(item, mailbox: self?.selectedMailbox) }
                }
                rows.append(Row(title: tr(key == "文件夹" ? "新建文件夹" : "新建标签"), icon: "plus", action: { [weak self] in self?.addCollection(folder: key == "文件夹") }))
            }
            result.append(Section(nil, rows))
        }
        var tools = [Row(title: tr("新建邮箱"), icon: "plus", action: { [weak self] in self?.finish(self?.create) }),
                     Row(title: tr("邮箱管理"), icon: "tray.full", action: { [weak self] in self?.finish(self?.manage) }),
                     Row(title: tr("登录 SeekMail"), icon: "person.badge.key", action: { [weak self] in self?.finish(self?.login) }),
                     Row(title: tr("绑定 API Key"), icon: "key", action: { [weak self] in self?.finish(self?.bindKey) })]
        if let markRead { tools.append(Row(title: tr("全部标为已读"), icon: "envelope.open") { [weak self] in self?.finish(markRead) }) }
        if let preferences { tools.append(Row(title: tr("邮箱设置"), icon: "gearshape") { [weak self] in self?.finish(preferences) }) }
        result.append(Section(nil, tools))
        if let failure { result.append(Section(nil, [Row(title: failure, icon: "arrow.clockwise", action: { [weak self] in self?.reload() })])) }
        sections = result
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
