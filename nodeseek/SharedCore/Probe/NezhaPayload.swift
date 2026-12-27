import Foundation

/// 将公开状态流与令牌接口归一成同一组节点。仅提取展示字段，不持久化原始响应。
nonisolated enum NezhaPayload {
    typealias Object = [String: Any]

    static func servers(_ object: Any) throws -> Object {
        guard let root = object as? Object else { throw ProbeFetchError.decoding }
        let rows: [Object]
        var result: Object = [:]
        if root["success"] != nil {
            let data = try payload(root)
            guard let list = data as? [Object] else { throw ProbeFetchError.decoding }
            rows = list
        } else {
            guard let now = ProbeJSONPath.number(root["now"]), now >= 1_000_000_000_000, now < 253402300800000,
                  let list = (root["servers"] ?? []) as? [Object],
                  root["servers"] != nil || ProbeJSONPath.number(root["online"]) != nil else { throw ProbeFetchError.decoding }
            rows = list
            result["now"] = now
        }
        var seen = Set<String>()
        var servers: [Object] = []
        for (index, row) in rows.enumerated() {
            guard let id = ProbeJSONPath.string(row["id"]), let numeric = UInt64(id), numeric > 0,
                  seen.insert(id).inserted else { throw ProbeFetchError.decoding }
            var server = row
            server["order"] = index
            server["country_code"] = row["country_code"] ?? (row["geoip"] as? Object)?["country_code"]
            if let stamp = row["last_active"] as? String, stamp.hasPrefix("0001-") {
                server["last_active"] = nil
            }
            if var state = row["state"] as? Object {
                for key in ["cpu", "mem_used", "disk_used", "net_in_speed", "net_out_speed", "net_in_transfer",
                            "net_out_transfer", "tcp_conn_count", "udp_conn_count", "process_count", "load_1", "load_5", "load_15"]
                    where state[key] == nil {
                    state[key] = 0
                }
                server["state"] = state
            }
            servers.append(server)
        }
        result["servers"] = servers
        return result
    }

    static func payload(_ root: Object) throws -> Any {
        guard root["success"] as? Bool == true else {
            let error = root["error"] as? String ?? ""
            if error.hasPrefix("ApiErrorUnauthorized") { throw ProbeFetchError.unauthorized }
            if error.hasPrefix("ApiErrorForbidden") { throw ProbeFetchError.forbidden }
            throw ProbeFetchError.decoding
        }
        return root["data"] ?? NSNull()
    }

    static func intervals(_ payload: Any, nodeID: String, generation: UUID, now: Date) throws -> [ProbeLatency] {
        guard let rows = payload as? [Object] else { throw ProbeFetchError.decoding }
        var seen = Set<String>()
        return rows.compactMap { row -> ProbeLatency? in
            guard ProbeJSONPath.string(row["server_id"]) == nodeID,
                  let id = ProbeJSONPath.string(row["monitor_id"]), UInt64(id) != nil,
                  let name = ProbeJSONPath.string(row["monitor_name"]), seen.insert(id).inserted else { return nil }
            let timestamps = row["created_at"] as? [Any] ?? []
            let delays = row["avg_delay"] as? [Any] ?? []
            var values: [Date: Double] = [:]
            // 缺测不等于失败。相同时间桶以后出现的有效样本为准。
            for (stamp, raw) in zip(timestamps, delays) {
                guard let date = recent(stamp, now), let delay = ProbeJSONPath.number(raw),
                      delay > 0, delay <= 86_400_000 else { continue }
                values[date] = delay
            }
            let mean = values.isEmpty ? nil : values.values.reduce(0, +) / Double(values.count)
            return ProbeLatency(id: generation.uuidString + "-" + id, name: name, type: nil,
                                latest: values.max { $0.key < $1.key }?.value, average: mean,
                                failurePercent: nil, isInterval: true)
        }
    }

    static func cpu(_ payload: Any, nodeID: String, now: Date) throws -> [ProbeHistoryPoint] {
        guard let object = payload as? Object, ProbeJSONPath.string(object["server_id"]) == nodeID,
              object["metric"] as? String == "cpu" else { throw ProbeFetchError.decoding }
        var values: [Date: Double] = [:]
        for point in object["data_points"] as? [Object] ?? [] {
            guard let date = recent(point["ts"], now),
                  let value = ProbeJSONPath.number(point["value"]), value >= 0 else { continue }
            values[date] = value
        }
        return values.sorted { $0.key < $1.key }.map { ProbeHistoryPoint(date: $0.key, metrics: ProbeMetrics(cpuPercent: $0.value)) }
    }

    private static func recent(_ stamp: Any?, _ now: Date) -> Date? {
        guard let date = ProbeJSONPath.date(stamp, format: .unixMillis),
              (0...86400).contains(now.timeIntervalSince(date)) else { return nil }
        return date
    }
}

nonisolated struct NezhaCatalog: Codable, Equatable, Sendable {
    var tasks: [ProbeLatency]
    var coverage: [String: Set<String>] = [:]
    var fetchedAt: Date

    init(tasks: [ProbeLatency], fetchedAt: Date) {
        self.tasks = tasks
        self.fetchedAt = fetchedAt
    }

    init(payload: Any, generation: UUID, now: Date) throws {
        guard let object = payload as? NezhaPayload.Object else { throw ProbeFetchError.decoding }
        guard let services = (object["services"] ?? [:]) as? [String: NezhaPayload.Object] else {
            throw ProbeFetchError.decoding
        }
        tasks = services.sorted { lhs, rhs in
            let a = ProbeJSONPath.number(lhs.value["display_index"]) ?? 0
            let b = ProbeJSONPath.number(rhs.value["display_index"]) ?? 0
            return a == b ? (UInt64(lhs.key) ?? .max) < (UInt64(rhs.key) ?? .max) : a > b
        }.compactMap { id, row in
            guard UInt64(id) != nil, let name = ProbeJSONPath.string(row["service_name"]) else { return nil }
            return ProbeLatency(id: generation.uuidString + "-" + id, name: name, type: nil,
                                latest: nil, average: nil, failurePercent: nil, isInterval: true)
        }
        fetchedAt = now
    }

    mutating func confirm(_ samples: [ProbeLatency], for node: String) {
        coverage[node] = Set(samples.map(\.id))
        for sample in samples where !tasks.contains(where: { $0.id == sample.id }) {
            let candidate = ProbeLatency(id: sample.id, name: sample.name, type: nil,
                                  latest: nil, average: nil, failurePercent: nil, isInterval: true)
            tasks.append(candidate)
        }
    }
}
