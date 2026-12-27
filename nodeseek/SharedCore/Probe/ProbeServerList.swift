import Foundation

/// 一次成功拉取的结果，同时作为离线缓存保存。
nonisolated struct ProbeSnapshot: Codable, Equatable, Sendable {
    var nodes: [ProbeNode]
    var statuses: [String: ProbeStatus]
    var fetchedAt: Date
    var configurationID: UUID?
    var requestedAt: Date?
    var nezhaCatalog: NezhaCatalog?
    /// nil 表示未取得清单，只有明确的空数组才清除旧清单。
    var pingTasks: [ProbeAdapterEngine.PingTask]? = nil

    /// 面板展示可见节点的最近采样。缓存的复用和过期仍按请求成功时间判断。
    func updatedAt(in entries: [ProbeListEntry]) -> Date {
        entries.compactMap { $0.server.status?.sampledAt }.max() ?? fetchedAt
    }

    /// 小组件只刷新状态。沿用上次的任务归属、类型和顺序，不沿用旧读数。
    mutating func inheritPingTasks(_ tasks: [ProbeAdapterEngine.PingTask]) {
        pingTasks = tasks
        guard !tasks.isEmpty else { return }
        for id in statuses.keys {
            let samples = statuses[id]?.latencies ?? []
            let byID = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
            var readings = tasks.compactMap { task -> ProbeLatency? in
                guard task.clients.contains(id) || byID[task.id] != nil else { return nil }
                return task.latency(sample: byID[task.id])
            }
            let known = Set(readings.map(\.id))
            readings += samples.filter { !known.contains($0.id) }
            statuses[id]?.latencies = readings.isEmpty ? nil : readings
        }
    }
}

/// 列表里的一台服务器，带上所属探针和显示名称。
nonisolated struct ProbeListEntry: Equatable, Sendable {
    let instanceID: UUID
    let instanceName: String
    var server: ProbeServer
    let displayName: String
    /// 数据来自缓存且已过期，或最近一次请求失败。
    let isStale: Bool
    /// 在面板（含用户拖动排序）中的位置，用于“面板顺序”排序。
    let panelIndex: Int
    var fetchedAt: Date? = nil
    /// 哪吒由客户端按时间推断在线状态，过期后只能展示历史读数。
    var isSampleOnly = false
    var countedAvailability: ProbeAvailability { isSampleOnly ? .unknown : server.availability }

    var updatedAt: Date? { server.status?.sampledAt ?? fetchedAt }

    var id: String { "\(instanceID.uuidString)/\(server.node.id)" }

    var alertPercent: Double? {
        guard !isStale, server.availability == .online, let metrics = server.status?.metrics else { return nil }
        return [metrics.cpuPercent, metrics.memPercent, metrics.diskPercent].compactMap { $0 }.max()
    }

    var isAlerting: Bool { (alertPercent ?? 0) >= ProbeUsageLevel.warningThreshold }
}

