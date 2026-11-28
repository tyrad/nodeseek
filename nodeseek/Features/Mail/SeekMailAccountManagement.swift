import UIKit

final class SeekMailAccountManagement: SeekMailNativeTable {
    var changed: (() -> Void)?
    var created: ((String) -> Void)?
    var showCreateOnLoad = false
    private var boxes: [Record] = []
    private var groups: [Record] = []
    private var account = ""
    private var userID: Int64?

    override func reload() {
        title = tr("邮箱管理")
        load { [self] in
            let profile = try await session.request("user/profile") as? Record
            let result = try await session.request("mailboxes")
            let owned = try SeekMailSiteSession.records(result, key: "owned")
            let groupList = try SeekMailSiteSession.records(try await session.request("mailbox-groups"), key: "groups")
            try Task.checkCancellation()
            boxes = owned
            groups = groupList
            account = profile?.mailText("username") ?? ""
            userID = profile?.mailID
            sections = [
                Section(account, [Row(title: tr("新建邮箱"), icon: "plus", action: { [weak self] in self?.newMailbox() }),
                                  Row(title: tr("邮箱转让"), icon: "arrow.left.arrow.right", action: { [weak self] in self?.transfers() }),
                                  Row(title: tr("邮箱共享"), icon: "person.2.badge.key", action: { [weak self] in
                                      guard let self else { return }
                                      let page = SeekMailSharing()
                                      page.changed = { [weak self] in self?.changed?(); self?.reload() }
                                      navigationController?.pushViewController(page, animated: true)
                                  }),
                                  Row(title: tr("联系人"), icon: "person.2", action: { [weak self] in self?.contacts() }),
                                  Row(title: tr("邮箱分组"), icon: "folder", action: { [weak self] in self?.organize() })]),
                Section(tr("我的邮箱"), owned.map { box in
                    Row(title: box.mailText("address"), subtitle: box.mailText("alias"),
                        icon: box["isLocked"] as? Bool == true ? "lock" : "envelope") { [weak self] in self?.options(box) }
                })
            ]
            let holds = try SeekMailSiteSession.records(try await session.request("mailbox-release-holds"), key: "data")
            try Task.checkCancellation()
            if !holds.isEmpty {
                sections.append(Section(tr("待释放邮箱"), holds.compactMap { item in
                    guard let id = item["mailboxId"] as? NSNumber else { return nil }
                    return Row(title: item.mailText("address"), subtitle: item.mailText("releaseAfter")) { [weak self] in
                        guard let self else { return }
                        prompt(tr("恢复邮箱"), message: item.mailText("address")) { _ in
                            self.mutate({ _ = try await self.session.request("mailbox-release-holds/\(id)/restore", method: "POST") },
                                        completion: self.changed)
                        }
                    }
                }))
            }
            sections.append(Section(nil, [Row(title: tr("退出 SeekMail"), icon: "rectangle.portrait.and.arrow.right") { [weak self] in
                guard let self else { return }
                prompt(tr("退出 SeekMail"), message: account) { _ in
                    self.mutate({ _ = try await self.session.request("auth/logout", method: "POST") }) {
                        self.session.reset()
                        self.changed?()
                        self.navigationController?.popViewController(animated: true)
                    }
                }
            }]))
            if showCreateOnLoad { showCreateOnLoad = false; newMailbox() }
        }
    }

