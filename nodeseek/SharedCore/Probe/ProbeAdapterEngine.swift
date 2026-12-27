import Foundation

/// 配置文件本身不合法。与 `ProbeFetchError`（运行时请求失败）分开，便于在加载配置时就拒绝。
nonisolated enum ProbeAdapterSpecError: Error, Equatable {
    case unsupportedSpecVersion(Int)
    case invalidPath(String)
    case unsafeRequestPath(String)
    case missingRequest(String)
    case invalidJSON
}

/// 按配置构造请求、解析响应。纯函数，不发起网络，App 与以后的小组件扩展共用。
nonisolated struct ProbeAdapterEngine: Sendable {
    static let requestTimeout: TimeInterval = 10

    let spec: ProbeAdapterSpec

    init(spec: ProbeAdapterSpec) throws {
        try Self.validate(spec)
        self.spec = spec
    }

    init(data: Data) throws {
        let spec: ProbeAdapterSpec
        do {
            spec = try JSONDecoder().decode(ProbeAdapterSpec.self, from: data)
        } catch {
            throw ProbeAdapterSpecError.invalidJSON
        }
        try self.init(spec: spec)
    }

    // MARK: - 请求

    /// 规范化用户输入的面板地址：只接受 https，去掉路径、查询和账号信息。
    static func normalizedBaseURL(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        var normalized = URLComponents()
        normalized.scheme = "https"
        normalized.host = host.lowercased()
        normalized.port = components.port
        return normalized.url
    }

    /// 构造配置里名为 `name` 的请求。最终地址必须仍在 `baseURL` 的域名和端口下。
    func request(
        _ name: String,
        baseURL: URL,
        nodeID: String? = nil,
        nodeIDs: [String] = [],
        hours: Int? = nil,
        token: String? = nil
    ) throws -> URLRequest {
        guard let template = spec.requests[name] else { throw ProbeAdapterSpecError.missingRequest(name) }
        var path = template.path
        if let nodeID {
            let encoded = nodeID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? nodeID
            path = path.replacingOccurrences(of: "{nodeID}", with: encoded)
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ProbeAdapterSpecError.unsafeRequestPath(template.path)
        }
        // 模板路径是 ASCII，节点 ID 已单独编码，这里直接按已编码路径设置，避免二次编码。
        components.percentEncodedPath = path
        if let query = template.query, !query.isEmpty {
            components.queryItems = query.keys.sorted().map { key in
                URLQueryItem(name: key, value: substitute(query[key] ?? "", nodeID: nodeID, hours: hours))
            }
        }
        guard let url = components.url, url.host == baseURL.host, url.port == baseURL.port, url.scheme == "https" else {
            throw ProbeAdapterSpecError.unsafeRequestPath(template.path)
        }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = template.method.uppercased()
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = template.body {
            let object = substituteBody(body, nodeID: nodeID, nodeIDs: nodeIDs, hours: hours)
            request.httpBody = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if case let .header(header, prefix) = spec.auth, let token, !token.isEmpty {
            request.setValue(prefix + token, forHTTPHeaderField: header)
        }
        return request
    }

    // MARK: - 解析

    /// 校验响应状态与错误规则；通过时返回解析后的 JSON。
    func json(from data: Data, httpStatus: Int) throws -> Any {
        let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let body = String(data: data.prefix(4096), encoding: .utf8) ?? ""
        for rule in spec.errors ?? [] where matches(rule, httpStatus: httpStatus, body: body, object: object) {
            throw rule.error
        }
        switch httpStatus {
        case 200..<300: break
        case 401, 403: throw ProbeFetchError.unauthorized
        case 404: throw ProbeFetchError.unsupported
        case 500...: throw ProbeFetchError.unreachable
        default: throw ProbeFetchError.decoding
        }
        guard let object else { throw ProbeFetchError.decoding }
        if spec.id == "nezha" { return try NezhaPayload.servers(object) }
        return object
    }

    func version(from object: Any) -> String? {
        spec.version.flatMap { ProbeJSONPath.string(ProbeJSONPath.first($0.path, in: object)) }
    }

    /// 执行某个请求对应的检查项，命中时抛出配置指定的错误。
    func runChecks(for request: String, object: Any) throws {
        for check in spec.preflight ?? [] where check.request == request {
            if check.equals.matches(ProbeJSONPath.first(check.path, in: object)) { throw check.error }
        }
    }

    func nodes(from object: Any) throws -> [ProbeNode] {
        let items = ProbeJSONPath.values(spec.nodes.items, in: object)
        guard !items.isEmpty || isEmptyCollection(spec.nodes.items, in: object) else { throw ProbeFetchError.decoding }
        return items.compactMap { item in
            let fields = spec.nodes.fields
            guard let id = string("id", fields, item) else { return nil }
            return ProbeNode(
                id: id,
                name: string("name", fields, item) ?? String(id.prefix(8)),
                region: string("region", fields, item),
                group: string("group", fields, item),
                os: string("os", fields, item),
                cpuCores: number("cpuCores", fields, item).map { Int($0) },
                memTotal: positiveInt("memTotal", fields, item),
                diskTotal: positiveInt("diskTotal", fields, item),
                weight: number("weight", fields, item).map { Int($0) } ?? 0,
                virtualization: string("virtualization", fields, item),
                arch: string("arch", fields, item),
                tags: ProbePlan.tags(from: string("tags", fields, item)),
                remark: string("remark", fields, item),
                plan: plan(fields, item)
            )
        }
    }

    nonisolated struct PingTask: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let type: String?
        let clients: Set<String>

        func latency(sample: ProbeLatency?) -> ProbeLatency {
            ProbeLatency(id: id, name: sample?.name ?? name, type: type, latest: sample?.latest,
                         average: sample?.average, failurePercent: sample?.failurePercent)
        }
    }

    /// 保留面板返回的任务顺序。default_on 仅面向新增节点，已有节点按 clients 判断。
    func pingTasks(from object: Any) -> [PingTask]? {
        guard let source = spec.pingTasks,
              let items = ProbeJSONPath.first(source.path, in: object) as? [Any] else { return nil }
        var seen = Set<String>()
        let tasks = items.compactMap { item -> PingTask? in
            guard let task = item as? [String: Any],
                  let id = ProbeJSONPath.string(task["id"]),
                  let name = ProbeJSONPath.string(task["name"]),
                  seen.insert(id).inserted else { return nil }
            let type = ProbeJSONPath.string(task["type"])?.uppercased()
            let clients = Set(task["clients"] as? [String] ?? [])
            return PingTask(id: id, name: name, type: type, clients: clients)
        }
        return !items.isEmpty && tasks.isEmpty ? nil : tasks
    }

    /// 返回 `[节点 ID: 状态]`。`now` 用于时间新鲜度规则。
    func statuses(from object: Any, pingTasks: [PingTask] = [], now: Date = Date()) throws -> [String: ProbeStatus] {
        let items = ProbeJSONPath.values(spec.status.items, in: object)
        guard !items.isEmpty || isEmptyCollection(spec.status.items, in: object) else { throw ProbeFetchError.decoding }
        var result: [String: ProbeStatus] = [:]
        let fields = spec.status.fields
        let config = (object as? [String: Any])?["sysConfig"] as? [String: Any] ?? [:]
        let clock = spec.id == "nezha" ? ProbeJSONPath.date((object as? [String: Any])?["now"], format: .unixMillis) ?? now : now
        let reports = latestReports(in: object)
        for server in items {
            guard let id = string("id", fields, server) else { continue }
            let item = reports[id]?.applying(to: server) ?? server
            var sampledAt = date("sampledAt", fields, item)
            if spec.id == "nezha", let stamp = sampledAt, stamp.timeIntervalSince(clock) > 5 { sampledAt = nil }
            let online: Bool
            switch spec.status.online {
            case let .bool(path):
                online = (ProbeJSONPath.first(path, in: item) as? NSNumber)?.boolValue ?? false
            case let .freshness(path, format, seconds):
                let last = ProbeJSONPath.date(ProbeJSONPath.first(path, in: item), format: format)
                online = last.map { clock.timeIntervalSince($0) <= seconds && (spec.id != "nezha" || sampledAt != nil) } ?? false
            }
            result[id] = ProbeStatus(
                nodeID: id, online: online, sampledAt: sampledAt, metrics: metrics(fields, item, now: now),
                latencies: latencies(for: id, in: item, tasks: pingTasks, config: config)
            )
        }
        return result
    }

    /// CF 的服务器列表可能仍在缓存期。同一批里的每个采样点不一定包含全部指标。
    private nonisolated struct LatestReport {
        var readings: [String: (time: Double, value: Any)] = [:]

        private static func timestamp(_ value: Any?) -> Double? {
            guard let time = ProbeJSONPath.number(value), time > 0, Int64(exactly: time.rounded()) != nil else { return nil }
            return time
        }

        mutating func merge(_ sample: [String: Any], scales: [String: Double], latencyKeys: [(String, String)]) {
            guard let data = sample["data"] as? [String: Any],
                  let time = Self.timestamp(sample["ts"]) ?? Self.timestamp(data["sample_timestamp"])
                    ?? Self.timestamp(data["last_updated"]) else { return }
            for (key, value) in data where time > (readings[key]?.time ?? 0) {
                guard let scale = scales[key], let number = ProbeJSONPath.number(value),
                      Int64(exactly: (number * scale).rounded()) != nil else { continue }
                readings[key] = (time, value)
            }
            // 延迟和丢包率必须来自同一轮。成功但未提供丢包率时清除旧值。
            for (pingKey, lossKey) in latencyKeys where time > (readings[pingKey]?.time ?? 0) {
                guard let ping = data[pingKey],
                      ProbeAdapterEngine.slotReading(ping, loss: data[lossKey]) != nil else { continue }
                readings[pingKey] = (time, ping)
                readings[lossKey] = (time, data[lossKey] ?? NSNull())
            }
        }

        func applying(to item: Any) -> Any {
            guard var server = item as? [String: Any] else { return item }
            let baseline = Self.timestamp(server["last_updated"]) ?? 0
            var latest = baseline
            // 列表的区间均值和区间末尾的即时样本可能同一时刻，优先显示即时值。
            for (key, reading) in readings where reading.time >= baseline {
                server[key] = reading.value
                latest = max(latest, reading.time)
            }
            if latest > baseline { server["last_updated"] = latest }
            return server
        }
    }

    private func latestReports(in object: Any) -> [String: LatestReport] {
        guard let path = spec.status.latestReportUpdates else { return [:] }
        let updates = ProbeJSONPath.values(path, in: object)
        guard !updates.isEmpty else { return [:] }
        // 只接收状态映射中的数值和线路读数，不让上报覆盖节点标识或历史抽样。
        var scales: [String: Double] = [:]
        for (name, field) in spec.status.fields where name != "id" && name != "sampledAt" {
            for path in field.paths where path.hasPrefix("$.") {
                scales[String(path.dropFirst(2))] = field.scale
            }
        }
        let latencyKeys = (spec.status.latencySlots ?? []).map { ("ping_\($0.id)", "loss_\($0.id)") }
        var reports: [String: LatestReport] = [:]
        for case let update as [String: Any] in updates {
            guard let id = ProbeJSONPath.string(update["serverId"]),
                  let samples = update["samples"] as? [Any] else { continue }
            for case let sample as [String: Any] in samples {
                reports[id, default: LatestReport()].merge(sample, scales: scales, latencyKeys: latencyKeys)
            }
        }
        return reports
    }

    private func latencies(for nodeID: String, in item: Any, tasks: [PingTask], config: [String: Any]) -> [ProbeLatency]? {
        if let slots = spec.status.latencySlots, let server = item as? [String: Any] {
            return slotLatencies(slots, server: server, config: config)
        }
        guard let path = spec.status.fields["ping"]?.paths.first else { return nil }
        var stats = ProbeJSONPath.first(path, in: item) as? [String: Any] ?? [:]
        var results: [ProbeLatency] = []
        func append(id: String, task: PingTask?) {
            let sample = stats.removeValue(forKey: id) as? [String: Any]
            guard let name = ProbeJSONPath.string(sample?["name"]) ?? task?.name else { return }
            let latest = ProbeJSONPath.number(sample?["latest"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let loss = ProbeJSONPath.number(sample?["loss"]).flatMap { (0...100).contains($0) ? $0 : nil }
            guard latest != nil || loss == 100 || task?.clients.contains(nodeID) == true else { return }
            // 全部失败时 Komari 返回 latest = -1、avg = 0，不能展示成 0 ms。
            let average = ProbeJSONPath.number(sample?["avg"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            results.append(ProbeLatency(
                id: id, name: name, type: task?.type, latest: loss == 100 ? nil : latest,
                average: loss == 100 ? nil : average, failurePercent: loss
            ))
        }
        for task in tasks where task.clients.contains(nodeID) || stats[task.id] != nil {
            append(id: task.id, task: task)
        }
        // 清单不可用或缓存尚未刷新时，状态里的新任务仍能独立展示。
        for id in stats.keys.sorted(by: { $0.compare($1, options: .numeric) == .orderedAscending }) {
            append(id: id, task: nil)
        }
        return results.isEmpty ? nil : results
    }

    /// 未配置的线路可能返回 false，缺数据时可能返回 null，只有明确全丢包才算超时。
    private static func slotReading(_ ping: Any?, loss: Any?) -> (latest: Double?, loss: Double?)? {
        let percent = ProbeJSONPath.number(loss).flatMap { (0...100).contains($0) ? $0 : nil }
        if ping is NSNull, percent == 100 { return (nil, 100) }
        guard let latest = ProbeJSONPath.number(ping), latest > 0 else { return nil }
        return (latest, percent == 100 ? nil : percent)
    }

    private func slotLatencies(_ slots: [ProbeAdapterSpec.LatencySlot], server: [String: Any],
                               config: [String: Any]) -> [ProbeLatency]? {
        func positive(_ value: Any?) -> Double? {
            guard let number = ProbeJSONPath.number(value), number.isFinite, number > 0 else { return nil }
            return number
        }
        let mode = ProbeJSONPath.string(server["ping_mode"])?.uppercased()
        let history = server["ping"] as? [[String: Any]] ?? []
        let readings = slots.compactMap { slot -> ProbeLatency? in
            guard let reading = Self.slotReading(server["ping_\(slot.id)"], loss: server["loss_\(slot.id)"]) else { return nil }
            let name = ProbeJSONPath.string(config[slot.nameKey])
                ?? NSLocalizedString(slot.fallback, tableName: "ProbeWidget", comment: "")
            // 只统计真实的成功采样，历史点不能代替本轮的结果。
            let samples = history.compactMap { positive($0[slot.id]) }
            let average = samples.isEmpty ? nil : samples.reduce(0, +) / Double(samples.count)
            return ProbeLatency(id: slot.id, name: name, type: mode == "TCP" || mode == "ICMP" ? mode : nil,
                                latest: reading.latest, average: average, failurePercent: reading.loss,
                                currentRound: reading.latest == nil ? .timeout : .success)
        }
        return readings.isEmpty ? nil : readings
    }

    /// 历史记录按时间升序返回。
    func history(from object: Any) throws -> [ProbeHistoryPoint] {
        guard let history = spec.history else { return [] }
        let items = ProbeJSONPath.values(history.items, in: object)
        guard !items.isEmpty || isEmptyCollection(history.items, in: object) else { throw ProbeFetchError.decoding }
        return items.compactMap { item -> ProbeHistoryPoint? in
            guard let date = date("time", history.fields, item) else { return nil }
            return ProbeHistoryPoint(date: date, metrics: metrics(history.fields, item))
        }
        .sorted { $0.date < $1.date }
    }

    // MARK: - 私有

    private static func validate(_ spec: ProbeAdapterSpec) throws {
        guard spec.specVersion == ProbeAdapterSpec.supportedSpecVersion else { throw ProbeAdapterSpecError.unsupportedSpecVersion(spec.specVersion) }
        for template in spec.requests.values {
            let path = template.path
            // 只允许相对路径，禁止协议、主机名和目录穿越，防止请求被引到别的域名。
            // 字符限定为字母数字和少量符号：既挡住注入，也避免 percentEncodedPath 遇到非法字符时崩溃。
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-_.{}"))
            guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains(".."),
                  path.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else {
                throw ProbeAdapterSpecError.unsafeRequestPath(path)
            }
        }
        var referenced = [spec.nodes.request, spec.status.request]
        referenced += spec.pingTasks.map { [$0.request] } ?? []
        referenced += spec.history.map { [$0.request] } ?? []
        referenced += spec.version.map { [$0.request] } ?? []
        referenced += (spec.preflight ?? []).map(\.request)
        for name in referenced where spec.requests[name] == nil {
            throw ProbeAdapterSpecError.missingRequest(name)
        }
        var paths = [spec.nodes.items, spec.status.items]
        if let path = spec.status.latestReportUpdates { paths.append(path) }
        paths += spec.pingTasks.map { [$0.path] } ?? []
        paths += spec.history.map { [$0.items] } ?? []
        paths += spec.version.map { [$0.path] } ?? []
        paths += (spec.preflight ?? []).map(\.path)
        paths += (spec.errors ?? []).compactMap(\.path)
        for mapping in [spec.nodes.fields, spec.status.fields, spec.history?.fields ?? [:]] {
            paths += mapping.values.flatMap(\.paths)
        }
        switch spec.status.online {
        case let .bool(path), let .freshness(path, _, _): paths.append(path)
        }
        for path in paths where ProbeJSONPath.parse(path) == nil {
            throw ProbeAdapterSpecError.invalidPath(path)
        }
    }

    private func matches(_ rule: ProbeAdapterSpec.ErrorRule, httpStatus: Int, body: String, object: Any?) -> Bool {
        if let status = rule.status, status != httpStatus { return false }
        if let text = rule.bodyContains, !body.localizedCaseInsensitiveContains(text) { return false }
        if let path = rule.path {
            guard let object, let expected = rule.equals, expected.matches(ProbeJSONPath.first(path, in: object)) else { return false }
        }
        return rule.status != nil || rule.bodyContains != nil || rule.path != nil
    }

    /// 条目为空时，区分“确实是空列表”和“路径对不上（格式变了）”。
    private func isEmptyCollection(_ itemsPath: String, in object: Any) -> Bool {
        guard let steps = ProbeJSONPath.parse(itemsPath), let last = steps.last,
              last == .allElements || last == .allValues else { return false }
        let parentPath = itemsPath.hasSuffix("[*]") ? String(itemsPath.dropLast(3)) : String(itemsPath.dropLast(2))
        let parent = parentPath == "$" ? object : ProbeJSONPath.first(parentPath, in: object)
        if let array = parent as? [Any] { return array.isEmpty }
        if let dict = parent as? [String: Any] { return dict.isEmpty }
        return false
    }

    private func substitute(_ text: String, nodeID: String?, hours: Int?) -> String {
        var result = text
        if let nodeID { result = result.replacingOccurrences(of: "{nodeID}", with: nodeID) }
        if let hours { result = result.replacingOccurrences(of: "{hours}", with: String(hours)) }
        return result
    }

    private func substituteBody(_ value: JSONValue, nodeID: String?, nodeIDs: [String], hours: Int?) -> Any {
        switch value {
        case let .string(text) where text == "{nodeIDs}":
            return nodeIDs
        case let .string(text) where text == "{hours}":
            return hours ?? 0
        case let .string(text):
            return substitute(text, nodeID: nodeID, hours: hours)
        case let .array(values):
            return values.map { substituteBody($0, nodeID: nodeID, nodeIDs: nodeIDs, hours: hours) }
        case let .object(values):
            return values.mapValues { substituteBody($0, nodeID: nodeID, nodeIDs: nodeIDs, hours: hours) }
        default:
            return value.foundationObject
        }
    }

    private func plan(_ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> ProbePlan? {
        let plan = ProbePlan(
            expiresAt: date("expiresAt", fields, item),
            price: number("price", fields, item),
            currency: string("currency", fields, item),
            cycle: ProbeBillingCycle(raw: string("billingCycle", fields, item)),
            trafficLimit: positiveInt("trafficLimit", fields, item),
            trafficMode: ProbeTrafficMode(raw: string("trafficMode", fields, item)),
            trafficResetDay: int("trafficResetDay", fields, item).flatMap { (1...31).contains($0) ? Int($0) : nil }
        )
        return plan.isEmpty ? nil : plan
    }

    /// 运行时间：直接给秒数，或者配置成时间格式时按“开机时间”换算（CF-Server-Monitor 只给 boot_time）。
    private func uptime(_ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any, now: Date) -> Int64? {
        guard let mapping = fields["uptime"] else { return nil }
        switch mapping.format {
        case .unixSeconds, .unixMillis, .iso8601:
            guard let boot = date("uptime", fields, item) else { return nil }
            let seconds = Int64(now.timeIntervalSince(boot))
            return seconds > 0 ? seconds : nil
        case .number, .string:
            return int("uptime", fields, item)
        }
    }

    private func metrics(_ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any, now: Date = Date()) -> ProbeMetrics {
        ProbeMetrics(
            cpuPercent: number("cpu", fields, item),
            memUsed: int("memUsed", fields, item),
            memTotal: positiveInt("memTotal", fields, item),
            diskUsed: int("diskUsed", fields, item),
            diskTotal: positiveInt("diskTotal", fields, item),
            swapUsed: int("swapUsed", fields, item),
            swapTotal: positiveInt("swapTotal", fields, item),
            netInRate: int("netIn", fields, item),
            netOutRate: int("netOut", fields, item),
            netTotalIn: int("netTotalIn", fields, item),
            netTotalOut: int("netTotalOut", fields, item),
            load1: number("load1", fields, item),
            load5: number("load5", fields, item),
            load15: number("load15", fields, item),
            uptime: uptime(fields, item, now: now),
            processCount: int("processCount", fields, item).map { Int($0) },
            connectionCount: int("connectionCount", fields, item).map { Int($0) },
            trafficIn: int("trafficIn", fields, item),
            trafficOut: int("trafficOut", fields, item)
        )
    }

    private func number(_ key: String, _ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> Double? {
        guard let mapping = fields[key] else { return nil }
        let values = mapping.paths.compactMap { ProbeJSONPath.number(ProbeJSONPath.first($0, in: item)) }
        // 求和字段要求所有路径都有值，避免只拿到一部分时显示偏小的数字。
        guard values.count == mapping.paths.count, !values.isEmpty else { return nil }
        return values.reduce(0, +) * mapping.scale
    }

    private func int(_ key: String, _ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> Int64? {
        number(key, fields, item).flatMap { Int64(exactly: $0.rounded()) }
    }

    /// 总量为 0 表示未提供（例如没有 swap），按缺失处理，避免算出除零百分比。
    private func positiveInt(_ key: String, _ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> Int64? {
        int(key, fields, item).flatMap { $0 > 0 ? $0 : nil }
    }

    private func string(_ key: String, _ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> String? {
        guard let mapping = fields[key], let path = mapping.paths.first else { return nil }
        return ProbeJSONPath.string(ProbeJSONPath.first(path, in: item))
    }

    private func date(_ key: String, _ fields: [String: ProbeAdapterSpec.FieldMapping], _ item: Any) -> Date? {
        guard let mapping = fields[key], let path = mapping.paths.first else { return nil }
        return ProbeJSONPath.date(ProbeJSONPath.first(path, in: item), format: mapping.format)
    }
}