/// 探针卡片和桌面小组件共用。每项只统计实际拿到该指标的在线节点。
nonisolated struct ProbeResourceAverages {
    let cpu: Double?
    let memory: Double?
    let disk: Double?

    init(entries: [ProbeListEntry]) {
        let live = entries.filter { !$0.isStale && $0.server.availability == .online }
            .compactMap { $0.server.status?.metrics }
        func average(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        cpu = average(live.compactMap(\.cpuPercent))
        memory = average(live.compactMap(\.memPercent))
        disk = average(live.compactMap(\.diskPercent))
    }
}

nonisolated enum ProbeResourceSpotlight {
    case offline(ProbeListEntry, count: Int)
    case busiest(ProbeListEntry, metric: String, percent: Double)

    static func pick(from entries: [ProbeListEntry]) -> Self? {
        let offline = entries.filter { !$0.isStale && $0.server.availability == .offline }
        // 多台离线时优先显示最近上报过的那台。
        if let latest = offline.max(by: { ($0.server.status?.sampledAt ?? .distantPast) < ($1.server.status?.sampledAt ?? .distantPast) }) {
            return .offline(latest, count: offline.count)
        }
        var best: (entry: ProbeListEntry, metric: String, percent: Double)?
        for entry in entries where !entry.isStale && entry.server.availability == .online {
            guard let metrics = entry.server.status?.metrics else { continue }
            // 指标名是原文键，由 App 和小组件各自翻译
            let values = [("CPU", metrics.cpuPercent), ("内存", metrics.memPercent), ("硬盘", metrics.diskPercent)]
            for case let (name, value?) in values where value > (best?.percent ?? -1) {
                best = (entry, name, value)
            }
        }
        guard let best else { return nil }
        return .busiest(best.entry, metric: best.metric, percent: best.percent)
    }
}

nonisolated enum ProbeUsageLevel: Equatable, Sendable {
    case normal, warning, critical

    static let warningThreshold = 70.0
    static let criticalThreshold = 90.0

    init(percent: Double?) {
        guard let percent else { self = .normal; return }
        self = percent >= Self.criticalThreshold ? .critical : percent >= Self.warningThreshold ? .warning : .normal
    }
}

nonisolated enum ProbeListFilter: String, CaseIterable, Sendable {
    case all, offline, alert

    var title: String {
        switch self {
        case .all: return AppL10n.text("全部")
        case .offline: return AppL10n.text("离线")
        case .alert: return AppL10n.text("告警")
        }
    }
}

nonisolated enum ProbeListSort: String, CaseIterable, Sendable {
    case problemsFirst, expiry, cpu, memory, network, name

    var title: String {
        switch self {
        case .problemsFirst: return AppL10n.text("异常优先")
        case .expiry: return AppL10n.text("到期时间从近到远")
        case .cpu: return AppL10n.text("CPU 从高到低")
        case .memory: return AppL10n.text("内存从高到低")
        case .network: return AppL10n.text("网速从高到低")
        case .name: return AppL10n.text("名称")
        }
    }
}

nonisolated struct ProbeListSection: Equatable, Sendable {
    let id: String
    let title: String
    let entries: [ProbeListEntry]

    var onlineCount: Int { entries.filter { $0.countedAvailability == .online }.count }
    var offlineCount: Int { entries.filter { $0.countedAvailability == .offline }.count }
    var alertCount: Int { entries.filter(\.isAlerting).count }
}

nonisolated struct ProbeListSummary: Equatable, Sendable {
    var total = 0
    var online = 0
    var isSampleOnly = false
    var offline = 0
    var alerts = 0
    var netInRate: Int64 = 0
    var netOutRate: Int64 = 0

    init(entries: [ProbeListEntry]) {
        total = entries.count
        isSampleOnly = !entries.isEmpty && entries.allSatisfy(\.isSampleOnly)
        for entry in entries {
            switch entry.countedAvailability {
            case .online:
                online += 1
                // 过期数据不计入实时网速。
                if !entry.isStale, let metrics = entry.server.status?.metrics {
                    netInRate += metrics.netInRate ?? 0
                    netOutRate += metrics.netOutRate ?? 0
                }
            case .offline: offline += 1
            case .unknown: break
            }
            if entry.isAlerting { alerts += 1 }
        }
    }
}

nonisolated enum ProbeServerList {
    /// 超过这个数量默认使用紧凑列表。
    static let compactThreshold = 8

    /// 按筛选、搜索、排序和分组整理列表。筛选或搜索时不分组，直接给出一个结果分组。
    static func arrange(
        _ entries: [ProbeListEntry],
        filter: ProbeListFilter,
        sort: ProbeListSort,
        query: String
    ) -> [ProbeListSection] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var matched = entries.filter { entry in
            switch filter {
            case .all: return true
            case .offline: return entry.countedAvailability == .offline
            case .alert: return entry.isAlerting
            }
        }
        if !keyword.isEmpty {
            matched = matched.filter { entry in
                [entry.displayName, entry.server.node.name, entry.server.node.region, entry.server.node.group, entry.instanceName]
                    .compactMap { $0 }
                    .contains { $0.localizedCaseInsensitiveContains(keyword) }
            }
        }
        let sorted = matched.sorted { lhs, rhs in
            if sort == .name {
                let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
                if order != .orderedSame { return order == .orderedAscending }
            }
            let left = sortKey(lhs, sort), right = sortKey(rhs, sort)
            if left != right { return left.lexicographicallyPrecedes(right) }
            if lhs.instanceName != rhs.instanceName { return lhs.instanceName < rhs.instanceName }
            return lhs.panelIndex < rhs.panelIndex
        }
        if filter != .all || !keyword.isEmpty {
            let title = keyword.isEmpty ? filter.title : AppL10n.text("搜索结果")
            return sorted.isEmpty ? [] : [ProbeListSection(id: "result", title: title, entries: sorted)]
        }
        // 先按探针，再按面板里的分组；分组顺序取组内第一台服务器的位置，保证异常组排在前面。
        var order: [String] = []
        var buckets: [String: (title: String, entries: [ProbeListEntry])] = [:]
        let multipleInstances = Set(entries.map(\.instanceID)).count > 1
        for entry in sorted {
            let group = entry.server.node.group
            let key = "\(entry.instanceID.uuidString)/\(group ?? "")"
            let title: String
            if let group {
                title = multipleInstances ? "\(group) · \(entry.instanceName)" : group
            } else {
                title = entry.instanceName
            }
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = (title, [])
            }
            buckets[key]?.entries.append(entry)
        }
        return order.compactMap { key in buckets[key].map { ProbeListSection(id: key, title: $0.title, entries: $0.entries) } }
    }

    /// 元组越小越靠前。
    private static func sortKey(_ entry: ProbeListEntry, _ sort: ProbeListSort) -> [Double] {
        let metrics = entry.isStale ? nil : entry.server.status?.metrics
        let panel = Double(entry.panelIndex)
        switch sort {
        case .problemsFirst:
            let rank: Double
            switch entry.countedAvailability {
            case .offline: rank = 0
            case .online: rank = entry.isAlerting ? 1 : 3
            case .unknown: rank = 2
            }
            // 告警组内用量高的在前。
            return [rank, rank == 1 ? -(entry.alertPercent ?? 0) : 0]
        case .expiry:
            // 已过期的日期最早，自然排最前；长期有效的日期很远，排在后面；没填到期日的排最后。
            guard let expiresAt = entry.server.node.plan?.expiresAt else { return [1, 0] }
            return [0, expiresAt.timeIntervalSince1970]
        case .cpu: return [-(metrics?.cpuPercent ?? -1)]
        case .memory: return [-(metrics?.memPercent ?? -1)]
        case .network: return [-Double((metrics?.netInRate ?? -1) + (metrics?.netOutRate ?? 0))]
        case .name: return [panel]
        }
    }
}

