import Foundation

@MainActor
protocol DirectMessageLoading {
    func load(peerID: Int, as identity: DirectMessageIdentity) async throws -> DirectMessageHistory
    func send(_ text: String, to peerID: Int, as identity: DirectMessageIdentity) async throws
}

nonisolated enum DirectMessageError: Error, Equatable {
    case loginRequired
    case sessionChanged
    case invalidResponse
    case rejected(String?)
    case unconfirmed
}

@MainActor
final class DirectMessageClient: DirectMessageLoading {
    private static let uncachedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: DirectMessageRedirectPolicy(), delegateQueue: nil)
    }()

    private let accountStore: CurrentAccountStore
    private let session: URLSession
    private let baseURL: URL
    private let prepareCookies: @MainActor () async -> Void
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
        }
        return decoder
    }()

    init(
        accountStore: CurrentAccountStore = .shared,
        session: URLSession? = nil,
        baseURL: URL = NodeSeekSite.baseURL,
        prepareCookies: @escaping @MainActor () async -> Void = { await NodeSeekCookieSession().prepareHTTPLoad() }
    ) {
        self.accountStore = accountStore
        self.session = session ?? Self.uncachedSession
        self.baseURL = baseURL
        self.prepareCookies = prepareCookies
    }

    func load(peerID: Int, as identity: DirectMessageIdentity) async throws -> DirectMessageHistory {
        guard peerID > 0 else { throw DirectMessageError.invalidResponse }
        let request = makeRequest(path: "/api/notification/message/with/\(peerID)")
        let data = try await perform(request, as: identity)
        guard let history = try? decoder.decode(DirectMessageHistory.self, from: data),
              history.peer.id == peerID,
              history.messages.allSatisfy({ message in
                  (message.senderID == identity.userID && message.receiverID == peerID)
                      || (message.senderID == peerID && message.receiverID == identity.userID)
              }) else { throw DirectMessageError.invalidResponse }
        return history
    }

    func send(_ text: String, to peerID: Int, as identity: DirectMessageIdentity) async throws {
        guard peerID > 0,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DirectMessageError.rejected(nil)
        }
        var request = makeRequest(path: "/api/notification/message/send")
        request.httpMethod = "POST"
        request.setValue(baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                         forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode(SendBody(receiverUid: peerID, content: text, markdown: true))
        _ = try await perform(request, as: identity)
    }

    private func makeRequest(path: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 20)
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: baseURL.appendingPathComponent("notification"))
        return request
    }

    private func perform(_ request: URLRequest, as identity: DirectMessageIdentity) async throws -> Data {
        guard await isCurrent(identity) else { throw DirectMessageError.sessionChanged }
        let cookieStartedAt = Date()
        await prepareCookies()
        let cookieMs = AppLog.elapsedMilliseconds(since: cookieStartedAt)
        if cookieMs >= 1000 {
            AppLog.warning(.service, "私信请求准备 Cookie 偏慢 path=\(request.url?.path ?? ""), cookieMs=\(cookieMs)")
        }
        var request = request
        // 固定请求使用的 Cookie，切号后在途请求也不会带上新账号的凭证。
        request.httpShouldHandleCookies = false
        if let url = request.url, let cookies = HTTPCookieStorage.shared.cookies(for: url) {
            for (key, value) in HTTPCookie.requestHeaderFields(with: cookies) {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        guard await isCurrent(identity) else { throw DirectMessageError.sessionChanged }
        try Task.checkCancellation()
        let isSend = request.httpMethod == "POST"
        let data: Data
        let response: URLResponse
        let requestStartedAt = Date()
        do {
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where !isSend && error.code == .networkConnectionLost {
                // 复用的长连接可能已被服务端或网络切换断开，读取请求换新连接重试一次；发送不重试，避免重复投递。
                AppLog.warning(.service, "私信读取连接中断，重试一次 path=\(request.url?.path ?? "")")
                try Task.checkCancellation()
                (data, response) = try await session.data(for: request)
            }
        } catch {
            let nsError = error as NSError
            AppLog.warning(.service, "私信请求失败 path=\(request.url?.path ?? ""), error=\(nsError.domain)(\(nsError.code)), requestMs=\(AppLog.elapsedMilliseconds(since: requestStartedAt))")
            if isSend { throw DirectMessageError.unconfirmed }
            throw error
        }
        let http = response as? HTTPURLResponse
        AppLog.info(.service, "私信请求响应 path=\(request.url?.path ?? ""), status=\(http?.statusCode ?? -1), bytes=\(data.count), cookieMs=\(cookieMs), requestMs=\(AppLog.elapsedMilliseconds(since: requestStartedAt))")
        guard let http, http.url == request.url else {
            throw isSend ? DirectMessageError.unconfirmed : DirectMessageError.invalidResponse
        }
        let envelope = try? decoder.decode(Envelope.self, from: data)
        if http.statusCode == 401 || envelope?.message?.localizedCaseInsensitiveContains("USER NOT FOUND") == true {
            throw DirectMessageError.loginRequired
        }
        if isSend && http.statusCode >= 500 { throw DirectMessageError.unconfirmed }
        if let envelope, !envelope.success {
            throw DirectMessageError.rejected(envelope.message.map(NotificationErrorLogSummary.redact))
        }
        guard (200..<300).contains(http.statusCode), envelope?.success == true else {
            if isSend && (200..<300).contains(http.statusCode) { throw DirectMessageError.unconfirmed }
            throw DirectMessageError.invalidResponse
        }
        return data
    }

    private func isCurrent(_ identity: DirectMessageIdentity) async -> Bool {
        guard !AccountSwitchCoordinator.shared.isTransitioning else { return false }
        let session = await accountStore.directMessageIdentity()
        return session == identity && !AccountSwitchCoordinator.shared.isTransitioning
    }

    private struct Envelope: Decodable {
        let success: Bool
        let message: String?
    }

    private struct SendBody: Encodable {
        let receiverUid: Int
        let content: String
        let markdown: Bool
    }
}

private nonisolated final class DirectMessageRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension CurrentAccountStore {
    func directMessageIdentity() -> DirectMessageIdentity? {
        guard let sessionID, let account = snapshot()?.account, account.isLoggedIn,
              let userID = account.nodeSeekUID else { return nil }
        return DirectMessageIdentity(userID: userID, sessionID: sessionID)
    }
}
