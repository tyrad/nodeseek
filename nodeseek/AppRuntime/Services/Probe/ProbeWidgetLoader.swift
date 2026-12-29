import Foundation

/// 小组件一次刷新拿到的数据。
struct ProbeWidgetData: Sendable {
    enum State: Sendable {
        case ready
        /// 还没添加探针。
        case noProbe
        /// 升级后还没打开过 App，探针配置还没搬到共享存储。
        case needsAppLaunch
    }

    struct PanelFailure: Sendable {
        let name: String
        let reason: ProbeFetchError?
        let lastUpdatedAt: Date?
    }

    var state: State
    var entries: [ProbeListEntry] = []
    /// 每个面板取可见节点的最新采样，多面板按最早的那一份显示。
    var updatedAt: Date?
    /// 全部探针都没拿到新数据，只能显示缓存。
    var isCached = false
    var panelFailures: [PanelFailure] = []
    /// 宽限期内仍能展示最近快照，但请求失败也要提前重试。
    var requestFailed = false

    static let normalInterval: TimeInterval = 20 * 60
    var refreshInterval: TimeInterval {
        requestFailed || !panelFailures.isEmpty || entries.contains(where: \.isStale)
            ? 5 * 60 : Self.normalInterval
    }

    var hasIncompleteStatus: Bool {
        !panelFailures.isEmpty || entries.contains { $0.isStale || $0.server.availability == .unknown }
    }
}

/// 小组件自己联网刷新；失败时退回 App 或上次留下的缓存。App 与小组件共用，便于单测。
enum ProbeWidgetLoader {
    /// 预览和快捷指令可复用的缓存时长，也是短暂断网时的宽限期。
    static let reuseInterval: TimeInterval = 5 * 60
    /// 超过这个时间的缓存只作历史展示。
    static let staleInterval: TimeInterval = 30 * 60

