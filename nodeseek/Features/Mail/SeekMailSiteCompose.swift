import UIKit
import Kanna

extension SeekMailNativeTable {
    func composeSite(mailboxID: Int64?, original: Record? = nil, reply: Bool = false, onSaved: @escaping () -> Void) {
        load { [self] in
            let owned = try SeekMailSiteSession.records(try await session.request("mailboxes"), key: "owned")
            let boxes: [SeekMailbox] = owned.compactMap { box in
                guard let id = box.mailID else { return nil }
                return SeekMailbox(id: id, address: box.mailText("address"), alias: box["alias"] as? String,
                                   domainId: nil, status: nil, sendDisabled: box["sendDisabled"] as? Bool, isPinned: nil, sortOrder: nil)
            }
            let files = SeekMailComposeFiles()
            let draftID = reply ? nil : original?.mailID
            var attachmentIDs = [Int64]()
            if let draftID {
                let items = try SeekMailSiteSession.records(try await session.request("sent/\(draftID)/attachments"))
                attachmentIDs = items.compactMap(\.mailID)
            }
            try Task.checkCancellation()
            var content = SeekMailComposeContent(mailboxID: (original?["mailboxId"] as? NSNumber)?.int64Value ?? mailboxID)
            var originalBody = original?.mailText("bodyText") ?? ""
            if originalBody.isEmpty, let html = original?["bodyHtml"] as? String {
                originalBody = (try? Kanna.HTML(html: html, encoding: .utf8).at_css("body")?.text) ?? ""
            }
            if let original {
                content.to = original.mailText(reply ? "fromAddress" : "toAddress")
                content.cc = reply ? "" : original.mailText("cc")
                let subject = original.mailText("subject")
                content.subject = reply && !subject.lowercased().hasPrefix("re:") ? "Re: " + subject : subject
                content.body = reply ? "" : originalBody
            }
            func payload(_ content: SeekMailComposeContent) -> Record {
                var value: Record = ["mailboxId": content.mailboxID as Any, "to": content.to, "cc": content.cc,
                                     "subject": content.subject, "bodyText": content.body, "draftAttachmentIds": attachmentIDs]
                if !reply, let original {
                    value["bcc"] = original["bcc"]
                    value["fromName"] = original["fromName"]
                    if originalBody == content.body { value["bodyHtml"] = original["bodyHtml"] }
                }
                if reply { value["inReplyTo"] = original?["messageId"] }
                return value
            }
            let page = SeekMailComposeViewController(mailboxes: boxes, names: SeekMailboxNaming.displays(for: boxes), content: content,
                deliver: { draft in
                    let updated = SeekMailComposeContent(mailboxID: draft.mailboxID, to: draft.to.joined(separator: ","),
                        cc: draft.cc.joined(separator: ","), subject: draft.subject, body: draft.bodyText)
                    var value = payload(updated)
                    value["attachmentIds"] = try await files.uploadIDs()
                    value["draftId"] = draftID
                    _ = try await self.session.request("send", method: "POST", body: value)
                }, saveDraft: { draft in
                    guard draft.mailboxID != nil else { throw SeekMailSiteSession.Failure(message: self.tr("没有可用的发件邮箱")) }
                    var value = payload(draft)
                    value["attachmentIds"] = try await files.uploadIDs()
                    _ = try await self.session.request(draftID.map { "drafts/\($0)" } ?? "drafts",
                                                       method: draftID == nil ? "POST" : "PUT", body: value)
                }, onSent: onSaved)
            page.siteFiles = files
            if draftID != nil { page.title = tr("编辑草稿") }
            present(UINavigationController(rootViewController: page), animated: true)
        }
    }
}

/// 选择文件先留在本机，点击发送或保存草稿才上传。重试时复用已经上传的附件。
final class SeekMailComposeFiles {
    private(set) var files: [URL] = []
    private var uploaded: [URL: Int64] = [:]
    func add(_ url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= 25 * 1024 * 1024 else {
            throw SeekMailSiteSession.Failure(message: SeekMailL10n.text("附件不能超过 25 MB"))
        }
        if !files.contains(url) { files.append(url) }
    }
    func remove(_ url: URL) { files.removeAll { $0 == url } }
    func uploadIDs() async throws -> [Int64] {
        var ids = [Int64]()
        for url in files {
            if let id = uploaded[url] { ids.append(id); continue }
            let encoded = try await Task.detached { try Data(contentsOf: url).base64EncodedString() }.value
            let result = try await SeekMailSiteSession.shared.request("upload/attachment", method: "POST",
                                            body: ["data": encoded, "filename": url.lastPathComponent], upload: true)
            guard let id = (result as? SeekMailSiteSession.Record)?.mailID else { throw URLError(.cannotParseResponse) }
            uploaded[url] = id
            ids.append(id)
        }
        return ids
    }
}
