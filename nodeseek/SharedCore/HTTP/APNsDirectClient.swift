import CryptoKit
import Foundation

nonisolated enum APNsEnvironment: Equatable, Sendable {
    case production
    case sandbox

    var host: String {
        switch self {
        case .production: return "api.push.apple.com"
        case .sandbox: return "api.sandbox.push.apple.com"
        }
    }

    var other: APNsEnvironment { self == .production ? .sandbox : .production }
}

nonisolated enum APNsPushResult: Equatable, Sendable {
    case accepted
    case rejected(reason: String, status: Int)
}

/// 手机直接向 APNs 发推送，只用于推送诊断里给本机发测试消息，不经过 ns-apns。
actor APNsDirectClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let shared = APNsDirectClient()

    private let transport: Transport
    private let now: @Sendable () -> Date
    private var cachedToken: (value: String, issuedAt: Date)?

    init(transport: Transport? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport ?? Self.defaultTransport
        self.now = now
    }

    /// 先发往预期环境；Token 属于另一侧环境时再试一次，与 ns-apns 的做法一致。
    func send(payload: Data, to deviceToken: String, preferring environment: APNsEnvironment) async throws -> APNsPushResult {
        let first = try await push(payload, to: deviceToken, environment: environment)
        guard case .rejected(reason: "BadDeviceToken", _) = first else { return first }
        return try await push(payload, to: deviceToken, environment: environment.other)
    }

    private func push(_ payload: Data, to deviceToken: String, environment: APNsEnvironment) async throws -> APNsPushResult {
        guard let url = URL(string: "https://\(environment.host)/3/device/\(deviceToken)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("bearer \(try providerToken())", forHTTPHeaderField: "authorization")
        request.setValue(APNsCredentials.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue("10", forHTTPHeaderField: "apns-priority")
        // 测试消息过几分钟就没有意义了，避免离线后突然冒出来。
        request.setValue(String(Int(now().timeIntervalSince1970) + 300), forHTTPHeaderField: "apns-expiration")

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 200 { return .accepted }
        let reason = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.reason
        return .rejected(reason: reason ?? "HTTP \(http.statusCode)", status: http.statusCode)
    }

    /// 苹果要求鉴权 Token 20 分钟内不重复生成、60 分钟内必须更新。
    private func providerToken() throws -> String {
        let date = now()
        if let cachedToken, (0..<40 * 60).contains(date.timeIntervalSince(cachedToken.issuedAt)) { return cachedToken.value }
        let value = try Self.makeProviderToken(issuedAt: date)
        cachedToken = (value, date)
        return value
    }

    static func makeProviderToken(issuedAt date: Date) throws -> String {
        let header = #"{"alg":"ES256","kid":"\#(APNsCredentials.keyID)"}"#
        let claims = #"{"iss":"\#(APNsCredentials.teamID)","iat":\#(Int(date.timeIntervalSince1970))}"#
        let body = base64URL(Data(header.utf8)) + "." + base64URL(Data(claims.utf8))
        let key = try P256.Signing.PrivateKey(pemRepresentation: APNsCredentials.privateKey)
        return body + "." + base64URL(try key.signature(for: Data(body.utf8)).rawRepresentation)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static let defaultTransport: Transport = { request in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    private struct ErrorBody: Decodable {
        let reason: String
    }
}
