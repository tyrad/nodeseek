import UIKit

final class SeekMailSharing: SeekMailNativeTable {
    var changed: (() -> Void)?
    override func reload() {
        title = tr("邮箱共享")
        load { [self] in
            let granted = try SeekMailSiteSession.records(try await session.request("sharing/granted"))
            let received = try SeekMailSiteSession.records(try await session.request("sharing/received"))
            try Task.checkCancellation()
            let new = Row(title: tr("共享邮箱"), icon: "person.badge.plus") { [weak self] in
                guard let self else { return }
                let form = SeekMailShareForm()
                form.changed = { [weak self] in self?.reload(); self?.changed?() }
                navigationController?.pushViewController(form, animated: true)
            }
            sections = [Section(nil, [new]), invites(granted, received: false), invites(received, received: true)]
        }
    }
    private func invites(_ items: [Record], received: Bool) -> Section {
        let rows = items.map { item in
            let address = item.mailText("mailboxAddress")
            let name = item.mailText(received ? "ownerName" : "granteeName")
            return Row(title: address, subtitle: name + " · " + item.mailText("status")) { [weak self] in
                guard let self, let id = item.mailID else { return }
                let page = SeekMailNativeTable()
                page.title = address
                var actions = [Row]()
                func action(_ label: String, suffix: String, method: String) -> Row {
                    Row(title: tr(label)) { [weak page, weak self] in
                        guard let self, let page else { return }
                        page.prompt(tr(label), message: address + "\n" + name) { _ in
                            page.mutate({ _ = try await self.session.request("sharing/\(id)" + suffix, method: method) }) {
                                self.reload(); self.changed?(); page.navigationController?.popViewController(animated: true)
                            }
                        }
                    }
                }
                if received && item.mailText("status") == "pending" {
                    actions = [action("接受共享", suffix: "/accept", method: "POST"), action("拒绝共享", suffix: "/reject", method: "POST")]
                } else if !received && ["pending","approved"].contains(item.mailText("status")) {
                    actions = [action("撤销共享", suffix: "", method: "DELETE")]
                }
                page.sections = [Section(nil, [Row(title: name, subtitle: item.mailText("status"))]), Section(nil, actions)]
                navigationController?.pushViewController(page, animated: true)
            }
        }
        return Section(tr(received ? "我收到的邀请" : "我发出的邀请"), rows.isEmpty ? [Row(title: tr("暂无记录"))] : rows)
    }
}

final class SeekMailShareForm: SeekMailNativeTable {
    var changed: (() -> Void)?
    private var boxes: [Record] = []
    private var box: Record?
    private var user: Record?
    private var matches: [Record] = []
    private var scopes = Set<String>(["inbox"])
    private var days = 14
    override func reload() {
        title = tr("共享邮箱")
        load { [self] in
            let owned = try SeekMailSiteSession.records(try await session.request("mailboxes"), key: "owned")
            try Task.checkCancellation()
            boxes = owned
            display()
        }
    }
    private func display() {
        let picker = boxes.map { item in Row(title: item.mailText("address"), checked: item.mailID == box?.mailID) { [weak self] in self?.box = item; self?.display() } }
        var users = [Row(title: user?.mailText("username") ?? tr("查找接收方"), icon: "magnifyingglass") { [weak self] in
            guard let self else { return }
            prompt(tr("查找接收方"), fields: [tr("用户名或 ID，至少两个字符")]) { text in
                guard let keyword = text.first, keyword.count >= 2 else { return }
                self.load {
                    let response = try await self.session.request("transfers/search-users", query: ["keyword": keyword])
                    try Task.checkCancellation()
                    self.matches = try SeekMailSiteSession.records(response); self.user = nil; self.display()
                }
            }
        }]
        users += matches.map { item in Row(title: item.mailText("username"), subtitle: item.mailID.map(String.init)) { [weak self] in
            self?.user = item; self?.matches = []; self?.display()
        } }
        let folders = SeekMailDestination.standard.map { item in
            let key = String(describing: item)
            return Row(title: item.name, icon: item.label.1, checked: scopes.contains(key)) { [weak self] in
                guard let self else { return }
                if scopes.contains(key) { scopes.remove(key) } else { scopes.insert(key) }
                display()
            }
        }
        var confirm = [Row(title: tr("有效期（天）"), subtitle: String(days)) { [weak self] in
            guard let self else { return }
            prompt(tr("有效期（天）"), message: "1–365", fields: [String(days)]) { values in
                if let n = values.first.flatMap(Int.init), (1...365).contains(n) { self.days = n; self.display() }
            }
        }]
        if let box, let id = box.mailID, let user, let recipient = user.mailID, !scopes.isEmpty {
            confirm.append(Row(title: tr("共享邮箱"), icon: "person.2") { [weak self] in
                guard let self else { return }
                let scopeDescription = SeekMailDestination.standard.filter { self.scopes.contains(String(describing: $0)) }.map(\.name).joined(separator: " · ")
                let description = [box.mailText("address") + " → " + user.mailText("username"), scopeDescription,
                                   tr("有效期（天）") + " " + String(days)].joined(separator: "\n")
                prompt(tr("共享邮箱"), message: description) { _ in
                    self.mutate({
                        _ = try await self.session.request("sharing", method: "POST",
                            body: ["mailboxId": id, "granteeId": recipient, "expiresIn": self.days * 86400,
                                   "allowedFolders": ["system": self.scopes.sorted(), "custom": []]])
                    }) { self.changed?(); self.navigationController?.popViewController(animated: true) }
                }
            })
        }
        sections = [Section(tr("我的邮箱"), picker), Section(tr("接收方"), users), Section(tr("共享范围"), folders), Section(nil, confirm)]
    }
}