    private func newMailbox() {
        let page = SeekMailSiteCreate()
        page.changed = { [weak self] in self?.changed?(); self?.reload() }
        page.created = created
        navigationController?.pushViewController(page, animated: true)
    }
    private func transfers(_ selected: Record? = nil) {
        let page = SeekMailTransferList()
        page.selected = selected
        page.userID = userID
        page.changed = { [weak self] in self?.changed?(); self?.reload() }
        navigationController?.pushViewController(page, animated: true)
    }
    private func contacts() {
        let page = SeekMailContacts()
        navigationController?.pushViewController(page, animated: true)
    }
    private func organize() {
        let page = SeekMailOrganizer()
        page.changed = { [weak self] in self?.reload() }
        navigationController?.pushViewController(page, animated: true)
    }
    private func options(_ box: Record) {
        guard let id = box.mailID else { return }
        let page = SeekMailNativeTable()
        page.title = box.mailText("address")
        let write: (String, Record) -> Void = { [weak self, weak page] path, body in
            guard let self, let page else { return }
            page.mutate({ _ = try await page.session.request("mailboxes/\(id)/" + path, method: "PUT", body: body) }) {
                self.changed?()
                self.reload()
                page.navigationController?.popViewController(animated: true)
            }
        }
        var rows = [Row(title: tr("复制地址"), icon: "doc.on.doc", action: { UIPasteboard.general.string = box.mailText("address") }),
                    Row(title: tr("邮箱别名"), icon: "pencil", action: { [weak page] in
                        page?.prompt(self.tr("邮箱别名"), fields: [self.tr("名称")]) { write("alias", ["alias": $0.first ?? ""]) }
                    })]
        for (field, path, label) in [("isPinned", "pinned", "置顶"), ("isLocked", "lock", "锁定邮箱"), ("doNotDisturb", "dnd", "免打扰")] {
            let enabled = box[field] as? Bool == true
            rows.append(Row(title: tr(label), checked: enabled) { [weak page] in
                page?.prompt(self.tr(enabled ? "关闭" : "启用") + " · " + self.tr(label), message: box.mailText("address")) { _ in write(path, ["enabled": !enabled]) }
            })
        }
        rows.append(Row(title: tr("转发设置"), subtitle: box["forwardTo"] as? String, icon: "arrowshape.turn.up.right") { [weak self, weak page] in
            guard let self else { return }
            let forward = SeekMailForwarding()
            forward.mailbox = box
            forward.changed = { [weak self, weak page] in
                self?.reload()
                if let self { page?.navigationController?.popToViewController(self, animated: true) }
            }
            navigationController?.pushViewController(forward, animated: true)
        })
        if box["isLocked"] as? Bool != true {
            rows.append(Row(title: tr("邮箱转让"), icon: "arrow.left.arrow.right") { [weak self] in self?.transfers(box) })
            rows.append(Row(title: tr("释放邮箱"), icon: "minus.circle") { [weak page, weak self] in
                guard let self, let page else { return }
                let message = box.mailText("address") + "\n" + tr("保留期内邮箱暂停使用，可以恢复。到期后邮件将被永久清理。")
                page.prompt(tr("释放邮箱"), message: message, destructive: true) { _ in
                    page.mutate({ _ = try await self.session.request("mailboxes/\(id)", method: "DELETE") }) {
                        self.changed?(); self.reload(); page.navigationController?.popViewController(animated: true)
                    }
                }
            })
        }
        let assigned = (box["groupId"] as? NSNumber)?.int64Value
        let grouping = [Row(title: tr("未分组"), checked: assigned == nil) { write("group", ["groupId": NSNull()]) }] +
            groups.compactMap { item -> Row? in
                guard let id = item.mailID else { return nil }
                return Row(title: item.mailText("name"), checked: assigned == id) { write("group", ["groupId": id]) }
            }
        page.sections = [Section(nil, rows), Section(tr("邮箱分组"), grouping)]
        navigationController?.pushViewController(page, animated: true)
    }
}

final class SeekMailSiteCreate: SeekMailNativeTable {
    var created: ((String) -> Void)?
    var changed: (() -> Void)?
    private var domains: [String] = []
    private var domain = ""
    private var prefix = ""
    private var available: String?
    private var feedback = ""
    private var limit: Int?
    private var address: String { prefix + "@" + domain }
    override func reload() {
        title = tr("新建邮箱")
        load { [self] in
            let rows = try SeekMailSiteSession.records(try await session.request("domains"))
            let quota = try await session.request("mailboxes/weekly-limit") as? Record
            try Task.checkCancellation()
            domains = rows.map { $0.mailText("domain").trimmingCharacters(in: CharacterSet(charactersIn: "@")) }.filter { !$0.isEmpty }
            if !domains.contains(domain) { domain = domains.first ?? ""; available = nil }
            limit = quota?["limit"] as? Int
            display()
        }
    }
    private func display() {
        var rows = [Row(title: prefix.isEmpty ? tr("地址前缀") : prefix, icon: "pencil", action: { [weak self] in
            guard let self else { return }
            prompt(tr("地址前缀"), fields: [tr("地址前缀")]) { fields in
                self.prefix = fields.first ?? ""; self.available = nil; self.feedback = ""; self.display()
            }
        })]
        rows += domains.map { domain in Row(title: "@" + domain, checked: domain == self.domain) { [weak self] in
            self?.domain = domain; self?.available = nil; self?.feedback = ""; self?.display()
        } }
        var actions = [Row]()
        if !domain.isEmpty && !prefix.isEmpty {
            actions.append(Row(title: tr("检查可用性"), subtitle: address, icon: "magnifyingglass") { [weak self] in self?.check() })
        }
        if available == address {
            actions.append(Row(title: tr("确认创建"), icon: "plus") { [weak self] in self?.confirm() })
        }
        let quota = limit.map { SeekMailL10n.format("每周上限 %@ 个", String($0)) }
        sections = [Section(quota, rows), Section(feedback.isEmpty ? nil : feedback, actions)]
    }
    private func check() {
        let requested = address
        available = nil
        load { [self] in
            guard let result = try await session.request("mailboxes/check", query: ["address": requested]) as? Record,
                  let ok = result["available"] as? Bool else { throw URLError(.cannotParseResponse) }
            try Task.checkCancellation()
            guard requested == address else { return }
            available = ok ? requested : nil
            feedback = result["message"] as? String ?? result["reason"] as? String ?? tr(ok ? "可以使用" : "这个地址不可用")
            display()
        }
    }
    private func confirm() {
        guard available == address else { return }
        let requested = address
        prompt(tr("确认创建"), message: requested + "\n" + tr("创建将占用邮箱配额。短地址或单词地址可能需要支付星辰。")) { [weak self] _ in
            guard let self else { return }
            available = nil
            display()
            mutate({
                // 即使连接在服务端写入后中断，返回时也应重新读取归属。
                defer { self.changed?() }
                _ = try await self.session.request("mailboxes", method: "POST", body: ["address": requested])
            }) { self.created?(requested); self.navigationController?.popViewController(animated: true) }
        }
    }
}

