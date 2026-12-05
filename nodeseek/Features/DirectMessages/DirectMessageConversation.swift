import UIKit

nonisolated struct DirectMessageIdentity: Equatable, Sendable {
    let userID: Int
    let sessionID: UUID
}

nonisolated struct DirectMessage: Decodable, Equatable, Sendable {
    let id: Int
    let senderID: Int
    let receiverID: Int
    let content: String
    let createdAt: Date
    let viewed: Int
    let isMarkdown: Int

    private enum CodingKeys: String, CodingKey {
        case id, content, viewed
        case senderID = "sender_id"
        case receiverID = "receiver_id"
        case createdAt = "created_at"
        case isMarkdown = "is_markdown"
    }
}

nonisolated struct DirectMessageHistory: Decodable, Sendable {
    struct Peer: Decodable, Sendable {
        let id: Int
        let name: String

        private enum CodingKeys: String, CodingKey {
            case id = "member_id"
            case name = "member_name"
        }
    }

    let success: Bool
    let peer: Peer
    let messages: [DirectMessage]

    private enum CodingKeys: String, CodingKey {
        case success
        case peer = "talkTo"
        case messages = "msgArray"
    }
}

nonisolated struct DirectMessageTimeline {
    private let pageSize: Int
    private(set) var messages: [DirectMessage] = []
    private var firstVisibleID: Int?

    init(pageSize: Int = 30) {
        self.pageSize = max(pageSize, 1)
    }

    var visibleMessages: ArraySlice<DirectMessage> {
        guard let firstVisibleID else { return messages[...] }
        return messages.drop(while: { $0.id < firstVisibleID })
    }

    var hasEarlier: Bool {
        guard let firstVisibleID, let earliest = messages.first else { return false }
        return earliest.id < firstVisibleID
    }

    mutating func merge(_ incoming: [DirectMessage]) {
        var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        for message in incoming where message.id > 0 {
            byID[message.id] = message
        }
        messages = byID.values.sorted { $0.id < $1.id }
        if firstVisibleID == nil {
            firstVisibleID = messages.suffix(pageSize).first?.id
        }
    }

    mutating func showEarlier() {
        guard let firstVisibleID else { return }
        self.firstVisibleID = messages.prefix(while: { $0.id < firstVisibleID }).suffix(pageSize).first?.id ?? firstVisibleID
    }
}

@MainActor
final class DirectMessageDrafts {
    static let shared = DirectMessageDrafts()
    static let didChange = Notification.Name("nodeSeekDirectMessageDraftDidChange")

    struct Key: Hashable {
        let owner: Int
        let peer: Int
    }

    enum Delivery: Equatable {
        case idle
        case sending
        case awaitingSync
        case checking
        case failed(String)
        case unconfirmed

        var waitsForHistory: Bool { self == .awaitingSync || self == .checking }
    }

    struct Attachment: Identifiable {
        enum State: Equatable {
            case uploading
            case failed
            case ready(URL)
        }

        let id: String
        let thumbnail: UIImage?
        var state: State

        var url: URL? {
            if case let .ready(url) = state { return url }
            return nil
        }
    }

    struct PendingMessage: Equatable {
        let content: String
        let createdAt: Date
    }

    struct Draft {
        var text = ""
        var attachments: [Attachment] = []
        var delivery: Delivery = .idle
        var pendingMessage: PendingMessage?
        var syncFailed = false

