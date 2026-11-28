import UIKit
import Kanna

enum SeekMailDestination: Equatable {
    case inbox, flagged, drafts, sent, archived, snoozed, trash, spam
    case folder(Int64, String), tag(Int64, String)

    static let standard: [Self] = [.inbox, .flagged, .drafts, .sent, .archived, .snoozed, .trash, .spam]
    var label: (String, String) {
        switch self {
        case .inbox: ("收件箱", "tray")
        case .flagged: ("星标邮件", "star")
        case .drafts: ("草稿箱", "doc")
        case .sent: ("已发送", "paperplane")
        case .archived: ("已归档", "archivebox")
        case .snoozed: ("稍后提醒", "clock")
        case .trash: ("已删除", "trash")
        case .spam: ("垃圾邮件", "exclamationmark.shield")
        case .folder(_, let name): (name, "folder")
        case .tag(_, let name): (name, "tag")
        }
    }
    var name: String {
        switch self {
        case .folder, .tag: label.0
        default: SeekMailL10n.text(label.0)
        }
    }
    var path: String { self == .sent ? "sent" : self == .drafts ? "drafts" : "mails" }
    func query(mailbox: Int64?, offset: Int, search: String) -> [String: String] {
        var result = ["offset": String(offset), "limit": "40"]
        if let mailbox { result["mailbox_id"] = String(mailbox) }
        if !search.isEmpty { result["search"] = search }
        switch self {
        case .folder(let id, _): result["folder_id"] = String(id)
        case .tag(let id, _): result["tag_id"] = String(id)
        case .sent, .drafts: break
        default: result["folder"] = String(describing: self)
        }
        return result
    }
}

final class SeekMailSiteList: SeekMailNativeTable {
    override class var tableStyle: UITableView.Style { .plain }
    var destination: SeekMailDestination = .inbox
    var mailbox: Int64?
    var requiredAddress: String?
    var bind: (() -> Void)?
    var search = ""
    private var mails: [Record] = []
    private var more = false
    private var models: [Int64: SeekMail] = [:]

    override func viewDidLoad() {
        table.register(SeekMailCell.self, forCellReuseIdentifier: SeekMailCell.reuseIdentifier)
        super.viewDidLoad()
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0, indexPath.row < mails.count, let id = mails[indexPath.row].mailID,
           let mail = models[id], let cell = tableView.dequeueReusableCell(withIdentifier: SeekMailCell.reuseIdentifier, for: indexPath) as? SeekMailCell {
            cell.configure(mail: mail, recipient: nil, keyword: search)
            return cell
        }
        return super.tableView(tableView, cellForRowAt: indexPath)
    }

    private func model(_ row: Record) -> SeekMail? {
        var payload = row
        if destination == .sent || destination == .drafts {
            payload["fromName"] = row["toAddress"]
            payload["receivedAt"] = row["sentAt"] ?? row["updatedAt"] ?? row["createdAt"]
            payload["isRead"] = true
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? SeekMailJSON.decoder.decode(SeekMail.self, from: data)
    }

    override func reload() {
        mails.removeAll()
        models.removeAll()
        more = false
        sections = []
        showState(tr("正在加载…"))
        fetchPage()
    }

    /// 空列表、加载中和出错都用居中提示，和 Key 收件箱一致。
    private func showState(_ message: String?, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        table.backgroundView = message.map { SeekMailStateView(message: $0, actionTitle: actionTitle, action: action) }
        table.separatorStyle = message == nil ? .singleLine : .none
    }

    override func showLoadError(_ error: Error) {
        mails.removeAll()
        models.removeAll()
        sections = []
        table.refreshControl?.endRefreshing()
        if (error as? SeekMailSiteSession.Failure)?.needsLogin == true {
            showState(SeekMailL10n.format("登录 SeekMail 后可查看「%@」", destination.name),
                      actionTitle: tr("登录 SeekMail")) { [weak self] in self?.authorize() }
        } else {
            let message = (error as? SeekMailError)?.userMessage ?? error.localizedDescription
            showState(message, actionTitle: tr("重试")) { [weak self] in self?.reload() }
        }
    }

    private func fetchPage() {
        load { [self] in
            if let requiredAddress {
                let boxes = try SeekMailSiteSession.records(try await session.request("mailboxes"), key: "owned")
                guard let matched = boxes.first(where: { $0.mailText("address").caseInsensitiveCompare(requiredAddress) == .orderedSame }),
                      let id = matched.mailID else {
                    throw SeekMailSiteSession.Failure(message: tr("当前 SeekMail 账号无法访问所选邮箱"))
                }
                mailbox = id
            }
            let query = destination.query(mailbox: mailbox, offset: mails.count, search: search)
            let value = try await session.request(destination.path, query: query)
            let page = try SeekMailSiteSession.records(value, key: "mails")
            try Task.checkCancellation()
            for row in page { if let mail = model(row) { models[mail.id] = mail } }
            mails += page
            more = !page.isEmpty && mails.count < ((value as? Record)?["total"] as? Int ?? (page.count == 40 ? mails.count + 1 : mails.count))
            var rows: [Row] = mails.map { mail in
                Row(title: mail.mailText("subject").isEmpty ? tr("无主题") : mail.mailText("subject"),
                    subtitle: destination.path == "mails" ? mail.mailText("fromAddress") : mail.mailText("toAddress"),
                    icon: mail["isFlagged"] as? Bool == true ? "star.fill" : nil,
                    action: { [weak self] in self?.open(mail) })
            }
            showState(rows.isEmpty ? tr("暂无邮件") : nil)
            if more { rows.append(Row(title: tr("加载更多"), action: { [weak self] in self?.fetchPage() })) }
            sections = [Section(nil, rows)]
        }
    }

    func searchMail() {
        prompt(tr("搜索邮件"), fields: [tr("关键词")]) { [weak self] values in
            self?.search = values.first ?? ""
            self?.reload()
        }
    }

    private func open(_ record: Record) {
        guard let id = record.mailID else { return }
        let page = SeekMailSiteDetail()
        page.destination = destination
        page.id = id
        page.changed = { [weak self] in self?.reload() }
        page.title = record.mailText("subject")
        navigationController?.pushViewController(page, animated: true)
    }
}

final class SeekMailSiteDetail: SeekMailNativeTable {
    var destination: SeekMailDestination = .inbox
    var id: Int64 = 0
    var changed: (() -> Void)?
    private var markedRead = false
    private var attachmentFiles: [URL] = []

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent {
            for file in attachmentFiles { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            attachmentFiles.removeAll()
        }
    }

