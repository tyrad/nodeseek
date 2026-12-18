//
//  NodeSeekNotificationClientTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/6/8.
//

import Foundation
import Testing
import WebKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct NodeSeekNotificationClientTests {
    @Test func notificationDatesPreservePrecisionOffsetsAndLegacyParsing() {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        for value in [
            "2024-02-29T23:59:59.000Z", "2026-12-31T23:59:59Z",
            "2026-12-01T01:02:03.123456Z", "2026-12-01T09:02:03.123+08:00",
            "2024-03-01T07:59:59+08:00", "invalid", ""
        ] {
            let expected = fractional.date(from: value) ?? plain.date(from: value)
            #expect(NodeSeekNotificationDateParser.date(from: value) == expected)
        }
    }

    @Test func notificationDisplayTextFollowsTimeZoneChanges() throws {
        let date = try #require(NodeSeekNotificationDateParser.date(from: "2026-06-06T03:05:09.000Z"))
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let shanghai = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        #expect(NodeSeekNotificationDateParser.displayText(from: date, timeZone: utc) == "2026/6/6 03:05:09")
        #expect(NodeSeekNotificationDateParser.displayText(from: date, timeZone: shanghai) == "2026/6/6 11:05:09")

        let expected = DateFormatter()
        expected.locale = Locale(identifier: "zh_CN")
        expected.timeZone = .current
        expected.dateFormat = "yyyy/M/d HH:mm:ss"
        #expect(NodeSeekNotificationDateParser.displayText(from: date) == expected.string(from: date))
    }

    @Test func markViewedFailureShowsServerReason() {
        // 服务端 200 + success:false 时，把原因带进提示
        #expect(NotificationMarkViewedFailureMessage.make(
            statusCode: 200, reason: "server_error", serverMessage: "Failed to mark as viewed"
        ).hasSuffix("HTTP 200 · server_error · Failed to mark as viewed"))
        #expect(NotificationMarkViewedFailureMessage.make(
            statusCode: 200, reason: "server_error", serverMessage: "  "
        ).hasSuffix("HTTP 200 · server_error"))
    }

    @Test func markViewedFailureTreatsUserNotFoundAsExpiredLogin() {
        // 未登录时服务端返回 500 + USER NOT FOUND
        #expect(NotificationMarkViewedFailureMessage.make(
            statusCode: 500, reason: "server_error", serverMessage: "USER NOT FOUND"
        ) == NSLocalizedString("登录状态已失效，请重新登录。", comment: "") + "\nHTTP 500 · server_error · USER NOT FOUND")
        let unavailable = NotificationMarkViewedFailureMessage.make(
            statusCode: 503, reason: "server_error", serverMessage: nil
        )
        #expect(unavailable.hasPrefix(NSLocalizedString("服务器出错，请刷新确认是否已读。", comment: "")))
        #expect(unavailable.hasSuffix("HTTP 503 · server_error"))
    }

    @Test func markViewedBridgeReturnsCompactJSONAndSubmitsOnce() async throws {
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }
        let cases = [
            (200, #"{"success":true,"unused":""# + String(repeating: "A", count: 8192) + #""}"#, true, "submitted"),
            (200, #"{"success":false,"message":"denied"}"#, false, "server_error"),
            (200, "<html>verification</html>", false, "invalid_response"),
            (503, #"{"error":"unavailable"}"#, false, "server_error")
        ]
        for (status, body, ok, reason) in cases {
            let page = try WebViewJSONPostFixture.page(path: "/fixture", body: body, status: status)
            let object = try await WebViewJSONPost.submit(using: loader, pageURL: page, apiPath: "/fixture",
                                                         bodyJSON: "", timeoutInterval: 5, actionName: "标记已读")
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(data.count < 512)
            let response = NodeSeekNotificationMarkViewedAutomationResponse(object: object)
            #expect(response.ok == ok)
            #expect(response.reason == reason)
            #expect(response.statusCode == status)
            #expect(response.bodyLength == body.utf16.count)
            if status == 503 { #expect(response.message == "unavailable") }
            let count = try await loader.runPageAutomationScript(
                pageURL: page, source: "return {count: window.requestCount};", arguments: [:],
                timeoutInterval: 5, actionName: "读取请求次数"
            )
            #expect(count["count"] as? Int == 1)
        }
        #expect(WebViewJSONPost.decodeResult("invalid JSON") == nil)
    }

    @Test func unsupportedScriptResultIdentifiesTheBridgeInTheToast() {
        let response = NodeSeekNotificationMarkViewedAutomationResponse(object: [
            "reason": "javascript_exception", "errorDomain": WKError.errorDomain,
            "errorCode": WKError.Code.javaScriptResultTypeIsUnsupported.rawValue,
            "errorDetail": "JavaScript execution returned a result of an unsupported type"
        ])
        let message = NotificationMarkViewedFailureMessage.make(statusCode: response.statusCode, reason: response.reason, serverMessage: response.message)
        #expect(message.contains("unsupported_script_result · WKErrorDomain 5"))
        #expect(message.contains("unsupported type"))
    }

    @Test func scriptExceptionIncludesWebKitCodeAndOriginalReason() {
        let response = NodeSeekNotificationMarkViewedAutomationResponse(object: [
            "reason": "javascript_exception", "message": "操作结果未确认，请刷新查看。",
            "errorDomain": "WKErrorDomain", "errorCode": 4, "errorDetail": "ReferenceError: fetch failed token=private"
        ])
        let text = NotificationMarkViewedFailureMessage.make(statusCode: response.statusCode, reason: response.reason, serverMessage: response.message)
        #expect(text.contains("javascript_exception · WKErrorDomain 4 · ReferenceError: fetch failed"))
        #expect(!text.contains("token=private"))
    }

    @Test func errorLogSummaryExtractsOnlySafeErrorFields() {
        let data = Data(#"{"code":403,"message":"Invalid origin","data":{"content":"private notification"},"token":"private-token"}"#.utf8)
        #expect(NotificationErrorLogSummary.describe(data) == "jsonObject=true, code=403, message=Invalid origin")
        let sensitive = Data(#"{"message":"token=abc123 user@example.com https://example.com/?secret=abc\nDenied"}"#.utf8)
        let summary = NotificationErrorLogSummary.describe(sensitive)
        #expect(!summary.contains("abc123"))
        #expect(!summary.contains("user@example.com"))
        #expect(!summary.contains("https://"))
        #expect(!summary.contains("\n"))
        #expect(summary.contains("Denied"))
        #expect(NotificationErrorLogSummary.describe(Data("<html>private</html>".utf8)) == "jsonObject=false")
    }

    @Test func expiredSessionIsDistinguishedFromOtherServerErrors() async throws {
        for (message, expected) in [
            ("USER NOT FOUND", NSLocalizedString("登录状态已失效，请重新登录。", comment: "")),
            ("SERVER ERROR", "通知服务暂时不可用，请稍后再试。")
        ] {
            let client = makeClient(responseBody: #"{"success":false,"message":"\#(message)"}"#, statusCode: 500)
            do {
                _ = try await client.loadUnreadCount()
                Issue.record("错误响应不应返回未读数")
            } catch {
                #expect(error.localizedDescription == expected)
            }
        }
    }

    @Test func loadsAtMeNotificationsFromJSONAPI() async throws {
        let counter = CookiePrepareCounter()
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "data": [
                {
                  "id": 3056861,
                  "viewed": 0,
                  "comment_id": 10503771,
                  "floor_id": 11,
                  "created_at": "2026-06-06T03:50:41.000Z",
                  "commenter_id": 24060,
                  "title": "奥特曼咋还不重置啊，出了这么大封号乌龙事件",
                  "post_id": 763505,
                  "first_comment_id": 10501640,
                  "commenter_name": "kiya"
                }
              ]
            }
            """,
            counter: counter
        )

        let records = try await client.loadAtMe()

        #expect(counter.count == 1)
        #expect(MockNotificationURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/notification/at-me/list")
        #expect(MockNotificationURLProtocol.lastRequest?.value(forHTTPHeaderField: "Referer") == "https://www.nodeseek.com/notification#/atMe")
        #expect(records.count == 1)
        let record = try #require(records.first)
        #expect(record.id == 3056861)
        #expect(record.isViewed == false)
        #expect(record.commentPage == 2)
        #expect(record.anchorID == "11")
        #expect(record.avatarURL.absoluteString == "https://www.nodeseek.com/avatar/24060.png")
        #expect(record.profileURL.absoluteString == "https://www.nodeseek.com/space/24060")
        #expect(record.postSummary.url.absoluteString == "https://www.nodeseek.com/post-763505-1")
    }

    @Test func loadsUnreadCount() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "unreadCount": {
                "message": 2,
                "atMe": 3,
                "reply": 4,
                "all": 9
              }
            }
            """
        )

        let count = try await client.loadUnreadCount()

        #expect(MockNotificationURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/notification/unread-count")
        #expect(count.message == 2)
        #expect(count.atMe == 3)
        #expect(count.reply == 4)
        #expect(count.all == 9)
    }

    @Test func writesNotificationAPIRequestLogs() async throws {
        try await withTemporaryFileLogging {
            let client = makeClient(
                responseBody: """
                {
                  "success": true,
                  "unreadCount": {
                    "message": 2,
                    "atMe": 3,
                    "reply": 4,
                    "all": 9
                  }
                }
                """
            )

            _ = try await client.loadUnreadCount()
            AppLog.flushFileLogsForTesting()

            let content = try AppLog.fileLogContent()
            #expect(content.contains("[info] [Service] ["))
            #expect(content.contains("通知接口请求开始 method=GET, url=https://www.nodeseek.com/api/notification/unread-count"))
            #expect(content.contains("通知接口响应成功 method=GET, url=https://www.nodeseek.com/api/notification/unread-count"))
            #expect(content.contains("通知未读数 message=2, atMe=3, reply=4, all=9"))
            #expect(content.contains("status=200"))
            #expect(content.contains("responseType=UnreadCountResponse"))
        }
    }

    @Test func expiredSessionCanBeRecognizedDuringSubmission() async throws {
        let request = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe)
        let page = try WebViewJSONPostFixture.page(
            path: request.apiPath, body: #"{"success":false,"message":"USER NOT FOUND"}"#, status: 500
        )
        await #expect(throws: NodeSeekNotificationClientError.sessionExpired) {
            try await WebViewNodeSeekNotificationMarkViewedSubmitter().submit(request, referer: page)
        }
        let client = makeClient(responseBody: "", statusCode: 401)
        await #expect(throws: NodeSeekNotificationClientError.sessionExpired) {
            _ = try await client.loadAtMe()
        }
    }

    @Test func marksViewedDirectlyThroughWebView() async throws {
        let submitter = SpyNotificationMarkViewedSubmitter()
        let client = makeClient(responseBody: "invalid", markViewedSubmitter: submitter)
        try await client.markViewed(ids: [0, 3056861], tab: .atMe)
        let submissions = await submitter.submissions()
        #expect(submissions.count == 1)
        let submission = try #require(submissions.first)
        #expect(submission.request.apiPath == "/api/notification/at-me/markViewed")
        #expect(submission.referer.absoluteString == "https://www.nodeseek.com/notification#/atMe")
        let body = try #require(submission.request.bodyJSON)
        let json = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: [Int]])
        #expect(json["atMe"] == [3056861])
        #expect(MockNotificationURLProtocol.lastRequest == nil)
    }

    @Test func marksAllDirectlyThroughWebView() async throws {
        let submitter = SpyNotificationMarkViewedSubmitter()
        let client = makeClient(responseBody: "invalid", markViewedSubmitter: submitter)
        try await client.markAllViewed(tab: .reply)
        let submissions = await submitter.submissions()
        #expect(submissions.count == 1)
        #expect(submissions.first?.request.apiPath == "/api/notification/reply-to-me/markViewed?all=true")
        #expect(submissions.first?.request.bodyJSON == nil)
        #expect(MockNotificationURLProtocol.lastRequest == nil)
    }

    @Test func skipsInvalidIDs() async throws {
        let submitter = SpyNotificationMarkViewedSubmitter()
        let client = makeClient(responseBody: "invalid", markViewedSubmitter: submitter)
        try await client.markViewed(ids: [0, -1], tab: .atMe)
        #expect(await submitter.submissions().isEmpty)
        #expect(MockNotificationURLProtocol.lastRequest == nil)
    }

    @Test func translatesPageTimeoutToRetryMessage() async throws {
        let client = makeClient(responseBody: "invalid", markViewedSubmitter: TimeoutNotificationSubmitter())
        do {
            try await client.markAllViewed(tab: .atMe)
            Issue.record("预期收到页面超时错误")
        } catch {
            let text = NotificationReadTrace.$id.withValue("12345678-1234") {
                NotificationMarkViewedFailureMessage.toast(for: error)
            }
            #expect(text.hasPrefix(NSLocalizedString("标记已读失败，请稍后重试", comment: "")))
            #expect(text.contains("page_load"))
            #expect(text.contains(HiddenWebViewHTMLClientError.timeout.localizedDescription))
            #expect(text.hasSuffix("[#12345678]"))
        }
    }

    @Test func loadsMessageConversationsAndResolvesParticipant() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "msgArray": [
                {
                  "receiver_id": 31037,
                  "sender_id": 24060,
                  "max_id": 920,
                  "content": "hello",
                  "created_at": "2026-06-05T12:59:10.000Z",
                  "viewed": 0,
                  "sender_name": "kiya",
                  "receiver_name": "mistj"
                }
              ]
            }
            """
        )

        let records = try await client.loadMessageConversations()

        #expect(MockNotificationURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/notification/message/list")
        let record = try #require(records.first)
        #expect(record.participantID(currentUserID: 31037) == 24060)
        #expect(record.participantName(currentUserID: 31037) == "kiya")
        #expect(record.participantID(currentUserID: 24060) == 31037)
        #expect(record.isUnread(for: 31037))
        #expect(!record.isUnread(for: 24060))
        #expect(!record.isUnread(for: nil))

        var readRecord = record
        readRecord.markViewed()
        #expect(!readRecord.isUnread(for: 31037))
    }

    @Test func messageToSelfDoesNotShowUnreadDot() {
        let record = NodeSeekMessageConversationRecord(
            receiverID: 31037, senderID: 31037, maxID: 921, content: "hello",
            createdAt: .now, viewed: 0, senderName: "我", receiverName: "我"
        )
        #expect(!record.isUnread(for: 31037))
        #expect(!record.isAwaitingPeerRead(for: 31037))
    }

    @Test func lastMessageSentByMeAwaitsPeerReadUntilViewed() {
        var record = NodeSeekMessageConversationRecord(
            receiverID: 24060, senderID: 31037, maxID: 922, content: "hello",
            createdAt: .now, viewed: 0, senderName: "我", receiverName: "kiya"
        )
        #expect(record.isAwaitingPeerRead(for: 31037))
        // 对方未读不是我的未读，不能带回红点
        #expect(!record.isUnread(for: 31037))
        #expect(!record.isAwaitingPeerRead(for: 24060))
        #expect(!record.isAwaitingPeerRead(for: nil))

        record.markViewed()
        #expect(!record.isAwaitingPeerRead(for: 31037))
    }

    @Test func messageCellShowsPeerUnreadHintOnlyWhenEnabled() {
        let record = NodeSeekMessageConversationRecord(
            receiverID: 24060, senderID: 31037, maxID: 923, content: "hello",
            createdAt: .now, viewed: 0, senderName: "我", receiverName: "kiya"
        )
        let hint = DirectMessageL10n.text("对方未读")
        let cell = NotificationMessageCell()
        cell.configure(record: record, currentUserID: 31037, timeText: "12-18 08:40", showsPeerUnread: true)
        #expect(cell.accessibilityLabel?.hasSuffix(hint) == true)

        cell.configure(record: record, currentUserID: 31037, timeText: "12-18 08:40", showsPeerUnread: false)
        #expect(cell.accessibilityLabel?.contains(hint) == false)
    }
}

@MainActor
private func makeClient(
    responseBody: String,
    statusCode: Int = 200,
    counter: CookiePrepareCounter = CookiePrepareCounter(),
    markViewedSubmitter: NodeSeekNotificationMarkViewedSubmitting = SpyNotificationMarkViewedSubmitter()
) -> NodeSeekNotificationClient {
    MockNotificationURLProtocol.responseData = Data(responseBody.utf8)
    MockNotificationURLProtocol.statusCode = statusCode
    MockNotificationURLProtocol.lastRequest = nil
    MockNotificationURLProtocol.lastRequestBody = nil
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockNotificationURLProtocol.self]
    let session = URLSession(configuration: configuration)
    return NodeSeekNotificationClient(
        session: session,
        cookiePreparer: {
            counter.increment()
        },
        markViewedSubmitter: markViewedSubmitter
    )
}

private func withTemporaryFileLogging(_ body: () async throws -> Void) async throws {
    try await FileLoggingTestGate.shared.withExclusiveAccess {
        let previousFileLoggingEnabled = NodeSeekDebugConfig.enableFileLogging
        let previousAvatarLoggingEnabled = NodeSeekDebugConfig.enableAvatarImageLogs
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            NodeSeekDebugConfig.enableFileLogging = previousFileLoggingEnabled
            NodeSeekDebugConfig.enableAvatarImageLogs = previousAvatarLoggingEnabled
            AppLog.setFileLogDirectoryForTesting(nil)
        }

        AppLog.setFileLogDirectoryForTesting(directory)
        NodeSeekDebugConfig.enableFileLogging = true
        try await body()
    }
}

private final class CookiePrepareCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

private actor SpyNotificationMarkViewedSubmitter {
    struct Submission {
        let request: NodeSeekNotificationMarkViewedRequest
        let referer: URL
    }

    private var values: [Submission] = []

    func submit(_ request: NodeSeekNotificationMarkViewedRequest, referer: URL) async throws {
        values.append(Submission(request: request, referer: referer))
    }

    func submissions() -> [Submission] {
        values
    }
}

// 避免编译器将协议的 nonisolated 隔离推断到 actor 声明。
extension SpyNotificationMarkViewedSubmitter: NodeSeekNotificationMarkViewedSubmitting {}

private final class MockNotificationURLProtocol: URLProtocol, @unchecked Sendable {
    static var statusCode = 200
    static var responseData = Data()
    static var lastRequest: URLRequest?
    static var lastRequestBody: Data?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lastRequest = request
        Self.lastRequestBody = request.httpBody ?? Self.readHTTPBodyStream(from: request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readHTTPBodyStream(from request: URLRequest) -> Data? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }
}

private struct TimeoutNotificationSubmitter: NodeSeekNotificationMarkViewedSubmitting {
    func submit(_ request: NodeSeekNotificationMarkViewedRequest, referer: URL) async throws {
        throw HiddenWebViewHTMLClientError.timeout
    }
}
