import Foundation

/// App 内置的探针适配器配置。以后支持远程目录或用户导入时，在这里合并来源。
final class ProbeAdapterRegistry: Sendable {
    static let shared = ProbeAdapterRegistry()

    /// 内置配置的资源名，按显示顺序排列。
    private static let builtinResources = ["probe-adapter-komari", "probe-adapter-cfsm", "probe-adapter-monitor", "probe-adapter-nezha"]

    let engines: [ProbeAdapterEngine]

    init(bundle: Bundle = .main) {
        engines = Self.builtinResources.compactMap { name in
            guard let url = bundle.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url) else {
                AppLog.error(.service, "probe adapter missing: \(name)")
                return nil
            }
            do {
                return try ProbeAdapterEngine(data: data)
            } catch {
                AppLog.error(.service, "probe adapter invalid: \(name) \(error)")
                return nil
            }
        }
    }

    init(engines: [ProbeAdapterEngine]) {
        self.engines = engines
    }

    func engine(id: String) -> ProbeAdapterEngine? {
        engines.first { $0.spec.id == id }
    }
}

/// 测试连接的结果。
struct ProbeConnectionInfo: Sendable {
    let version: String?
    let nodes: [ProbeNode]
}

protocol ProbeFetching: Sendable {
    func testConnection(baseURL: URL, adapterID: String, apiKey: String?) async throws -> ProbeConnectionInfo
    func snapshot(for instance: ProbeInstance, reloadNodes: Bool, includePingTasks: Bool) async throws -> ProbeSnapshot
    func history(for instance: ProbeInstance, nodeID: String, hours: Int) async throws -> [ProbeHistoryPoint]
    /// 探针被修改或删除后清掉内存缓存。
    func forget(instanceID: UUID) async
    func watchNezha(_ ids: Set<UUID>) async
    func latencies(for instance: ProbeInstance, nodeID: String) async throws -> [ProbeLatency]
}

extension ProbeFetching {
    func watchNezha(_ ids: Set<UUID>) async {}
    func latencies(for instance: ProbeInstance, nodeID: String) async throws -> [ProbeLatency] { [] }

    func testConnection(baseURL: URL, adapterID: String) async throws -> ProbeConnectionInfo {
        try await testConnection(baseURL: baseURL, adapterID: adapterID, apiKey: nil)
    }
}

