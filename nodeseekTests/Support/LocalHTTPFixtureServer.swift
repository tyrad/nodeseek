import Foundation
import Network

/// 只监听 127.0.0.1 的测试 HTTP 服务，用来让真实 WKWebView 走到状态码、响应头和慢加载等网络行为。
nonisolated final class LocalHTTPFixtureServer: @unchecked Sendable {
    struct Route: Sendable {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: String = ""
        /// 收到请求后一直不回应，让页面停在加载中。
        var hangs = false
        /// 延迟多少秒再回应，让加载停在等待响应阶段。
        var delay: TimeInterval = 0
    }

    let baseURL: URL
    private let listener: NWListener
    private let routes: [String: Route]
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var connections: [NWConnection] = []

    private init(listener: NWListener, routes: [String: Route], queue: DispatchQueue, port: UInt16) {
        self.listener = listener
        self.routes = routes
        self.queue = queue
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
    }

    static func start(routes: [String: Route]) async throws -> LocalHTTPFixtureServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "LocalHTTPFixtureServer")
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(listener.port.map { .success($0.rawValue) } ?? .failure(URLError(.cannotConnectToHost)))
                case .failed(let error):
                    once.resume(.failure(error))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
        }
        let server = LocalHTTPFixtureServer(listener: listener, routes: routes, queue: queue, port: port)
        listener.newConnectionHandler = { [weak server] connection in
            server?.handle(connection)
        }
        return server
    }

    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: baseURL)!.absoluteURL
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let open = connections
        connections.removeAll()
        lock.unlock()
        open.forEach { $0.cancel() }
    }

    private func handle(_ connection: NWConnection) {
        lock.lock()
        connections.append(connection)
        lock.unlock()
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let requestLine = data.flatMap { String(data: $0, encoding: .utf8) }?
                .split(separator: "\r\n", maxSplits: 1).first ?? ""
            let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            let route = routes[path] ?? Route(status: 404, body: "not found")
            guard !route.hangs else { return }
            queue.asyncAfter(deadline: .now() + route.delay) { [weak self] in
                self?.send(route, on: connection)
            }
        }
    }

    /// 监听状态可能多次回调，只恢复一次等待。
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?

        init(_ continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func resume(_ result: Result<UInt16, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }

    private func send(_ route: Route, on connection: NWConnection) {
        let body = Data(route.body.utf8)
        var head = "HTTP/1.1 \(route.status) Fixture\r\n"
        var headers = route.headers
        headers["Content-Type"] = headers["Content-Type"] ?? "text/html; charset=utf-8"
        headers["Content-Length"] = String(body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