    override func reload() {
        load { [self] in
            let received = destination.path == "mails"
            let path = "\(received ? "mails" : "sent")/\(id)"
            guard let mail = try await session.request(path) as? Record else { throw URLError(.cannotParseResponse) }
            try Task.checkCancellation()
            var body = mail.mailText("bodyText")
            if body.isEmpty { body = try Kanna.HTML(html: mail.mailText("bodyHtml"), encoding: .utf8).at_css("body")?.text ?? "" }
            title = mail.mailText("subject")
            var actions = [Row]()
            func action(_ label: String, _ suffix: String, _ method: String = "POST", _ payload: Record = [:]) {
                actions.append(Row(title: tr(label), action: { [weak self] in
                    guard let self else { return }
                    prompt(tr(label), message: mail.mailText("subject"), destructive: method == "DELETE") { _ in
                        self.mutate({ _ = try await self.session.request(path + suffix, method: method, body: payload) }) {
                            self.changed?()
                            self.navigationController?.popViewController(animated: true)
                        }
                    }
                }))
            }
            if destination == .drafts || received {
                let reply = received
                actions.append(Row(title: tr(reply ? "回复" : "编辑草稿"), icon: "square.and.pencil") { [weak self] in
                    self?.composeSite(mailboxID: nil, original: mail, reply: reply) { [weak self] in
                        self?.changed?()
                        self?.navigationController?.popViewController(animated: true)
                    }
                })
            }
            if received {
                action("标为未读", "/read", "PUT", ["read": false])
                actions.append(Row(title: tr("移动到…"), icon: "folder") { [weak self] in self?.organize(mail, tags: false) })
                actions.append(Row(title: tr("标签"), icon: "tag") { [weak self] in self?.organize(mail, tags: true) })
                let flagged = mail["isFlagged"] as? Bool == true
                action(flagged ? "去掉星标" : "加星标", "/flag", "PUT", ["flagged": !flagged])
                action(destination == .archived ? "移回收件箱" : "归档", destination == .archived ? "/unarchive" : "/archive")
                if destination == .snoozed { action("取消提醒", "/unsnooze") }
                else {
                    actions.append(Row(title: tr("稍后提醒"), icon: "clock", action: { [weak self] in self?.chooseDate(path: path + "/snooze", field: "untilAt", label: "稍后提醒") }))
                }
                action(destination == .spam ? "移回收件箱" : "移入垃圾邮件", destination == .spam ? "/unspam" : "/spam")
                if destination != .trash { action("移到回收站", "", "DELETE") }
            }
            if !received {
                let status = mail.mailText("status")
                if destination == .drafts || status == "scheduled" {
                    let isDraft = destination == .drafts
                    actions.append(Row(title: tr("定时发送"), icon: "calendar.badge.clock") { [weak self] in
                        guard let self else { return }
                        chooseDate(path: isDraft ? "drafts/\(id)/schedule" : path + "/reschedule",
                                   field: "scheduledAt", label: "定时发送")
                    })
                    if !isDraft {
                        action("立即发送", "/send-now")
                        action("取消定时发送", "/cancel-schedule")
                    }
                }
                if status == "failed" { action("重新发送", "/resend") }
                action(destination == .drafts ? "删除草稿" : "删除已发送邮件", "", "DELETE")
            }
            sections = [Section(nil, [Row(title: mail.mailText("fromAddress"), subtitle: mail.mailText("toAddress")),
                                       Row(title: body)]), Section(nil, actions)]
            if mail["hasAttachments"] as? Bool == true {
                let files = try SeekMailSiteSession.records(try await session.request(path + "/attachments"))
                try Task.checkCancellation()
                let rows = files.filter { $0["isInline"] as? Bool != true }.enumerated().compactMap { index, file -> Row? in
                    guard let fileID = file.mailID else { return nil }
                    let download = received ? "mails/\(id)/attachments/\(index)/download" : "sent/attachments/\(fileID)/download"
                    return Row(title: file.mailText("filename"), icon: "paperclip") { [weak self] in self?.download(download, file: file) }
                }
                if !rows.isEmpty { sections.insert(Section(tr("附件"), rows), at: 1) }
            }
            if received && !markedRead && mail["isRead"] as? Bool == false {
                markedRead = true
                _ = try await session.request(path + "/read", method: "PUT", body: ["read": true])
                changed?()
            }
        }
    }

