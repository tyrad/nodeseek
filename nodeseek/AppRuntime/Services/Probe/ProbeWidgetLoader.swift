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
    /// 用到的快照里最旧的那次更新时间。
    var updatedAt: Date?
    /// 全部探针都没拿到新数据，只能显示缓存。
    var isCached = false
    var panelFailures: [PanelFailure] = []

    var hasIncompleteStatus: Bool {
        !panelFailures.isEmpty || entries.contains { $0.isStale || $0.server.availability == .unknown }
    }
}

/// 小组件自己联网刷新；失败时退回 App 或上次留下的缓存。App 与小组件共用，便于单测。
enum ProbeWidgetLoader {
    /// 系统一般按这个间隔叫醒小组件，实际时间由系统决定。
    static let refreshInterval: TimeInterval = 20 * 60
    /// App 刚刷新过的缓存直接用，省一次请求。
    static let reuseInterval: TimeInterval = 5 * 60
    /// 超过这个时间的缓存不再判断离线和负载。
    static let staleInterval: TimeInterval = 30 * 60

    /// 选了某个探针就只看它；它被删了就退回全部。
    @MainActor
    static func load(
        store: ProbeInstanceStore,
        service: ProbeFetching,
        instanceID: UUID? = nil,
        now: Date = Date(),
        refreshKomari: Bool = false
    ) async -> ProbeWidgetData {
        var instances = store.instances
        if let instanceID, let picked = store.instance(id: instanceID) {
            instances = [picked]
        }
        guard !instances.isEmpty else { return ProbeWidgetData(state: .noProbe) }

        let cached = Dictionary(uniqueKeysWithValues: instances.map { ($0.id, store.snapshot(for: $0.id)) })
        let needsFetch = instances.filter { instance in
            // 时间线获准刷新时重新验证 Komari 的凭据，即使 App 刚保存过快照。
            if refreshKomari, instance.adapterID == "komari" { return true }
            guard let snapshot = cached[instance.id] ?? nil else { return true }
            return now.timeIntervalSince(snapshot.fetchedAt) > reuseInterval
        }
        let results = await withTaskGroup(of: (UUID, Result<ProbeSnapshot, any Error>).self) { group in
            for instance in needsFetch {
                group.addTask {
                    do {
                        let snapshot = try await service.snapshot(for: instance, reloadNodes: true, includePingTasks: false)
                        return (instance.id, .success(snapshot))
                    } catch {
                        return (instance.id, .failure(error))
                    }
                }
            }
            var results: [UUID: Result<ProbeSnapshot, any Error>] = [:]
            for await (id, result) in group {
                results[id] = result
            }
            return results
        }

        var entries: [ProbeListEntry] = []
        var dates: [Date] = []
        var panelFailures: [ProbeWidgetData.PanelFailure] = []
        for instance in instances {
            let cachedSnapshot = cached[instance.id] ?? nil
            let snapshot: ProbeSnapshot?
            let useStaleCache: Bool
            switch results[instance.id] {
            case .success(let fetched):
                snapshot = store.saveSnapshot(fetched, for: instance.id)
                useStaleCache = false
            case .failure(let error):
                // 请求期间 App 可能刚写入新快照。短暂断网时沿用 5 分钟内的数据，鉴权失败仍需明确提示。
                snapshot = store.snapshot(for: instance.id)
                let reason = error as? ProbeFetchError
                let transient = reason == .unreachable || error is CancellationError
                let age = now.timeIntervalSince(snapshot?.fetchedAt ?? .distantPast)
                useStaleCache = !transient || age > reuseInterval
                if useStaleCache {
                    panelFailures.append(.init(name: instance.name, reason: reason, lastUpdatedAt: snapshot?.fetchedAt))
                }
            case nil:
                snapshot = cachedSnapshot
                useStaleCache = false
            }
            guard let snapshot else { continue }
            let isStale = useStaleCache || now.timeIntervalSince(snapshot.fetchedAt) > staleInterval
            entries += ProbeListEntry.entries(instance: instance, snapshot: snapshot, isStale: isStale)
            dates.append(snapshot.fetchedAt)
        }
        return ProbeWidgetData(
            state: .ready,
            entries: entries,
            updatedAt: dates.min(),
            isCached: !entries.isEmpty && entries.allSatisfy(\.isStale),
            panelFailures: panelFailures
        )
    }

    /// 单台小组件的 CPU 趋势：最近 1 小时。拿不到就不画。
    static func cpuTrend(instance: ProbeInstance, nodeID: String, service: ProbeFetching) async -> [Double] {
        let points = (try? await service.history(for: instance, nodeID: nodeID, hours: 1)) ?? []
        return points.compactMap(\.metrics.cpuPercent)
    }
}