/// 探针网络请求。使用独立的临时会话：不带 Cookie、不落盘缓存，与 NodeSeek 登录态完全隔离。
actor ProbeService: ProbeFetching {
    static let shared = ProbeService(apiKeyForInstance: { try ProbeKeychain.shared.apiKey(for: $0) })

    /// 节点和监测任务清单分别缓存，只有成功加载才续期。
    private nonisolated static let nodesTTL: TimeInterval = 600
    /// 趋势数据按分钟聚合，短时间内重复请求没有意义。
    private static let historyTTL: TimeInterval = 120
    /// 响应体上限，防止异常响应占用过多内存。
    private static let maxResponseBytes = 8 * 1024 * 1024

    private struct Endpoint: Equatable, Sendable {
        let baseURL: URL
        let adapterID: String
        let apiKey: String?
    }

    private struct HistoryRequest: Hashable {
        let instanceID: UUID
        let nodeID: String
        let hours: Int
    }

    private struct PingTaskCache {
        let requestID = UUID()
        let endpoint: Endpoint
        var tasks: [ProbeAdapterEngine.PingTask]?
        var validUntil = Date.distantPast
    }

    private let registry: ProbeAdapterRegistry
    private let session: URLSession
    private let nezha: NezhaClient
    private let apiKeyForInstance: @Sendable (ProbeInstance) throws -> String?
    private var nodeCache: [UUID: (endpoint: Endpoint, nodes: [ProbeNode], at: Date)] = [:]
    private var pingCache: [UUID: PingTaskCache] = [:]
    private var historyCache: [HistoryRequest: (endpoint: Endpoint, points: [ProbeHistoryPoint], at: Date)] = [:]
    private var historyTasks: [HistoryRequest: (id: UUID, endpoint: Endpoint, task: Task<[ProbeHistoryPoint], Error>)] = [:]

    init(
        registry: ProbeAdapterRegistry = .shared,
        session: URLSession? = nil,
        apiKeyForInstance: @escaping @Sendable (ProbeInstance) throws -> String? = { _ in nil }
    ) {
        self.registry = registry
        self.apiKeyForInstance = apiKeyForInstance
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = ProbeAdapterEngine.requestTimeout
            configuration.timeoutIntervalForResource = ProbeAdapterEngine.requestTimeout * 2
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration, delegate: SameHostRedirectDelegate(), delegateQueue: nil)
        }
        nezha = NezhaClient(session: self.session)
    }

    func watchNezha(_ ids: Set<UUID>) async { await nezha.watch(ids) }

    func testConnection(baseURL: URL, adapterID: String, apiKey: String?) async throws -> ProbeConnectionInfo {
        let engine = try engine(adapterID)
        let apiKey = try usableAPIKey(apiKey, engine: engine)
        if adapterID == "nezha" { return try await nezha.test(baseURL, engine: engine, token: apiKey) }
        var version: String?
        if engine.spec.requests["version"] != nil, let versionSource = engine.spec.version {
            // 版本只是展示信息，拿不到不影响连接。
            version = try? engine.version(from: await load(versionSource.request, engine: engine, baseURL: baseURL, apiKey: apiKey))
        }
        for check in Set((engine.spec.preflight ?? []).map(\.request)) {
            let object = try await load(check, engine: engine, baseURL: baseURL, apiKey: apiKey)
            do {
                try engine.runChecks(for: check, object: object)
            } catch ProbeFetchError.privateSite where apiKey != nil {
                // 面板设置仍是私有，让节点和状态请求验证本次凭据。
            }
        }
        let nodeObject = try await load(engine.spec.nodes.request, engine: engine, baseURL: baseURL, apiKey: apiKey)
        let nodes = try engine.nodes(from: nodeObject)
        let statusObject = engine.spec.status.request == engine.spec.nodes.request
            ? nodeObject : try await load(engine.spec.status.request, engine: engine, baseURL: baseURL, apiKey: apiKey)
        _ = try engine.statuses(from: statusObject)
        return ProbeConnectionInfo(version: version, nodes: nodes)
    }

    func snapshot(for instance: ProbeInstance, reloadNodes: Bool, includePingTasks: Bool = true) async throws -> ProbeSnapshot {
        let engine = try engine(instance.adapterID)
        let endpoint = try endpoint(for: instance, engine: engine)
        if instance.adapterID == "nezha" {
            return try await nezha.snapshot(instance, engine: engine, token: endpoint.apiKey, reload: reloadNodes, includeTasks: includePingTasks)
        }
        // 节点和状态来自同一接口时，只用一份响应，保证线路、节点和读数一致。
        if engine.spec.nodes.request == engine.spec.status.request {
            let object = try await load(engine.spec.status.request, engine: engine, baseURL: endpoint.baseURL, apiKey: endpoint.apiKey)
            try Task.checkCancellation()
            return try ProbeSnapshot(nodes: engine.nodes(from: object), statuses: engine.statuses(from: object), fetchedAt: Date())
        }
        async let tasks = pingTasks(for: instance.id, engine: engine, endpoint: endpoint,
                                    allowRequest: includePingTasks, reload: reloadNodes)
        let nodes: [ProbeNode]
        if !reloadNodes, let cached = nodeCache[instance.id], cached.endpoint == endpoint,
           Date().timeIntervalSince(cached.at) < Self.nodesTTL {
            nodes = cached.nodes
        } else {
            nodes = try engine.nodes(from: await load(engine.spec.nodes.request, engine: engine, baseURL: endpoint.baseURL, apiKey: endpoint.apiKey))
            try Task.checkCancellation()
            nodeCache[instance.id] = (endpoint, nodes, Date())
        }
        let statusObject = try await load(engine.spec.status.request, engine: engine, baseURL: endpoint.baseURL, apiKey: endpoint.apiKey)
        let pingTasks = await tasks
        try Task.checkCancellation()
        let statuses = try engine.statuses(from: statusObject, pingTasks: pingTasks ?? [])
        return ProbeSnapshot(nodes: nodes, statuses: statuses, fetchedAt: Date(), pingTasks: pingTasks)
    }

    private func pingTasks(for id: UUID, engine: ProbeAdapterEngine, endpoint: Endpoint,
                           allowRequest: Bool, reload: Bool) async -> [ProbeAdapterEngine.PingTask]? {
        guard allowRequest, let source = engine.spec.pingTasks else { return nil }
        let cached = pingCache[id].flatMap { $0.endpoint == endpoint ? $0 : nil }
        if !reload, let cached, cached.validUntil > Date() { return cached.tasks }

        // 失败时保留同一面板上次的清单，下次刷新重试。只有成功读到空数组才清空任务。
        var entry = PingTaskCache(endpoint: endpoint, tasks: cached?.tasks)
        pingCache[id] = entry
        guard let object = try? await load(source.request, engine: engine, baseURL: endpoint.baseURL,
                                           apiKey: endpoint.apiKey, timeout: 3),
              let tasks = engine.pingTasks(from: object) else { return entry.tasks }
        if !Task.isCancelled, pingCache[id]?.requestID == entry.requestID {
            entry.tasks = tasks
            entry.validUntil = Date().addingTimeInterval(Self.nodesTTL)
            pingCache[id] = entry
        }
        return tasks
    }

    func history(for instance: ProbeInstance, nodeID: String, hours: Int) async throws -> [ProbeHistoryPoint] {
        let engine = try engine(instance.adapterID)
        if instance.adapterID == "nezha" {
            let token = try endpoint(for: instance, engine: engine).apiKey
            return try await nezha.history(instance, engine: engine, token: token, nodeID: nodeID, hours: hours)
        }
        guard let request = engine.spec.history?.request else { return [] }
        let endpoint = try endpoint(for: instance, engine: engine)
        let key = HistoryRequest(instanceID: instance.id, nodeID: nodeID, hours: hours)
        if let cached = historyCache[key], cached.endpoint == endpoint, Date().timeIntervalSince(cached.at) < Self.historyTTL {
            return cached.points
        }
        // 合并同一节点的请求，同时让换 Key 后的请求走新连接。
        if let running = historyTasks[key], running.endpoint == endpoint { return try await running.task.value }
        historyTasks[key]?.task.cancel()
        let id = UUID()
        let task = Task {
            try engine.history(from: await self.load(request, engine: engine, baseURL: endpoint.baseURL,
                                                    apiKey: endpoint.apiKey, nodeID: nodeID, hours: hours))
        }
        historyTasks[key] = (id, endpoint, task)
        defer {
            if historyTasks[key]?.id == id { historyTasks[key] = nil }
        }
        let points = try await task.value
        guard historyTasks[key]?.id == id else { throw CancellationError() }
        historyCache[key] = (endpoint, points, Date())
        return points
    }

    func latencies(for instance: ProbeInstance, nodeID: String) async throws -> [ProbeLatency] {
        guard instance.adapterID == "nezha" else { return [] }
        let engine = try engine(instance.adapterID)
        let token = try endpoint(for: instance, engine: engine).apiKey
        return try await nezha.latencies(instance, engine: engine, token: token, nodeID: nodeID)
    }

    func forget(instanceID: UUID) async {
        await nezha.forget(instanceID)
        nodeCache[instanceID] = nil
        pingCache[instanceID] = nil
        historyCache = historyCache.filter { $0.key.instanceID != instanceID }
        for key in historyTasks.keys.filter({ $0.instanceID == instanceID }) {
            historyTasks.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func endpoint(for instance: ProbeInstance, engine: ProbeAdapterEngine) throws -> Endpoint {
        let apiKey: String?
        if case .header = engine.spec.auth, instance.usesCredential {
            apiKey = try usableAPIKey(apiKeyForInstance(instance), engine: engine)
        } else {
            apiKey = nil
        }
        return Endpoint(baseURL: instance.baseURL, adapterID: instance.adapterID, apiKey: apiKey)
    }

    private func usableAPIKey(_ value: String?, engine: ProbeAdapterEngine) throws -> String? {
        guard case .header = engine.spec.auth,
              let key = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else { throw ProbeFetchError.unauthorized }
        return key
    }

    private func engine(_ id: String) throws -> ProbeAdapterEngine {
        guard let engine = registry.engine(id: id) else { throw ProbeFetchError.unsupported }
        return engine
    }

    private func load(_ name: String, engine: ProbeAdapterEngine, baseURL: URL, apiKey: String?,
                      nodeID: String? = nil, hours: Int? = nil,
                      timeout: TimeInterval = ProbeAdapterEngine.requestTimeout) async throws -> Any {
        var request: URLRequest
        do {
            request = try engine.request(name, baseURL: baseURL, nodeID: nodeID, hours: hours, token: apiKey)
            request.timeoutInterval = timeout
        } catch {
            throw ProbeFetchError.unsupported
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            ProbeWidgetLog.record("adapter=\(engine.spec.id) request=\(name) url_error=\(error.errorCode)", failed: true)
            throw ProbeFetchError.unreachable
        } catch {
            throw ProbeFetchError.unreachable
        }
        guard data.count <= Self.maxResponseBytes, let http = response as? HTTPURLResponse else { throw ProbeFetchError.decoding }
        // 只记录请求名和状态码，不记录地址和响应体。
        if !(200..<300).contains(http.statusCode) {
            ProbeWidgetLog.record("adapter=\(engine.spec.id) request=\(name) http=\(http.statusCode)")
        }
        do {
            return try engine.json(from: data, httpStatus: http.statusCode)
        } catch ProbeFetchError.privateSite where apiKey != nil {
            throw ProbeFetchError.unauthorized
        }
    }
}

/// 只允许同一域名、同一端口、https 的重定向，防止以后带令牌的请求被重定向到别的站点。
private final class SameHostRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let original = task.originalRequest?.url
        let target = request.url
        let sameOrigin = !(task is URLSessionWebSocketTask) && target?.scheme == "https" && target?.host == original?.host && target?.port == original?.port
        completionHandler(sameOrigin ? request : nil)
    }
}