final class SeekMailContacts: SeekMailNativeTable {
    override func reload() {
        title = tr("联系人")
        load { [self] in
            let result = try await session.request("contacts", query: ["limit": "200"])
            let contacts = try SeekMailSiteSession.records(result, key: "contacts")
            try Task.checkCancellation()
            sections = [Section(nil, [Row(title: tr("新建联系人"), icon: "person.badge.plus", action: { [weak self] in self?.edit(nil) })]),
                        Section(nil, contacts.map { item in Row(title: item.mailText("email"), subtitle: item.mailText("name")) { [weak self] in self?.edit(item) } })]
        }
    }
    private func edit(_ item: Record?) {
        let id = item?.mailID
        prompt(tr(id == nil ? "新建联系人" : "编辑联系人"), message: item?.mailText("email"), fields: [tr("名称"), tr("邮箱地址")]) { [weak self] fields in
            guard let self, fields.count == 2, !fields[1].isEmpty else { return }
            mutate { _ = try await self.session.request(id.map { "contacts/\($0)" } ?? "contacts", method: id == nil ? "POST" : "PUT",
                                                       body: ["name": fields[0], "email": fields[1]]) }
        }
    }
}

final class SeekMailOrganizer: SeekMailNativeTable {
    var changed: (() -> Void)?
    override func reload() {
        title = tr("邮箱分组")
        load { [self] in
            let boxes = try SeekMailSiteSession.records(try await session.request("mailboxes"), key: "owned")
            let groups = try SeekMailSiteSession.records(try await session.request("mailbox-groups"), key: "groups")
            try Task.checkCancellation()
            sections = [Section(nil, [Row(title: tr("新建分组"), icon: "plus") { [weak self] in
                guard let self else { return }
                prompt(tr("新建分组"), fields: [tr("名称")]) { values in
                    guard let name = values.first, !name.isEmpty else { return }
                    self.mutate({ _ = try await self.session.request("mailbox-groups", method: "POST", body: ["name": name]) }, completion: self.changed)
                }
            }]), order(groups, group: true), order(boxes, group: false)]
        }
    }
    private func order(_ rows: [Record], group: Bool) -> Section {
        Section(tr(group ? "分组顺序" : "邮箱顺序"), rows.enumerated().map { offset, row in
            Row(title: row.mailText(group ? "name" : "address"), icon: "arrow.up.arrow.down") { [weak self] in
                guard let self else { return }
                prompt(tr("移到第几位"), fields: ["1–\(rows.count)"]) { values in
                    guard let position = values.first.flatMap(Int.init), (1...rows.count).contains(position) else { return }
                    var ids = rows.compactMap(\.mailID)
                    guard ids.count == rows.count else { return }
                    let id = ids.remove(at: offset)
                    ids.insert(id, at: position - 1)
                    self.mutate({ _ = try await self.session.request(group ? "mailbox-groups/reorder" : "mailboxes/reorder", method: "PUT",
                                                          body: [group ? "groupIds" : "mailboxIds": ids]) }, completion: self.changed)
                }
            }
        })
    }
}

final class SeekMailForwarding: SeekMailNativeTable {
    var mailbox: Record = [:]
    var changed: (() -> Void)?
    private var addresses: [String] = []
    private var keep = true
    private var days = 7
    override func reload() {
        title = tr("转发设置")
        load { [self] in
            let values = try SeekMailSiteSession.records(try await session.request("verified-emails"))
            try Task.checkCancellation()
            addresses = values.filter { $0.mailText("status") == "verified" }.map { $0.mailText("email") }
            keep = mailbox["forwardKeepCopy"] as? Bool ?? true
            days = mailbox["forwardDeleteDays"] as? Int ?? 7
            display()
        }
    }
    private func display() {
        let targets = addresses.map { address in
            Row(title: address, checked: mailbox.mailText("forwardTo") == address) { [weak self] in self?.save(address) }
        }
        sections = [Section(nil, [Row(title: mailbox.mailText("address")),
                                  Row(title: tr("保留副本"), checked: keep) { [weak self] in self?.keep.toggle(); self?.display() }]),
                    Section(tr("选择已验证地址"), targets),
                    Section(nil, [Row(title: tr("停止转发")) { [weak self] in self?.save("") }])]
    }
    private func save(_ target: String) {
        guard let id = mailbox.mailID else { return }
        prompt(tr(target.isEmpty ? "停止转发" : "转发设置"), message: [mailbox.mailText("address"), target].joined(separator: "\n")) { [weak self] _ in
            guard let self else { return }
            mutate({ _ = try await self.session.request("mailboxes/\(id)/forward", method: "PUT",
                       body: ["forwardTo": target, "keepCopy": self.keep, "deleteDays": target.isEmpty ? 0 : self.days]) }, completion: changed)
        }
    }
}