    /// 选了某个探针就只看它；它被删了就退回全部。
    @MainActor
    static func load(
        store: ProbeInstanceStore,
        service: ProbeFetching,
        instanceID: UUID? = nil,
        now: Date = Date(),
        forceRefresh: Bool = false,
        selection: ProbeWidgetTask? = nil
    ) async -> ProbeWidgetData {
        var instances = store.instances
        if let instanceID, let picked = store.instance(id: instanceID) {
            instances = [picked]
        }
        guard !instances.isEmpty else { return ProbeWidgetData(state: .noProbe) }

        // 正式时间线每次联网，预览和快捷指令可复用最近的快照。失败时再读共享缓存。
        var cached: [UUID: ProbeSnapshot] = [:]
        if !forceRefresh {
            for instance in instances {
                guard instance.nezhaFailure == nil, let snapshot = store.snapshot(for: instance.id),
                      now.timeIntervalSince(snapshot.fetchedAt) <= reuseInterval else { continue }
                cached[instance.id] = snapshot
            }
        }
        let started = Date()
        let deadline = started.addingTimeInterval(10)
        let pending = instances.filter { cached[$0.id] == nil }
        let limited = pending.contains { $0.adapterID == "nezha" }
        let results = await withTaskGroup(of: (UUID, Result<ProbeSnapshot, any Error>)?.self) { group in
            var queue = pending.makeIterator()
            if limited {
                group.addTask {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    return nil
                }
            }
            var results: [UUID: Result<ProbeSnapshot, any Error>] = [:]
            var active = 0
            while results.count < pending.count {
                while active < (limited ? 2 : pending.count), let instance = queue.next() {
                    active += 1
                    group.addTask {
                        do {
                            let snapshot = try await service.snapshot(for: instance, reloadNodes: true, includePingTasks: false)
                            return (instance.id, .success(snapshot))
                        } catch {
                            return (instance.id, .failure(error))
                        }
                    }
                }
                guard let next = await group.next(), let (id, result) = next else { break }
                results[id] = result
                active -= 1
            }
            group.cancelAll()
            for instance in pending where results[instance.id] == nil {
                ProbeWidgetLog.record("panel=\(instance.id.uuidString.prefix(8)) deadline_s=10", failed: true)
                results[instance.id] = .failure(ProbeFetchError.unreachable)
            }
            return results
        }

        var entries: [ProbeListEntry] = []
        var dates: [Date] = []
        var panelFailures: [ProbeWidgetData.PanelFailure] = []
        var requestFailed = false
        for instance in instances {
            guard store.isCurrent(instance) else { continue }
            let snapshot: ProbeSnapshot?
            let useStaleCache: Bool
            switch results[instance.id] {
            case .success(let fetched):
                snapshot = store.saveSnapshot(fetched, for: instance.id)
                useStaleCache = false
            case .failure(let error):
                requestFailed = true
                // 请求期间 App 可能刚写入新快照。短暂断网时沿用 5 分钟内的数据，鉴权失败仍需明确提示。
                snapshot = store.snapshot(for: instance.id)
                let reason = error as? ProbeFetchError
                let transient = instance.adapterID != "nezha" && (reason == .unreachable || error is CancellationError)
                let age = now.timeIntervalSince(snapshot?.fetchedAt ?? .distantPast)
                useStaleCache = !transient || age > reuseInterval
                let failure = reason?.rawValue ?? (error is CancellationError ? "cancelled" : "unknown")
                let cache = snapshot == nil ? "none" : (useStaleCache ? "stale" : "recent")
                let seconds = snapshot == nil ? "-" : String(max(0, Int(age)))
                ProbeWidgetLog.record(
                    "panel=\(instance.id.uuidString.prefix(8)) adapter=\(instance.adapterID) failure=\(failure) cache=\(cache) age_s=\(seconds)",
                    failed: true
                )
                if useStaleCache {
                    panelFailures.append(.init(name: instance.name, reason: reason, lastUpdatedAt: snapshot?.fetchedAt))
                }
            case nil:
                snapshot = cached[instance.id]
                useStaleCache = false
            }
            guard let snapshot else { continue }
            let isStale = useStaleCache || now.timeIntervalSince(snapshot.fetchedAt) > staleInterval
            let items = ProbeListEntry.entries(instance: instance, snapshot: snapshot, isStale: isStale)
            guard !items.isEmpty else { continue }
            entries += items
            dates.append(snapshot.updatedAt(in: items))
        }
        if forceRefresh, let selection, let panel = store.instance(id: selection.instanceID),
           panel.adapterID == "nezha", panel.nezhaFailure == nil, store.isCurrent(panel),
           let catalog = store.snapshot(for: panel.id)?.nezhaCatalog,
           let task = catalog.tasks.first(where: { $0.id == selection.taskID }) {
            let shown = ProbeLoadBoard(entries: entries, digest: ProbeWidgetDigest(entries: entries, now: now), now: now)
            let nodes = selection.nodeID.map { [$0] } ?? shown.rows.filter { $0.instanceID == panel.id }.map(\.nodeID)
            for node in nodes {
                guard let index = entries.firstIndex(where: { $0.instanceID == panel.id && $0.server.node.id == node }),
                      !entries[index].isStale, entries[index].server.availability == .online else { continue }
                entries[index].server.status?.latencies = [task]
                guard catalog.coverage[node]?.contains(task.id) != false,
                      deadline.timeIntervalSinceNow > 0, panel.nezhaFailure == nil else { continue }
                let values = await withTaskGroup(of: [ProbeLatency]?.self) { group in
                    group.addTask { try? await service.latencies(for: panel, nodeID: node) }
                    group.addTask {
                        try? await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSinceNow) * 1e9))
                        return nil
                    }
                    defer { group.cancelAll() }
                    return await group.next() ?? nil
                }
                guard store.isCurrent(panel) else { return ProbeWidgetData(state: .ready) }
                if let values {
                    store.confirmLatencies(values, for: node, in: panel)
                    entries[index].server.status?.latencies = [values.first { $0.id == task.id } ?? task]
                }
            }
            if let reason = panel.nezhaFailure {
                ProbeWidgetLog.record("panel=\(panel.id.uuidString.prefix(8)) request=latency failure=\(reason.rawValue)", failed: true)
                entries.removeAll { $0.instanceID == panel.id }
                panelFailures.append(.init(name: panel.name, reason: reason, lastUpdatedAt: nil))
            }
        }
        let data = ProbeWidgetData(
            state: .ready,
            entries: entries,
            updatedAt: dates.min(),
            isCached: !entries.isEmpty && entries.allSatisfy(\.isStale),
            panelFailures: panelFailures,
            requestFailed: requestFailed
        )
        if forceRefresh {
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let stale = entries.filter(\.isStale).count
            ProbeWidgetLog.record("finish panels=\(pending.count) entries=\(entries.count) stale=\(stale) elapsed_ms=\(elapsed) next_s=\(Int(data.refreshInterval))")
        }
        return data
    }

    /// 单台小组件的 CPU 趋势：最近 1 小时。拿不到就不画。
    static func cpuTrend(instance: ProbeInstance, nodeID: String, service: ProbeFetching) async -> [Double] {
        let points = (try? await service.history(for: instance, nodeID: nodeID, hours: 1)) ?? []
        return points.compactMap(\.metrics.cpuPercent)
    }
}
