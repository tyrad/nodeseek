import Foundation

extension ProbeInstance {
    /// 令牌被撤销后，各进程都必须停止自动请求。新配置不继承旧代次的失败。
    nonisolated var nezhaFailure: ProbeFetchError? {
        get {
            guard adapterID == "nezha", let configurationID else { return nil }
            return ProbeSharedStorage.currentProcessDefaults().string(forKey: "probe.pause." + configurationID.uuidString)
                .flatMap(ProbeFetchError.init(rawValue:))
        }
        nonmutating set {
            guard adapterID == "nezha", let configurationID else { return }
            ProbeSharedStorage.currentProcessDefaults().set(newValue?.rawValue, forKey: "probe.pause." + configurationID.uuidString)
        }
    }
}

actor NezhaClient {
    private let session: URLSession
    private let isWidget = Bundle.main.bundleURL.pathExtension == "appex"
    private var watching = Set<UUID>()
    /// 持久化快照不代表当前凭据仍有权读取这些节点。
    private var inventory: [UUID: (generation: UUID, nodes: Set<String>)] = [:]
    private var streams: [UUID: Stream] = [:]
    private var retryAfter: [UUID: Date] = [:]

    private struct Stream {
        let id: UUID
        let generation: UUID?
        let baseURL: URL
        let socket: URLSessionWebSocketTask
        var latest: ProbeSnapshot?
    }

    init(session: URLSession) { self.session = session }

    func watch(_ ids: Set<UUID>) {
        watching = ids
        for id in streams.keys where !ids.contains(id) { disconnect(id) }
    }

    func forget(_ id: UUID) {
        for key in running.keys where key.instanceID == id { running.removeValue(forKey: key)?.task.cancel() }
        extras = extras.filter { $0.key.instanceID != id }
        disconnect(id)
        retryAfter[id] = nil
        inventory[id] = nil
    }

    private func disconnect(_ id: UUID) {
        streams.removeValue(forKey: id)?.socket.cancel(with: .goingAway, reason: nil)
    }

    func test(_ url: URL, engine: ProbeAdapterEngine, token: String?) async throws -> ProbeConnectionInfo {
        var instance = ProbeInstance(name: "", baseURL: url, adapterID: "nezha")
        instance.authMode = token == nil ? .guest : .token
        defer { forget(instance.id) }
        let snapshot: ProbeSnapshot
        do {
            snapshot = try await status(instance, engine: engine, token: token, manual: false)
        } catch ProbeFetchError.upgradeFailed {
            // 升级失败时 URLSession 不提供响应体。仅手动测试时通过同权限普通接口补判。
            do {
                _ = try await get("groups", instance, engine, nil)
            } catch ProbeFetchError.unauthorized { throw ProbeFetchError.privateSite }
            throw ProbeFetchError.upgradeFailed
        }
        return ProbeConnectionInfo(version: nil, nodes: snapshot.nodes)
    }

    private func get(_ name: String, _ instance: ProbeInstance, _ engine: ProbeAdapterEngine, _ token: String?,
                     nodeID: String? = nil) async throws -> (Any, Date) {
        try Task.checkCancellation()
        if let failure = instance.nezhaFailure { throw failure }
        if let until = retryAfter[instance.id], until > Date() { throw ProbeFetchError.unreachable }
        if instance.authMode == .token {
            guard let token else { throw ProbeFetchError.credentialUnavailable }
            let suffix = token.utf8.dropFirst(4)
            guard token.hasPrefix("nzp_"), (32...128).contains(suffix.count),
                  suffix.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { throw ProbeFetchError.unauthorized }
        }
        var request = try engine.request(name, baseURL: instance.baseURL, nodeID: nodeID, token: token)
        request.timeoutInterval = name == "servers" ? 5 : 3
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let failure = instance.nezhaFailure { throw failure }
        guard let http = response as? HTTPURLResponse, data.count <= (isWidget ? 1 : 8) * 1024 * 1024 else {
            throw ProbeFetchError.decoding
        }
        if !(200..<300).contains(http.statusCode) {
            ProbeWidgetLog.record("adapter=nezha request=\(name) http=\(http.statusCode)")
        }
        let root = (try? JSONSerialization.jsonObject(with: data)) as? NezhaPayload.Object
        do {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            switch http.statusCode {
            case 401 where token != nil: throw ProbeFetchError.unauthorized
            case 403: throw ProbeFetchError.forbidden
            case 404: throw ProbeFetchError.unsupported
            case 429:
                let header = http.value(forHTTPHeaderField: "Retry-After") ?? ""
                let seconds = Double(header) ?? formatter.date(from: header)?.timeIntervalSinceNow ?? 60
                retryAfter[instance.id] = Date().addingTimeInterval(seconds.isFinite ? max(seconds, 1) : 60)
                throw ProbeFetchError.unreachable
            case 500...: throw ProbeFetchError.unreachable
            case 200..<300, 401: break
            default: throw ProbeFetchError.decoding
            }
            guard let root else { throw ProbeFetchError.decoding }
            let payload = try NezhaPayload.payload(root)
            guard (200..<300).contains(http.statusCode) else { throw ProbeFetchError.decoding }
            let clock = http.value(forHTTPHeaderField: "Date").flatMap(formatter.date(from:)) ?? Date()
            return (name == "servers" ? root : payload, clock)
        } catch let error as ProbeFetchError {
            if token != nil && (error == .unauthorized || (name == "servers" && error == .forbidden)) {
                instance.nezhaFailure = error
                inventory[instance.id] = nil
                for key in running.keys where key.generation == instance.configurationID {
                    running[key]?.task.cancel()
                }
            }
            throw error
        }
    }

    // 同一配置下合并列表、详情的可选请求。组件只对所选线路取数。
    private nonisolated struct Query: Hashable, Sendable {
        let instanceID: UUID
        let generation: UUID
        let name: String
        let node: String?
    }
    private nonisolated enum Extra: Sendable {
        case catalog(NezhaCatalog)
        case legacy
        case modern(tsdb: Bool)
        case latency([ProbeLatency])
        case cpu([ProbeHistoryPoint])
        case denied
    }
    private var extras: [Query: (until: Date, value: Extra)] = [:]
    private var running: [Query: (id: UUID, task: Task<Extra, Error>)] = [:]

    func snapshot(_ instance: ProbeInstance, engine: ProbeAdapterEngine, token: String?,
                  reload: Bool, includeTasks: Bool) async throws -> ProbeSnapshot {
        var result = try await status(instance, engine: engine, token: token, manual: reload)
        try Task.checkCancellation()
        if let generation = instance.configurationID {
            let current = Set(result.nodes.map(\.id))
            inventory[instance.id] = (generation, current)
            extras = extras.filter { query, cached in
                guard query.instanceID == instance.id else { return true }
                guard query.generation == generation, cached.until > Date() else { return false }
                return query.node.map(current.contains) ?? true
            }
        }
        guard includeTasks else { return result }
        do {
            let value = try await extra("services", instance, engine, token, reload: reload)
            if case .catalog(let catalog) = value { result.nezhaCatalog = catalog }
            if case .denied = value { result.nezhaCatalog = NezhaCatalog(tasks: [], fetchedAt: Date()) }
        } catch {
            if let failure = instance.nezhaFailure { throw failure }
            try Task.checkCancellation()
        }
        return result
    }

    func latencies(_ instance: ProbeInstance, engine: ProbeAdapterEngine, token: String?, nodeID: String) async throws -> [ProbeLatency] {
        guard canRead(instance, node: nodeID) else { return [] }
        var route = "latency"
        if token == nil {
            // 游客 setting 通常没有 version。只有 V1 的已知结构才使用旧路由。
            let capability = try? await extra("settings", instance, engine, token)
            if case .legacy = capability { route = "legacyLatency" }
        }
        let value = try await extra(route, instance, engine, token, node: nodeID)
        guard case .latency(let values) = value else { return [] }
        return values
    }

    private func canRead(_ instance: ProbeInstance, node: String) -> Bool {
        guard let scope = inventory[instance.id], scope.generation == instance.configurationID,
              instance.nezhaFailure == nil else { return false }
        return scope.nodes.contains(node) && !instance.hiddenNodeIDs.contains(node)
    }

    func history(_ instance: ProbeInstance, engine: ProbeAdapterEngine, token: String?, nodeID: String, hours: Int) async throws -> [ProbeHistoryPoint] {
        guard canRead(instance, node: nodeID) else { return [] }
        let capability = try await extra("settings", instance, engine, token)
        guard case .modern(true) = capability else { return [] }
        let value = try await extra("metrics", instance, engine, token, node: nodeID)
        guard case .cpu(let points) = value else { return [] }
        let cutoff = Date().addingTimeInterval(-Double(hours) * 3600)
        return points.filter { $0.date >= cutoff }
    }

    private func extra(_ name: String, _ instance: ProbeInstance, _ engine: ProbeAdapterEngine, _ token: String?,
                       node: String? = nil, reload: Bool = false) async throws -> Extra {
        try Task.checkCancellation()
        guard let generation = instance.configurationID, instance.authMode != nil else { throw ProbeFetchError.credentialUnavailable }
        if let failure = instance.nezhaFailure { throw failure }
        let query = Query(instanceID: instance.id, generation: generation, name: name, node: node)
        if !reload, let cached = extras[query], cached.until > Date() { return cached.value }
        if let existing = running[query] { return try await existing.task.value }
        let id = UUID()
        let task = Task {
            try await self.loadExtra(query, instance, engine, token)
        }
        running[query] = (id, task)
        defer { if running[query]?.id == id { running[query] = nil } }
        let value = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard running[query]?.id == id else { throw CancellationError() }
        let ttl: TimeInterval
        switch value {
        case .latency: ttl = isWidget ? 0 : 30
        case .cpu: ttl = 120
        default: ttl = 600
        }
        extras[query] = (Date().addingTimeInterval(ttl), value)
        return value
    }

    private func loadExtra(_ query: Query, _ instance: ProbeInstance, _ engine: ProbeAdapterEngine,
                           _ token: String?) async throws -> Extra {
        do {
            let (body, now) = try await get(query.name, instance, engine, token, nodeID: query.node)
            switch query.name {
            case "settings":
                guard let settings = body as? NezhaPayload.Object else { throw ProbeFetchError.decoding }
                if let enabled = settings["tsdb_enabled"] as? Bool { return .modern(tsdb: enabled) }
                let version = settings["version"] as? String
                if version?.hasPrefix("v1.") == true || (version == nil && settings["config"] is NezhaPayload.Object) {
                    return .legacy
                }
                return .modern(tsdb: false)
            case "services":
                return .catalog(try NezhaCatalog(payload: body, generation: query.generation, now: Date()))
            case "metrics":
                return .cpu(try NezhaPayload.cpu(body, nodeID: query.node ?? "", now: now))
            default:
                return .latency(try NezhaPayload.intervals(body, nodeID: query.node ?? "", generation: query.generation, now: now))
            }
        } catch ProbeFetchError.forbidden {
            return .denied
        }
    }

    private func status(_ instance: ProbeInstance, engine: ProbeAdapterEngine, token: String?, manual: Bool) async throws -> ProbeSnapshot {
        let start = Date()
        if let failure = instance.nezhaFailure { throw failure }
        if retryAfter[instance.id] ?? .distantPast > start { throw ProbeFetchError.unreachable }
        switch instance.authMode {
        case .token:
            do {
                let (root, clock) = try await get("servers", instance, engine, token)
                let servers = try NezhaPayload.servers(root)
                return try ProbeSnapshot(nodes: engine.nodes(from: servers), statuses: engine.statuses(from: servers, now: clock),
                                         fetchedAt: Date(), configurationID: instance.configurationID, requestedAt: start)
            } catch let error as URLError {
                ProbeWidgetLog.record("adapter=nezha request=servers url_error=\(error.errorCode)", failed: true)
                retryAfter[instance.id] = Date().addingTimeInterval(10)
                throw ProbeFetchError.unreachable
            }
        case .guest:
            guard token == nil else { throw ProbeFetchError.credentialUnavailable }
            return try await frame(instance, engine, manual: manual)
        case nil: throw ProbeFetchError.credentialUnavailable
        }
    }

    private func frame(_ instance: ProbeInstance, _ engine: ProbeAdapterEngine, manual: Bool) async throws -> ProbeSnapshot {
        let id = instance.id
        let start = Date()
        if let existing = streams[id], existing.generation != instance.configurationID || existing.baseURL != instance.baseURL {
            disconnect(id)
        }
        if streams[id] == nil {
            var request = try engine.request("stream", baseURL: instance.baseURL)
            guard var components = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            else { throw ProbeFetchError.unsupported }
            components.scheme = "wss"
            request.url = components.url
            request.setValue(instance.baseURL.absoluteString, forHTTPHeaderField: "Origin")
            let socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = (isWidget ? 1 : 4) * 1024 * 1024
            streams[id] = Stream(id: UUID(), generation: instance.configurationID, baseURL: instance.baseURL, socket: socket)
            socket.resume()
            if watching.contains(id) {
                Task { await pump(instance, engine, socket) }
            } else {
                defer { if streams[id]?.socket === socket { disconnect(id) } }
                return try await receive(instance, engine, socket)
            }
        }
        let streamID = streams[id]?.id
        while Date().timeIntervalSince(start) < 5 {
            try Task.checkCancellation()
            guard let stream = streams[id], stream.id == streamID else { throw ProbeFetchError.unreachable }
            if let latest = stream.latest, Date().timeIntervalSince(latest.fetchedAt) <= 5,
               !manual || latest.fetchedAt >= start { return latest }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw ProbeFetchError.unreachable
    }

    private func pump(_ instance: ProbeInstance, _ engine: ProbeAdapterEngine, _ socket: URLSessionWebSocketTask) async {
        let id = instance.id
        while streams[id]?.socket === socket {
            do {
                let frame = try await receive(instance, engine, socket)
                guard streams[id]?.socket === socket else { return }
                streams[id]?.latest = frame
            } catch {
                guard streams[id]?.socket === socket else { return }
                disconnect(id)
                retryAfter[id] = Date().addingTimeInterval(5)
            }
        }
    }

    private func receive(_ instance: ProbeInstance, _ engine: ProbeAdapterEngine, _ socket: URLSessionWebSocketTask) async throws -> ProbeSnapshot {
        let start = Date()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { timeout.cancel() }
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await withTaskCancellationHandler {
                try await socket.receive()
            } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
        } catch {
            try Task.checkCancellation()
            let code = (error as? URLError)?.code
            let status = (socket.response as? HTTPURLResponse)?.statusCode
            ProbeWidgetLog.record("adapter=nezha request=socket http=\(status ?? 0) url_error=\(code?.rawValue ?? 0)", failed: true)
            if code == .dataLengthExceedsMaximum { throw ProbeFetchError.decoding }
            if let response = socket.response as? HTTPURLResponse, response.statusCode != 101 {
                throw ProbeFetchError.upgradeFailed
            }
            if code == .badServerResponse || code == .cannotParseResponse || code == .unknown {
                throw ProbeFetchError.upgradeFailed
            }
            throw ProbeFetchError.unreachable
        }
        guard case .string(let text) = message else { throw ProbeFetchError.decoding }
        let servers = try engine.json(from: Data(text.utf8), httpStatus: 200)
        guard (servers as? NezhaPayload.Object)?["now"] != nil else { throw ProbeFetchError.decoding }
        return try ProbeSnapshot(nodes: engine.nodes(from: servers), statuses: engine.statuses(from: servers),
                                 fetchedAt: Date(), configurationID: instance.configurationID, requestedAt: start)
    }
}