/// 数字格式化，App 与小组件保持一致。
nonisolated enum ProbeFormat {
    static func percent(_ value: Double?, decimals: Int = 1) -> String {
        guard let value else { return "—" }
        return String(format: "%.\(decimals)f", min(max(value, 0), 100))
    }

    /// 速率：312K、1.3M。单位 B/s。
    static func rate(_ bytesPerSecond: Int64?) -> String {
        guard let value = bytesPerSecond else { return "—" }
        return compactBytes(value)
    }

    /// 容量：412M、3.83G、354G。
    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return compactBytes(value)
    }

    private static func compactBytes(_ value: Int64) -> String {
        let units = ["B", "K", "M", "G", "T", "P"]
        var number = Double(max(value, 0))
        var index = 0
        while number >= 1000, index < units.count - 1 {
            number /= 1024
            index += 1
        }
        if index == 0 { return "\(Int(number))B" }
        let text = number >= 100 ? String(format: "%.0f", number) : number >= 10 ? String(format: "%.1f", number) : String(format: "%.2f", number)
        return text + units[index]
    }

    /// 运行时间：65D 18H、3H 12M。
    static func uptime(_ seconds: Int64?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        let days = seconds / 86_400, hours = seconds % 86_400 / 3600, minutes = seconds % 3600 / 60
        if days > 0 { return "\(days)D \(hours)H" }
        if hours > 0 { return "\(hours)H \(minutes)M" }
        return "\(minutes)M"
    }

    /// 相对时间：刚刚、3 分钟前、2 小时前、3 天前。
    static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return AppL10n.text("刚刚") }
        if seconds < 3600 { return AppL10n.format("%@ 分钟前", Int(seconds / 60)) }
        if seconds < 86_400 { return AppL10n.format("%@ 小时前", Int(seconds / 3600)) }
        return AppL10n.format("%@ 天前", Int(seconds / 86_400))
    }
}
