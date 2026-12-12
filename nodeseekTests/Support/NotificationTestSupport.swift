//
//  NotificationTestSupport.swift
//  nodeseekTests
//
//  通知页和私信会话页测试共用的替身与工具。
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
final class StubDirectMessageLoader: DirectMessageLoading {
    var canFinish = false
    var error: Error?
    var historyOverride: DirectMessageHistory?
    var pauseLoadNumber: Int?
    var sendError: Error?
    private(set) var loadCount = 0
    private(set) var completedLoadCount = 0
    private(set) var sent: [String] = []

    func load(peerID: Int, as identity: DirectMessageIdentity) async throws -> DirectMessageHistory {
        loadCount += 1
        let number = loadCount
        while !canFinish || pauseLoadNumber == number { try await Task.sleep(nanoseconds: 10_000_000) }
        defer { completedLoadCount += 1 }
        if let error { throw error }
        if let historyOverride { return historyOverride }
        return try JSONDecoder().decode(DirectMessageHistory.self, from: Data("""
        {
            "success": true,
            "talkTo": {"member_id": 14496, "member_name": "林舟"},
            "msgArray": [
                {"id": 918, "sender_id": 14496, "receiver_id": 31037, "content": "旧消息", "created_at": 0, "viewed": 1, "is_markdown": 0},
                {"id": 919, "sender_id": 31037, "receiver_id": 14496, "content": "发出的消息", "created_at": 0, "viewed": 0, "is_markdown": 0},
                {"id": 920, "sender_id": 14496, "receiver_id": 31037, "content": "新消息", "created_at": 0, "viewed": 0, "is_markdown": 0}
            ]
        }
        """.utf8))
    }

    func send(_ text: String, to peerID: Int, as identity: DirectMessageIdentity) async throws {
        sent.append(text)
        if let sendError { throw sendError }
    }
}

func makeCurrentAccountStore() -> CurrentAccountStore {
    let suiteName = "notification-view-controller-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return CurrentAccountStore(userDefaults: defaults, storageKey: "account")
}

actor StubNotificationViewClient: NodeSeekNotificationClientProtocol {
    struct MarkViewedCall: Hashable {
        let ids: [Int]
        let tab: NodeSeekNotificationTab
    }

    private var unreadCount: NodeSeekNotificationUnreadCount
    private let unreadLoads: NotificationLoadQueue<NodeSeekNotificationUnreadCount>?
    private let atMeRecords: [NodeSeekNotificationRecord]
    private let replyRecords: [NodeSeekNotificationRecord]
    private let messageRecords: [NodeSeekMessageConversationRecord]
    private let failingBulkTab: NodeSeekNotificationTab?
    private let bulkError: Error
    private let markViewedError: Error?
    /// 模拟服务端已处理、但 App 没拿到确认（例如 WebKit 无法传回脚本结果）。
    private let failsAfterServerApplied: Bool
    private let atMeLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>?
    private let replyLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>?
    private let messageLoads: NotificationLoadQueue<[NodeSeekMessageConversationRecord]>?
    private var loadedTabValues: [NodeSeekNotificationTab] = []
    private var markViewedCallValues: [MarkViewedCall] = []
    private var markAllTabValues: [NodeSeekNotificationTab] = []

    init(
        unreadCount: NodeSeekNotificationUnreadCount,
        unreadLoads: NotificationLoadQueue<NodeSeekNotificationUnreadCount>? = nil,
        atMeRecords: [NodeSeekNotificationRecord] = [],
        replyRecords: [NodeSeekNotificationRecord] = [],
        messageRecords: [NodeSeekMessageConversationRecord] = [],
        failingBulkTab: NodeSeekNotificationTab? = nil,
        bulkError: Error = URLError(.badServerResponse),
        markViewedError: Error? = nil,
        failsAfterServerApplied: Bool = false,
        atMeLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>? = nil,
        replyLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>? = nil,
        messageLoads: NotificationLoadQueue<[NodeSeekMessageConversationRecord]>? = nil
    ) {
        self.unreadCount = unreadCount
        self.unreadLoads = unreadLoads
        self.atMeRecords = atMeRecords
        self.replyRecords = replyRecords
        self.messageRecords = messageRecords
        self.failingBulkTab = failingBulkTab
        self.bulkError = bulkError
        self.markViewedError = markViewedError
        self.failsAfterServerApplied = failsAfterServerApplied
        self.atMeLoads = atMeLoads
        self.replyLoads = replyLoads
        self.messageLoads = messageLoads
    }

    func loadedTabs() -> [NodeSeekNotificationTab] { loadedTabValues }

    func markViewedCallCount() -> Int {
        markViewedCallValues.count
    }

    func markViewedCalls() -> [MarkViewedCall] {
        markViewedCallValues
    }

    func markAllTabs() -> [NodeSeekNotificationTab] { markAllTabValues }

    func loadUnreadCount() async throws -> NodeSeekNotificationUnreadCount {
        if let unreadLoads { return try await unreadLoads.load() }
        return unreadCount
    }

    func loadAtMe() async throws -> [NodeSeekNotificationRecord] {
        loadedTabValues.append(.atMe)
        if let atMeLoads { return try await atMeLoads.load() }
        return atMeRecords
    }

    func loadReplies() async throws -> [NodeSeekNotificationRecord] {
        loadedTabValues.append(.reply)
        if let replyLoads { return try await replyLoads.load() }
        return replyRecords
    }

    func loadMessageConversations() async throws -> [NodeSeekMessageConversationRecord] {
        loadedTabValues.append(.message)
        if let messageLoads { return try await messageLoads.load() }
        return messageRecords
    }

    func markViewed(ids: [Int], tab: NodeSeekNotificationTab) async throws {
        markViewedCallValues.append(MarkViewedCall(ids: ids, tab: tab))
        if failsAfterServerApplied { unreadCount.decrement(for: tab, by: ids.count) }
        if let markViewedError {
            throw markViewedError
        }
        unreadCount.decrement(for: tab, by: ids.count)
    }

    func markAllViewed(tab: NodeSeekNotificationTab) async throws {
        markAllTabValues.append(tab)
        if failsAfterServerApplied { unreadCount.setCount(0, for: tab) }
        if tab == failingBulkTab { throw bulkError }
        unreadCount.setCount(0, for: tab)
    }
}

actor NotificationLoadQueue<Value: Sendable> {
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Value, Error>] = [:]

    func load() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            nextID += 1
            pending[nextID] = continuation
        }
    }

    func pendingIDs() -> Set<Int> { Set(pending.keys) }

    func complete(id: Int, returning value: Value) {
        pending.removeValue(forKey: id)?.resume(returning: value)
    }

    func fail(id: Int, error: Error = URLError(.badServerResponse)) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    func finishAll(returning value: Value) {
        let continuations = Array(pending.values)
        pending.removeAll()
        for continuation in continuations { continuation.resume(returning: value) }
    }
}

enum NotificationTestError: Error {
    case timedOut
}

func waitUntilAsync(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping () async -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if await condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
    throw NotificationTestError.timedOut
}

extension UIView {
    func notificationTestView(identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let match = subview.notificationTestView(identifier: identifier) { return match }
        }
        return nil
    }
}
