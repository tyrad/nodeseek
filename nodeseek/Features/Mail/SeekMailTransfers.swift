import UIKit

final class SeekMailTransferList: SeekMailNativeTable {
    var selected: Record?
    var userID: Int64?
    var changed: (() -> Void)?
    private var pageNumber = 1

    override func reload() {
        title = tr("邮箱转让")
        load { [self] in
            let pending = try SeekMailSiteSession.records(try await session.request("transfers/pending"))
            let result = try await session.request("transfers/my-requests", query: ["page": String(pageNumber), "pageSize": "20"])
            let records = try SeekMailSiteSession.records(result, key: "requests")
            try Task.checkCancellation()
            var history = records.map { row($0, pending: false) }
            if pageNumber > 1 { history.append(Row(title: tr("上一页"), action: { [weak self] in self?.pageNumber -= 1; self?.reload() })) }
            if let total = (result as? Record)?["total"] as? Int, pageNumber * 20 < total {
                history.append(Row(title: tr("下一页"), action: { [weak self] in self?.pageNumber += 1; self?.reload() }))
            }
            sections = [
                Section(nil, [Row(title: tr("发起转让"), icon: "arrow.left.arrow.right", action: { [weak self] in self?.newRequest() })]),
                Section(tr("待处理"), pending.isEmpty ? [Row(title: tr("暂无记录"))] : pending.map { row($0, pending: true) }),
                Section(tr("转让记录"), history.isEmpty ? [Row(title: tr("暂无记录"))] : history)
            ]
            if selected != nil { newRequest() }
        }
    }
    private func newRequest() {
        let form = SeekMailTransferForm()
        form.mailbox = selected
        selected = nil
        form.changed = { [weak self] in self?.pageNumber = 1; self?.reload(); self?.changed?() }
        navigationController?.pushViewController(form, animated: true)
    }
    private func row(_ item: Record, pending: Bool) -> Row {
        let detail = [item.mailText("fromUsername"), item.mailText("toUsername")].joined(separator: " → ")
        return Row(title: item.mailText("mailboxAddress"), subtitle: detail + " · " + item.mailText("status")) { [weak self] in
            self?.open(item, pending: pending)
        }
    }
    private func open(_ item: Record, pending: Bool) {
        guard let id = item.mailID else { return }
        let page = SeekMailNativeTable()
        page.title = item.mailText("mailboxAddress")
        var actions = [Row]()
        func add(_ title: String, _ verb: String, reason: Bool = false) {
            actions.append(Row(title: tr(title)) { [weak page, weak self] in
                guard let page, let self else { return }
                let message = item.mailText("mailboxAddress") + "\n" + self.tr(verb == "complete" ? "完成后无法撤销。" : "请确认转让信息。")
                page.prompt(self.tr(title), message: message, fields: reason ? [self.tr("原因（可选）")] : [], destructive: true) { values in
                    page.mutate({
                        defer { self.changed?(); self.reload() }
                        _ = try await page.session.request("transfers/\(id)/" + verb, method: "POST",
                                                          body: reason ? ["reason": values.first ?? ""] : [:])
                    }) { page.navigationController?.popViewController(animated: true) }
                }
            })
        }
        if pending { add("接受转让", "accept"); add("拒绝转让", "reject", reason: true) }
        if let userID, item["canCancel"] as? Bool == true, (item["fromUserId"] as? NSNumber)?.int64Value == userID {
            add("撤回转让", "cancel", reason: true)
        }
        if item.mailText("status") == "accepted", let remaining = item["remainingSeconds"] as? Int, remaining <= 0 { add("完成转让", "complete") }
        var rows = [Row(title: item.mailText("fromUsername") + " → " + item.mailText("toUsername")),
                    Row(title: tr(item.mailText("transferType") == "without_mails" ? "转让前删除所有邮件" : "随邮箱转让邮件")),
                    Row(title: item.mailText("status"), subtitle: item.mailText("reason"))]
        if let minutes = item["coolingHours"] as? Int { rows.append(Row(title: SeekMailL10n.format("冷静期 %@ 分钟", String(minutes)))) }
        page.sections = [Section(nil, rows), Section(nil, actions)]
        navigationController?.pushViewController(page, animated: true)
    }
}

