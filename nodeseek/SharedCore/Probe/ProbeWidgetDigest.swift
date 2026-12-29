import Foundation

extension ProbeServer {
    /// 先按用户拖动的顺序，没排过的节点按面板顺序接在后面；隐藏的节点不显示。App 和小组件共用。
    nonisolated static func ordered(snapshot: ProbeSnapshot, instance: ProbeInstance) -> [ProbeServer] {
        let servers = merge(nodes: snapshot.nodes, statuses: snapshot.statuses)
            .filter { !instance.hiddenNodeIDs.contains($0.node.id) }
        let position = Dictionary(instance.nodeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return servers.enumerated().sorted { lhs, rhs in
            let left = position[lhs.element.node.id] ?? Int.max, right = position[rhs.element.node.id] ?? Int.max
            return left != right ? left < right : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

extension ProbeListEntry {
    /// 一个探针快照展开成列表条目。
    nonisolated static func entries(instance: ProbeInstance, snapshot: ProbeSnapshot, isStale: Bool) -> [ProbeListEntry] {
        ProbeServer.ordered(snapshot: snapshot, instance: instance).enumerated().map { index, server in
            ProbeListEntry(
                instanceID: instance.id,
                instanceName: instance.name,
                server: server,
                displayName: instance.aliases[server.node.id] ?? server.node.name,
                isStale: isStale,
                panelIndex: index,
                fetchedAt: snapshot.fetchedAt,
                isSampleOnly: isStale && instance.adapterID == "nezha"
            )
        }
    }

    /// 地区对应的国旗，认不出时为空。
    nonisolated var flag: String? {
        ProbeGeo.countryCode(from: server.node.region).map(ProbeGeo.flag(for:))
    }

    /// 单台卡片可以回看上次在线时的读数，离线快照中的占位零值不能当成负载。
    nonisolated var showsWidgetMetrics: Bool {
        guard server.availability == .online, let metrics = server.status?.metrics else { return false }
        return metrics.cpuPercent != nil || metrics.memPercent != nil || metrics.diskPercent != nil
    }

    /// 单台的选择绑定到节点，切换节点后不沿用同名任务。
    nonisolated func widgetLatency(selectionID: String?) -> ProbeLatency? {
        guard let selectionID, !isStale, server.availability == .online else { return nil }
        return server.status?.latencies?.first {
            ProbeWidgetTask.id(instanceID: instanceID, taskID: $0.id, nodeID: server.node.id) == selectionID
        }
    }
}

/// 任务 ID 仅在面板内唯一。长条按面板去重，单台再绑定节点。
nonisolated struct ProbeWidgetTask: Identifiable, Sendable {
    let instanceID: UUID
    let taskID: String
    let nodeID: String?
    let name: String
    let type: String?
    let instanceName: String
    var id: String { Self.id(instanceID: instanceID, taskID: taskID, nodeID: nodeID) }

    static func id(instanceID: UUID, taskID: String, nodeID: String?) -> String {
        // Komari 的任务编号和 CF 的线路字段都不含斜杠，节点 ID 可含斜杠。
        "\(instanceID.uuidString)/\(taskID)" + (nodeID.map { "/\($0)" } ?? "")
    }

    static func options(in entries: [ProbeListEntry], perServer: Bool,
                        catalog: [ProbeAdapterEngine.PingTask]? = nil, nezha: NezhaCatalog? = nil) -> [Self] {
        var results: [Self] = []
        var positions: [String: Int] = [:]
        for entry in entries {
            // 面板重启后可能暂时缺少整个节点的状态，已分配的任务仍可选。
            let candidates = nezha?.tasks.filter { task in
                !perServer || (nezha?.coverage[entry.server.node.id]?.contains(task.id) ?? true)
            }
            let tasks = candidates ?? entry.server.status?.latencies ?? catalog?.compactMap {
                $0.clients.contains(entry.server.node.id) ? $0.latency(sample: nil) : nil
            } ?? []
            for task in tasks {
                // CF 的探测协议由各节点决定，同一线路在不同服务器上可能不同。
                let type = perServer || task.currentRound == nil ? task.type : nil
                let option = Self(instanceID: entry.instanceID, taskID: task.id,
                                  nodeID: perServer ? entry.server.node.id : nil,
                                  name: task.name, type: type, instanceName: entry.instanceName)
                if let index = positions[option.id] {
                    // 其他节点还在等采样时，优先采用已有读数的任务名。
                    if task.hasReading { results[index] = option }
                } else {
                    positions[option.id] = results.count
                    results.append(option)
                }
            }
        }
        guard let catalog, !catalog.isEmpty else { return results }
        let order = Dictionary(uniqueKeysWithValues: catalog.enumerated().map { ($1.id, $0) })
        return results.sorted { (order[$0.taskID] ?? .max) < (order[$1.taskID] ?? .max) }
    }
}

/// 小组件点按后打开 App 的链接：nsconnect://probe 进列表，带 instance 和 node 时进这台服务器的详情。
nonisolated struct ProbeWidgetLink: Equatable, Sendable {
    static let scheme = "nsconnect"
    static let host = "probe"

    var instanceID: UUID?
    var nodeID: String?

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        if let instanceID, let nodeID {
            components.queryItems = [
                URLQueryItem(name: "instance", value: instanceID.uuidString),
                URLQueryItem(name: "node", value: nodeID),
            ]
        }
        return components.url ?? URL(string: "\(Self.scheme)://\(Self.host)")!
    }

    init(instanceID: UUID? = nil, nodeID: String? = nil) {
        self.instanceID = instanceID
        self.nodeID = nodeID
    }

    /// 列表条目 id（“探针 UUID/节点 ID”）拆开；节点 ID 本身可能带斜杠，只按第一个斜杠拆。
    init?(entryID: String) {
        guard let slash = entryID.firstIndex(of: "/"),
              let instance = UUID(uuidString: String(entryID[..<slash])) else { return nil }
        let node = String(entryID[entryID.index(after: slash)...])
        guard !node.isEmpty else { return nil }
        self.init(instanceID: instance, nodeID: node)
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let instance = items.first { $0.name == "instance" }?.value.flatMap(UUID.init(uuidString:))
        let node = items.first { $0.name == "node" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        // 两个参数要么都有，要么都没有，缺一个就只进列表。
        if let instance, let node {
            self.init(instanceID: instance, nodeID: node)
        } else {
            self.init()
        }
    }
}

/// 小组件要显示的内容：在线数、需要关注的服务器、最近到期。只做整理，不碰网络和存储，方便单测。
nonisolated struct ProbeWidgetDigest: Equatable, Sendable {
    nonisolated struct Item: Equatable, Sendable, Identifiable {
        enum Kind: Int, Equatable, Sendable {
            case offline, alert, expiry, traffic
        }

        let entryID: String
        let instanceID: UUID
        let nodeID: String
        let name: String
        let flag: String?
        let kind: Kind
        /// 右侧的状态文字：“离线 2 小时”“内存 93%”“3 天后到期”“流量 92%”“CPU 4.1%”。
        let value: String
        var compactValue: String?
        var id: String { entryID }
    }

    /// 关注列表里的告警只算 ≥90%，比 App 列表的 70% 更严，小组件只提真正要处理的事。
    static let alertThreshold = ProbeUsageLevel.criticalThreshold
    static let expiryWarningDays = 7
    static let trafficThreshold = 90.0

    var total = 0
    var online = 0
    var offline = 0
    var alerts = 0
    /// 关注列表，已按 离线 → 告警 → 到期 → 流量 排好，一台服务器只出现一次。
    var attention: [Item] = []
    /// 最近一台有到期日的服务器（不含长期有效）。
    var nearestExpiry: Item?
    var nearestExpiryLevel: ProbePlanSummary.Level = .normal

    init(entries: [ProbeListEntry], now: Date = Date(), calendar: Calendar = .current) {
        total = entries.count
        var expiryCandidates: [(entry: ProbeListEntry, days: Int, summary: ProbePlanSummary)] = []
        for entry in entries {
            let summary = ProbePlanSummary(plan: entry.server.node.plan, metrics: entry.server.status?.metrics, now: now, calendar: calendar)
            if let plan = entry.server.node.plan, !plan.isLongTerm(now: now),
               let days = plan.daysLeft(now: now, calendar: calendar), let summary {
                expiryCandidates.append((entry, days, summary))
            }
            if let item = Self.attentionItem(entry, summary: summary, now: now) {
                attention.append(item)
            }
            guard !entry.isStale else { continue }
            switch entry.server.availability {
            case .online:
                online += 1
                if (entry.alertPercent ?? 0) >= Self.alertThreshold { alerts += 1 }
            case .offline:
                offline += 1
            case .unknown:
                break
            }
        }
        // 同类按面板顺序；到期按剩余天数，最急的在前。
        let daysLeft = Dictionary(expiryCandidates.map { ($0.entry.id, $0.days) }, uniquingKeysWith: { first, _ in first })
        func rank(_ item: Item, _ offset: Int) -> (Int, Int, Int) {
            (item.kind.rawValue, item.kind == .expiry ? daysLeft[item.entryID] ?? .max : 0, offset)
        }
        attention = attention.enumerated()
            .sorted { rank($0.element, $0.offset) < rank($1.element, $1.offset) }
            .map(\.element)

        if let nearest = expiryCandidates.min(by: { $0.days < $1.days }) {
            nearestExpiry = Self.item(nearest.entry, kind: .expiry, value: nearest.summary.expiry ?? "")
            nearestExpiryLevel = nearest.summary.expiryLevel
        }
    }

    private static func attentionItem(_ entry: ProbeListEntry, summary: ProbePlanSummary?, now: Date) -> Item? {
        // 缓存数据不判断离线和负载，免得把过时的状态当成问题；到期和流量与刷新无关，照常提示。
        if !entry.isStale {
            if entry.server.availability == .offline {
                let since = entry.server.status?.sampledAt
                var result = item(entry, kind: .offline, value: offlineText(since: since, now: now))
                result.compactValue = offlineText(since: since, now: now, compact: true)
                return result
            }
            if entry.server.availability == .online, let metrics = entry.server.status?.metrics {
                let candidates: [(String, Double?)] = [("CPU", metrics.cpuPercent), (NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""), metrics.memPercent), (NSLocalizedString("硬盘", tableName: "ProbeWidget", comment: ""), metrics.diskPercent)]
                if let worst = candidates.compactMap({ name, value in value.map { (name, $0) } }).max(by: { $0.1 < $1.1 }),
                   worst.1 >= alertThreshold {
                    return item(entry, kind: .alert, value: "\(worst.0) \(ProbeFormat.percent(worst.1, decimals: 0))%")
                }
            }
        }
        if let summary, let expiry = summary.expiry, summary.expiryLevel != .normal {
            return item(entry, kind: .expiry, value: expiry)
        }
        if let traffic = summary?.traffic, traffic.isOver || traffic.percent >= trafficThreshold {
            let value = traffic.isOver
                ? String(format: NSLocalizedString("流量超出 %@", tableName: "ProbeWidget", comment: ""), ProbeFormat.bytes(traffic.used - traffic.limit))
                : String(format: NSLocalizedString("流量 %@%%", tableName: "ProbeWidget", comment: ""), ProbeFormat.percent(traffic.percent, decimals: 0))
            return item(entry, kind: .traffic, value: value)
        }
        return nil
    }

    private static func item(_ entry: ProbeListEntry, kind: Item.Kind, value: String) -> Item {
        Item(entryID: entry.id, instanceID: entry.instanceID, nodeID: entry.server.node.id,
             name: entry.displayName, flag: entry.flag, kind: kind, value: value)
    }

    /// “离线 2 小时”；不知道从什么时候开始离线时只写“离线”。
    static func offlineText(since: Date?, now: Date, compact: Bool = false) -> String {
        guard let since else { return NSLocalizedString("离线", tableName: "ProbeWidget", comment: "") }
        let seconds = max(0, now.timeIntervalSince(since))
        let key: String
        let count: Int
        if seconds < 3600 {
            key = compact ? "离线 %ldm" : "离线 %ld 分钟"
            count = max(1, Int(seconds / 60))
        } else if seconds < 86_400 {
            key = compact ? "离线 %ldh" : "离线 %ld 小时"
            count = Int(seconds / 3600)
        } else {
            key = compact ? "离线 %ldd" : "离线 %ld 天"
            count = Int(seconds / 86_400)
        }
        return String(format: NSLocalizedString(key, tableName: "ProbeWidget", comment: ""), count)
    }
}

/// 小号总览只留一行：先提示需要处理的服务器，正常时按地区汇总。
nonisolated enum ProbeOverviewFooter: Equatable {
    struct Region: Equatable, Identifiable {
        let code: String?
        let count: Int
        var id: String? { code }
    }

    case issue(ProbeWidgetDigest.Item)
    case expiry(ProbeWidgetDigest.Item)
    case regions([Region])
    case none

    init(entries: [ProbeListEntry], digest: ProbeWidgetDigest, hasIncompleteStatus: Bool) {
        if let first = digest.attention.first, first.kind == .offline || first.kind == .alert {
            self = .issue(first)
            return
        }
        if let expiry = digest.nearestExpiry, digest.nearestExpiryLevel != .normal {
            self = .expiry(expiry)
            return
        }
        self = digest.nearestExpiry.map(Self.expiry) ?? .none
        guard !hasIncompleteStatus, digest.online == digest.total else { return }

        // 相同数量按面板顺序，无法识别的地区合并到最后，不从服务器名称猜位置。
        let groups = Dictionary(grouping: entries.enumerated()) {
            ProbeGeo.countryCode(from: $0.element.server.node.region)
        }
        var regions = groups.compactMap { code, servers -> (region: Region, first: Int)? in
            guard let code, let first = servers.first else { return nil }
            return (Region(code: code, count: servers.count), first.offset)
        }.sorted {
            $0.region.count == $1.region.count ? $0.first < $1.first : $0.region.count > $1.region.count
        }.map(\.region)
        guard !regions.isEmpty else { return }
        if let unknown = groups[nil] {
            regions.append(Region(code: nil, count: unknown.count))
        }
        self = .regions(regions)
    }
}

/// 中号小组件的负载列表：每行一台服务器的 CPU 和内存。放不下时最后一行汇总其余服务器。
/// 汇总取每项指标的最大值而不是平均值：平均值会把个别偏高的机器抹平，上限才能说明“其余都没事”。
nonisolated struct ProbeLoadBoard: Equatable, Sendable {
    nonisolated struct Row: Equatable, Sendable, Identifiable {
        enum Badge: Equatable, Sendable {
            /// 剩余天数，0 为今天到期，负数为已过期。
            case expiry(days: Int)
            case traffic(percent: Double, isOver: Bool)
            /// 行里只画 CPU 和内存，硬盘告警靠角标说明。
            case disk(percent: Double)
        }

        let entryID: String
        let instanceID: UUID
        let nodeID: String
        let name: String
        let flag: String?
        /// 缓存过期时为空，界面显示“—”，不把旧数字当成现状。
        let cpu: Double?
        let memory: Double?
        let latency: ProbeLatency?
        /// 离线时的文字，有值时不显示负载。
        let offline: String?
        let badge: Badge?
        var id: String { entryID }
    }

    nonisolated struct Rest: Equatable, Sendable {
        /// 没有列出的在线服务器台数。
        let count: Int
        let cpuMax: Double?
        let memoryMax: Double?
        /// 没有列出、但需要关注的台数。大于 0 时只提示数量，不再给上限。
        let attention: Int
    }

    var rows: [Row] = []
    var rest: Rest?
    var latencyName: String?

    /// 列表里至少有一项 CPU 或内存读数。全是离线或缓存时为 false，界面不显示图例。
    var hasMetrics: Bool {
        rows.contains { $0.cpu != nil || $0.memory != nil }
            || (rest.map { $0.attention == 0 && ($0.cpuMax != nil || $0.memoryMax != nil) } ?? false)
    }

    /// 有异常时按关注列表的顺序排在前面，其余按 CPU 从高到低。
    /// 不按 CPU 和内存取较高值排：内存长期偏高的机器会一直占着前几行；内存真到 90% 会进关注列表。
    init(entries: [ProbeListEntry], digest: ProbeWidgetDigest, selectionID: String? = nil,
         now: Date = Date(), calendar: Calendar = .current, maxRows: Int = 4) {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let attention = digest.attention.compactMap { item in byID[item.entryID].map { (entry: $0, item: item) } }
        let attentionIDs = Set(attention.map(\.entry.id))
        let quiet = entries.enumerated()
            .filter { !$0.element.isStale && $0.element.server.availability == .online && !attentionIDs.contains($0.element.id) }
            .sorted { lhs, rhs in
                let left = lhs.element.server.status?.metrics.cpuPercent ?? -1
                let right = rhs.element.server.status?.metrics.cpuPercent ?? -1
                return left != right ? left > right : lhs.offset < rhs.offset
            }
            .map(\.element)
        let candidates: [(entry: ProbeListEntry, item: ProbeWidgetDigest.Item?)] =
            attention.map { ($0.entry, $0.item) } + quiet.map { ($0, nil) }

        let shown = candidates.count <= maxRows ? candidates[...] : candidates.prefix(max(maxRows - 1, 0))
        // 从所有可见节点解析任务，避免任务所在的服务器排到下一行时表头消失。
        let selected = selectionID.flatMap { id in
            ProbeWidgetTask.options(in: entries, perServer: false).first { $0.id == id }
        }
        rows = shown.map { Self.row($0.entry, item: $0.item, selected: selected, now: now, calendar: calendar) }
        if rows.contains(where: { $0.cpu != nil || $0.memory != nil || $0.latency != nil }) {
            latencyName = selected?.name
        }
        guard shown.count < candidates.count else { return }
        let remaining = candidates.dropFirst(shown.count)
        let live = remaining.filter { !$0.entry.isStale && $0.entry.server.availability == .online }
            .compactMap { $0.entry.server.status?.metrics }
        rest = Rest(
            count: remaining.count,
            cpuMax: live.compactMap(\.cpuPercent).max(),
            memoryMax: live.compactMap(\.memPercent).max(),
            attention: remaining.filter { $0.item != nil }.count
        )
    }

    private static func row(_ entry: ProbeListEntry, item: ProbeWidgetDigest.Item?,
                            selected: ProbeWidgetTask?, now: Date, calendar: Calendar) -> Row {
        let live = !entry.isStale && entry.server.availability == .online
        let metrics = live ? entry.server.status?.metrics : nil
        var badge: Row.Badge?
        switch item?.kind {
        case .expiry?:
            badge = entry.server.node.plan?.daysLeft(now: now, calendar: calendar).map { .expiry(days: $0) }
        case .alert?:
            if let disk = metrics?.diskPercent, disk >= ProbeWidgetDigest.alertThreshold { badge = .disk(percent: disk) }
        case .traffic?:
            badge = ProbePlanSummary(plan: entry.server.node.plan, metrics: entry.server.status?.metrics, now: now, calendar: calendar)?
                .traffic.map { .traffic(percent: $0.percent, isOver: $0.isOver) }
        default:
            break
        }
        let latency = selected.flatMap { task -> ProbeLatency? in
            guard live, entry.instanceID == task.instanceID else { return nil }
            return entry.server.status?.latencies?.first { $0.id == task.taskID }
        }
        return Row(entryID: entry.id, instanceID: entry.instanceID, nodeID: entry.server.node.id,
                   name: entry.displayName, flag: entry.flag,
                   cpu: metrics?.cpuPercent, memory: metrics?.memPercent, latency: latency,
                   offline: item?.kind == .offline ? item?.value : nil, badge: badge)
    }
}