        var canSend: Bool {
            delivery != .sending && !delivery.waitsForHistory && attachments.allSatisfy { $0.url != nil }
                && (!attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    struct Submission {
        let content: String
        fileprivate let text: String
        fileprivate let attachmentIDs: Set<String>
    }

    private var entries: [Key: Draft] = [:]

    subscript(key: Key) -> Draft {
        get { entries[key] ?? Draft() }
        set {
            let isEmpty = newValue.text.isEmpty && newValue.attachments.isEmpty
                && newValue.delivery == .idle && newValue.pendingMessage == nil
            entries[key] = isEmpty ? nil : newValue
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    @discardableResult
    func edit(_ text: String, for key: Key) -> Bool {
        var draft = self[key]
        guard draft.text != text else { return false }
        draft.text = text
        if case .failed = draft.delivery { draft.delivery = .idle }
        self[key] = draft
        return true
    }

    func addAttachment(_ attachment: Attachment, for key: Key) {
        var draft = self[key]
        if let index = draft.attachments.firstIndex(where: { $0.id == attachment.id }) {
            draft.attachments[index].state = attachment.state
        } else {
            draft.attachments.append(attachment)
        }
        if case .failed = draft.delivery { draft.delivery = .idle }
        self[key] = draft
    }

    func updateAttachment(_ id: String, state: Attachment.State, for key: Key) {
        var draft = self[key]
        guard let index = draft.attachments.firstIndex(where: { $0.id == id }),
              draft.attachments[index].state != state else { return }
        draft.attachments[index].state = state
        self[key] = draft
    }

    func removeAttachment(_ id: String, from key: Key) {
        var draft = self[key]
        guard let index = draft.attachments.firstIndex(where: { $0.id == id }) else { return }
        draft.attachments.remove(at: index)
        if case .failed = draft.delivery { draft.delivery = .idle }
        self[key] = draft
    }

    func removeUnfinishedAttachments(from key: Key) {
        var draft = self[key]
        guard draft.attachments.contains(where: { $0.url == nil }) else { return }
        draft.attachments.removeAll { $0.url == nil }
        self[key] = draft
    }

    func beginSending(_ key: Key) -> Submission? {
        var draft = self[key]
        guard draft.canSend else { return nil }
        let images = draft.attachments.compactMap(\.url).map { url in
            let destination = url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            return MarkdownSnippetInserter.apply(.image(url: destination), to: "", selection: NSRange(location: 0, length: 0)).text
        }
        let content: String
        if images.isEmpty {
            content = draft.text
        } else {
            let paragraphs = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? images : [draft.text] + images
            content = paragraphs.joined(separator: "\n\n")
        }
        draft.delivery = .sending
        draft.syncFailed = false
        draft.pendingMessage = PendingMessage(content: content, createdAt: Date())
        self[key] = draft
        return Submission(content: content, text: draft.text, attachmentIDs: Set(draft.attachments.map(\.id)))
    }

    func finishSending(_ key: Key, submission: Submission, delivery: Delivery) {
        var draft = self[key]
        if delivery == .awaitingSync || delivery == .idle {
            if draft.text == submission.text { draft.text = "" }
            draft.attachments.removeAll { submission.attachmentIDs.contains($0.id) }
        }
        draft.delivery = delivery
        draft.syncFailed = false
        if !delivery.waitsForHistory {
            draft.pendingMessage = nil
        }
        self[key] = draft
    }

    func finishHistoryCheck(_ key: Key, startingAt delivery: Delivery, succeeded: Bool) {
        var draft = self[key]
        guard delivery.waitsForHistory, draft.delivery == delivery else { return }
        if delivery == .checking {
            // 发送接口不返回消息 ID，相同正文也可能来自另一条消息。
            draft.delivery = .unconfirmed
            draft.pendingMessage = nil
            draft.syncFailed = false
        } else if succeeded {
            draft.delivery = .idle
            draft.pendingMessage = nil
            draft.syncFailed = false
        } else {
            draft.syncFailed = true
        }
        self[key] = draft
    }
}

/// 会话页自动刷新间隔。网页端打开会话时约每 10 秒重新读取一次，默认与网页端一致。
enum DirectMessageRefreshInterval {
    static let webDefault = 10
    static let minimum = 4
    static let options = [4, 6, 10, 20, 30]
    static let defaultsKey = "directMessageRefreshIntervalSeconds"

    static func seconds(in defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: defaultsKey)
        return stored > 0 ? max(stored, minimum) : webDefault
    }

    static func set(_ seconds: Int, in defaults: UserDefaults = .standard) {
        defaults.set(max(seconds, minimum), forKey: defaultsKey)
    }
}

enum DirectMessageL10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, comment: "Private conversation")
    }
}