    private func organize(_ mail: Record, tags: Bool) {
        load { [self] in
            let query = (mail["mailboxId"] as? NSNumber).map { ["mailbox_id": $0.stringValue] } ?? [:]
            let items = try SeekMailSiteSession.records(try await session.request(tags ? "tags" : "folders", query: query))
            try Task.checkCancellation()
            let page = SeekMailNativeTable()
            page.title = tr(tags ? "标签" : "移动到")
            let current = (mail["tags"] as? [Record] ?? []).compactMap(\.mailID)
            func row(_ name: String, _ target: Int64?) -> Row {
                let selected = target.map { current.contains($0) } ?? false
                return Row(title: name, checked: tags && selected) { [weak page, weak self] in
                    guard let self, let page else { return }
                    page.mutate({
                        let base = "mails/\(self.id)"
                        if tags, let target {
                            if selected { _ = try await self.session.request(base + "/tags/\(target)", method: "DELETE") }
                            else { _ = try await self.session.request(base + "/tags", method: "POST", body: ["tagId": target]) }
                        } else {
                            _ = try await self.session.request(base + "/folder", method: "PUT", body: ["folderId": target as Any? ?? NSNull()])
                        }
                    }) { self.changed?(); self.reload(); page.navigationController?.popViewController(animated: true) }
                }
            }
            var rows = items.compactMap { item -> Row? in
                guard let id = item.mailID else { return nil }
                return row(item.mailText("name"), id)
            }
            if !tags { rows.insert(row(tr("收件箱"), nil), at: 0) }
            page.sections = [Section(nil, rows)]
            navigationController?.pushViewController(page, animated: true)
        }
    }

    private func download(_ path: String, file: Record) {
        load { [self] in
            guard let encoded = try await session.request(path, attachment: true) as? String,
                  let bytes = Data(base64Encoded: encoded) else { throw URLError(.cannotDecodeRawData) }
            try Task.checkCancellation()
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = (file.mailText("filename") as NSString).lastPathComponent
            let url = dir.appendingPathComponent(["", ".", "..", "/"].contains(name) ? tr("未命名附件") : name)
            try bytes.write(to: url, options: .atomic)
            attachmentFiles.append(url)
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            present(sheet, animated: true)
        }
    }

    private func chooseDate(path: String, field: String, label: String) {
        let picker = UIDatePicker()
        picker.datePickerMode = .dateAndTime
        picker.minimumDate = Date()
        picker.preferredDatePickerStyle = .wheels
        let page = UIViewController()
        page.title = tr(label)
        page.view.backgroundColor = .systemBackground
        picker.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(picker)
        let area = page.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([picker.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: area.trailingAnchor), picker.topAnchor.constraint(equalTo: area.topAnchor)])
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(title: tr("确定"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.navigationController?.popViewController(animated: true)
            self.mutate({ _ = try await self.session.request(path, method: "POST",
                                   body: [field: ISO8601DateFormatter().string(from: picker.date)]) }) {
                self.changed?()
                self.navigationController?.popViewController(animated: true)
            }
        })
        navigationController?.pushViewController(page, animated: true)
    }
}
