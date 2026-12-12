import Foundation

/// 查询管理记录。只发送被查看用户的 UID，不带 NodeSeek Cookie 和本机账号信息。
actor RulingHistoryClient {
    enum Failure: Error, Equatable {
        case rateLimited
        case unavailable
    }

    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let shared = RulingHistoryClient()
    static let endpoint = URL(string: "https://ns-ruling.mistj.dev/v1/rulings")!
    /// 与服务端边缘缓存时长一致，短时间内反复打开同一用户不重复请求。
    static let cacheLifetime: TimeInterval = 600

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    private let load: Loader
    private let now: @Sendable () -> Date
    private var cache: [Int: (date: Date, response: RulingHistoryResponse)] = [:]

    init(load: @escaping Loader = { try await RulingHistoryClient.session.data(for: $0) },
         now: @escaping @Sendable () -> Date = Date.init) {
        self.load = load
        self.now = now
    }

    func history(uid: Int) async throws -> RulingHistoryResponse {
        if let cached = cache[uid], now().timeIntervalSince(cached.date) < Self.cacheLifetime {
            return cached.response
        }
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uid", value: String(uid))]
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await load(request)
        } catch {
            throw Failure.unavailable
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        if http.statusCode == 429 { throw Failure.rateLimited }
        guard (200..<300).contains(http.statusCode), let decoded = try? RulingHistoryResponse.decode(data) else {
            throw Failure.unavailable
        }
        cache[uid] = (now(), decoded)
        return decoded
    }
}