final class SeekMailTransferForm: SeekMailNativeTable {
    var mailbox: Record?
    var changed: (() -> Void)?
    private var boxes: [Record] = []
    private var recipient: Record?
    private var results: [Record] = []
    private var withMail = true
    private var minutes = 60
    private var reason = ""
    private var queryMessage = ""

    override func reload() {
        title = tr("发起转让")
        load { [self] in
            let owned = try SeekMailSiteSession.records(try await session.request("mailboxes"), key: "owned")
            try Task.checkCancellation()
            boxes = owned.filter { $0["isLocked"] as? Bool != true }
            mailbox = boxes.first { $0.mailID == mailbox?.mailID }
            display()
        }
    }
    private func display() {
        let senders = boxes.map { item in Row(title: item.mailText("address"), checked: mailbox?.mailID == item.mailID) { [weak self] in
            self?.mailbox = item; self?.display()
        } }
        var recipients = [Row(title: recipient?.mailText("username") ?? tr("查找接收方"), icon: "magnifyingglass", action: { [weak self] in self?.search() })]
        recipients += results.map { user in Row(title: user.mailText("username"), subtitle: user.mailID.map(String.init)) { [weak self] in
            self?.recipient = user; self?.results = []; self?.display()
        } }
        var options = [Row(title: tr("随邮箱转让邮件"), checked: withMail) { [weak self] in self?.withMail = true; self?.display() },
                       Row(title: tr("转让前删除所有邮件"), checked: !withMail) { [weak self] in self?.withMail = false; self?.display() },
                       Row(title: SeekMailL10n.format("冷静期 %@ 分钟", String(minutes)), icon: "clock") { [weak self] in
                           guard let self else { return }
                           prompt(tr("冷静期（分钟）"), message: tr("1 至 60 分钟，或 1 至 24 个整小时"), fields: [String(minutes)]) { values in
                               guard let n = values.first.flatMap(Int.init), (1...1440).contains(n), n <= 60 || n.isMultiple(of: 60) else { return }
                               self.minutes = n; self.display()
                           }
                       },
                       Row(title: tr("原因（可选）"), subtitle: reason) { [weak self] in
                           guard let self else { return }
                           prompt(tr("原因（可选）"), fields: [reason]) { self.reason = $0.first ?? ""; self.display() }
                       }]
        if mailbox?.mailID != nil && recipient?.mailID != nil { options.append(Row(title: tr("发起转让"), icon: "arrow.right.circle") { [weak self] in self?.submit() }) }
        sections = [Section(tr("可转让邮箱"), senders.isEmpty ? [Row(title: tr("暂无可转让邮箱"))] : senders),
                    Section(queryMessage.isEmpty ? tr("接收方") : queryMessage, recipients), Section(nil, options)]
    }
    private func search() {
        prompt(tr("查找接收方"), fields: [tr("用户名或 ID，至少两个字符")]) { [weak self] values in
            guard let self, let keyword = values.first else { return }
            recipient = nil; results = []
            guard keyword.count >= 2 else { queryMessage = tr("用户名或 ID，至少两个字符"); display(); return }
            load {
                let response = try await self.session.request("transfers/search-users", query: ["keyword": keyword])
                try Task.checkCancellation()
                self.results = try SeekMailSiteSession.records(response)
                self.queryMessage = self.results.isEmpty ? self.tr("暂无记录") : ""
                self.display()
            }
        }
    }
    static func payload(mailbox: Int64, recipient: Int64, withMail: Bool, minutes: Int, reason: String) -> Record {
        ["mailboxId": mailbox, "toUserId": recipient, "transferType": withMail ? "with_mails" : "without_mails",
         "coolingHours": minutes, "reason": reason]
    }
    private func submit() {
        guard let mailbox, let source = mailbox.mailID, let recipient, let target = recipient.mailID else { return }
        let message = [mailbox.mailText("address") + " → " + recipient.mailText("username"),
                       tr(withMail ? "随邮箱转让邮件" : "转让前删除所有邮件"),
                       SeekMailL10n.format("冷静期 %@ 分钟", String(minutes))].joined(separator: "\n")
        let body = Self.payload(mailbox: source, recipient: target, withMail: withMail, minutes: minutes, reason: reason)
        prompt(tr("发起转让"), message: message, destructive: true) { [weak self] _ in
            guard let self else { return }
            mutate({
                defer { self.changed?() }
                _ = try await self.session.request("transfers/request", method: "POST", body: body)
            }) { self.navigationController?.popViewController(animated: true) }
        }
    }
}
