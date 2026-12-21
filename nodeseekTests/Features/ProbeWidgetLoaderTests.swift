import XCTest
@testable import nodeseek

/// 小组件刷新：复用 App 刚写的缓存、请求失败退回缓存、选过的探针被删后显示全部，以及点按后的页面跳转。
@MainActor
final class ProbeWidgetLoaderTests: XCTestCase {
    @MainActor
    private final class CountingService: ProbeFetching {
        var results: [UUID: Result<ProbeSnapshot, ProbeFetchError>] = [:]
        private(set) var requested: [UUID] = []

        func testConnection(baseURL: URL, adapterID: String, apiKey: String?) async throws -> ProbeConnectionInfo {
            ProbeConnectionInfo(version: nil, nodes: [])
        }

        func snapshot(for instance: ProbeInstance, reloadNodes: Bool, includePingTasks: Bool) async throws -> ProbeSnapshot {
            XCTAssertFalse(includePingTasks, "小组件和快捷指令无需请求延迟任务清单")
            requested.append(instance.id)
            return try (results[instance.id] ?? .failure(.unreachable)).get()
        }

        func history(for instance: ProbeInstance, nodeID: String, hours: Int) async throws -> [ProbeHistoryPoint] {
            [ProbeHistoryPoint(date: Date(), metrics: ProbeMetrics(cpuPercent: 3)), ProbeHistoryPoint(date: Date(), metrics: ProbeMetrics())]
        }

        func forget(instanceID: UUID) async {}
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> ProbeInstanceStore {
        let suite = "probe-widget-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return ProbeInstanceStore(defaults: defaults)
    }

    private func instance(_ name: String) -> ProbeInstance {
        ProbeInstance(name: name, baseURL: URL(string: "https://\(name).example.com")!, adapterID: "komari")
    }

    private func snapshot(_ node: String, at date: Date, online: Bool = true) -> ProbeSnapshot {
        let probeNode = ProbeNode(id: node, name: node, region: nil, group: nil, os: nil, cpuCores: 1, memTotal: 100, diskTotal: 100, weight: 0)
        let status = ProbeStatus(nodeID: node, online: online, sampledAt: date, metrics: ProbeMetrics(cpuPercent: 5))
        return ProbeSnapshot(nodes: [probeNode], statuses: [node: status], fetchedAt: date)
    }

    func testNoProbe() async {
        let data = await ProbeWidgetLoader.load(store: makeStore(), service: CountingService(), now: now)
        XCTAssertEqual(data.state, .noProbe)
    }

    func testReusesFreshCacheWithoutRequest() async {
        let store = makeStore(), service = CountingService()
        let home = instance("home")
        store.upsert(home)
        store.saveSnapshot(snapshot("a", at: now.addingTimeInterval(-60)), for: home.id)

        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertTrue(service.requested.isEmpty, "App 一分钟前刚刷新过，不再请求")
        XCTAssertEqual(data.entries.map(\.displayName), ["a"])
        XCTAssertFalse(data.isCached)
    }

    func testFetchesAndSavesWhenCacheIsOld() async {
        let store = makeStore(), service = CountingService()
        let home = instance("home")
        store.upsert(home)
        store.saveSnapshot(snapshot("old", at: now.addingTimeInterval(-3600)), for: home.id)
        service.results[home.id] = .success(snapshot("new", at: now))

        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertEqual(service.requested, [home.id])
        XCTAssertEqual(data.entries.map(\.displayName), ["new"])
        XCTAssertEqual(data.updatedAt, now)
        XCTAssertEqual(store.snapshot(for: home.id)?.nodes.first?.id, "new", "新数据写回共享存储，App 打开时也能用")
    }

    func testWidgetRefreshPreservesCatalogButNotOldReadings() async throws {
        let store = makeStore(), service = CountingService()
        var home = instance("home")
        store.upsert(home)
        var previous = snapshot("a", at: now)
        previous.pingTasks = [
            .init(id: "2", name: "New", type: "TCP", clients: ["a"]),
            .init(id: "1", name: "DNS", type: "ICMP", clients: ["a"]),
            .init(id: "4", name: "Other", type: "HTTP", clients: ["hidden"])
        ]
        previous.statuses["a"]?.latencies = [
            ProbeLatency(id: "2", name: "Old", type: "TCP", latest: 10, average: 12, failurePercent: 0)
        ]
        store.saveSnapshot(previous, for: home.id)
        var refreshed = snapshot("a", at: now)
        refreshed.statuses["a"]?.latencies = [
            ProbeLatency(id: "1", name: "Renamed", type: nil, latest: 45, average: 40, failurePercent: 0),
            ProbeLatency(id: "3", name: "Added", type: nil, latest: 20, average: 22, failurePercent: 0)
        ]
        service.results[home.id] = .success(refreshed)
        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now, refreshKomari: true)
        let saved = try XCTUnwrap(store.snapshot(for: home.id))
        XCTAssertEqual(saved.pingTasks, previous.pingTasks)
        let tasks = try XCTUnwrap(saved.statuses["a"]?.latencies)
        XCTAssertEqual(data.entries.first?.server.status?.latencies, tasks)
        XCTAssertEqual(tasks.map(\.name), ["New", "Renamed", "Added"])
        XCTAssertEqual(tasks.map(\.type), ["TCP", "ICMP", nil])
        XCTAssertEqual(tasks.map(\.latest), [nil, 45, 20])

        var cleared = snapshot("a", at: now)
        cleared.pingTasks = []
        store.saveSnapshot(cleared, for: home.id)
        XCTAssertEqual(store.snapshot(for: home.id)?.pingTasks, [])
        XCTAssertNil(store.saveSnapshot(snapshot("a", at: now), for: home.id).statuses["a"]?.latencies)
        store.saveSnapshot(previous, for: home.id)
        home.baseURL = URL(string: "https://changed.example.com")!
        store.upsert(home)
        XCTAssertNil(store.saveSnapshot(refreshed, for: home.id).pingTasks)
    }

    func testFailureFallsBackToCacheMarkedStale() async {
        let store = makeStore(), service = CountingService()
        let home = instance("home"), office = instance("office")
        store.upsert(home)
        store.upsert(office)
        store.saveSnapshot(snapshot("h", at: now.addingTimeInterval(-3600)), for: home.id)
        store.saveSnapshot(snapshot("o", at: now.addingTimeInterval(-3600)), for: office.id)
        service.results[office.id] = .success(snapshot("o", at: now))

        let partial = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertEqual(partial.entries.map(\.isStale), [true, false], "只有连不上的那个探针标成旧数据")
        XCTAssertFalse(partial.isCached)
        XCTAssertTrue(partial.hasIncompleteStatus)
        XCTAssertEqual(partial.updatedAt, now.addingTimeInterval(-3600), "取最旧的那次更新时间")

        service.results = [:]
        store.saveSnapshot(snapshot("o", at: now.addingTimeInterval(-3600)), for: office.id)
        let none = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertTrue(none.isCached, "全部连不上时整体显示缓存样式")
    }

    func testSiriReportsConfirmedNodesBeforePanelFailures() async throws {
        guard #available(iOS 16, *) else { throw XCTSkip("App Intents requires iOS 16") }
        let store = makeStore(), service = CountingService()
        let home = instance("home"), office = instance("office"), lab = instance("lab")
        [home, office, lab].forEach { store.upsert($0) }
        let cachedAt = now.addingTimeInterval(-600)
        store.saveSnapshot(snapshot("old-offline-node", at: cachedAt, online: false), for: home.id)
        service.results[office.id] = .success(snapshot("server", at: now))
        service.results[lab.id] = .failure(.decoding)

        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertEqual(ProbeStatusIntent.statusSummary(data, store: store), [
            String(localized: "Online: \(1)."),
            String(localized: "The \(home.name) probe panel is temporarily unavailable."),
            String(localized: "Last successful update: \(cachedAt.formatted())."),
            String(localized: "The \(lab.name) probe panel returned unreadable data."),
            String(localized: "No saved status is available.")
        ].joined(separator: " "))
    }

    func testSiriNamesPanelWithoutCacheWhenAllQueriesFail() async throws {
        guard #available(iOS 16, *) else { throw XCTSkip("App Intents requires iOS 16") }
        let store = makeStore(), service = CountingService()
        let home = instance("home")
        store.upsert(home)
        service.results[home.id] = .failure(.unauthorized)

        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertTrue(data.entries.isEmpty)
        XCTAssertTrue(data.hasIncompleteStatus)
        XCTAssertEqual(ProbeStatusIntent.statusSummary(data, store: store), [
            String(localized: "The \(home.name) probe panel denied access."),
            String(localized: "No saved status is available.")
        ].joined(separator: " "))
    }

    func testSiriStillReportsConfirmedOfflineNodeAndLastReport() async throws {
        guard #available(iOS 16, *) else { throw XCTSkip("App Intents requires iOS 16") }
        let store = makeStore(), service = CountingService()
        let home = instance("home")
        store.upsert(home)
        let node = "server"
        let lastReport = now.addingTimeInterval(-600)
        var result = snapshot(node, at: lastReport, online: false)
        result.fetchedAt = now
        service.results[home.id] = .success(result)

        let data = await ProbeWidgetLoader.load(store: store, service: service, now: now)
        XCTAssertEqual(ProbeStatusIntent.statusSummary(data, store: store),
                       String(localized: "\(node) is offline. Last report: \(lastReport.formatted())."))
    }

    func testTimelineUsesRecentAppSnapshotOnlyForTransientFailure() async {
        let store = makeStore(), service = CountingService()
        let home = instance("home")
        store.upsert(home)
        let saved = now.addingTimeInterval(-24 * 60)
        store.saveSnapshot(snapshot("a", at: saved), for: home.id)
        service.results[home.id] = .failure(.unreachable)

        let old = await ProbeWidgetLoader.load(store: store, service: service, now: now, refreshKomari: true)
        XCTAssertTrue(old.isCached)
        XCTAssertEqual(old.updatedAt, saved)
        XCTAssertEqual(old.panelFailures.first?.reason, .unreachable)

        store.saveSnapshot(snapshot("a", at: now), for: home.id)
        let recent = await ProbeWidgetLoader.load(store: store, service: service, now: now.addingTimeInterval(10), refreshKomari: true)
        XCTAssertFalse(recent.isCached)
        XCTAssertFalse(recent.hasIncompleteStatus)
        XCTAssertEqual(recent.updatedAt, now)
        XCTAssertEqual(ProbeWidgetDigest(entries: recent.entries).online, 1)
    }

    func testTimelineRevalidatesRecentKomariSnapshotAndKeepsItsTimestampOnDenial() async {
        let store = makeStore(), service = CountingService()
        let instance = instance("private")
        let cachedAt = now.addingTimeInterval(-10)
        store.upsert(instance)
        store.saveSnapshot(snapshot("cached node", at: cachedAt), for: instance.id)
        service.results[instance.id] = .failure(.unauthorized)

        let denied = await ProbeWidgetLoader.load(store: store, service: service, instanceID: instance.id,
                                                 now: now, refreshKomari: true)
        XCTAssertEqual(service.requested, [instance.id])
        XCTAssertEqual(denied.entries.map(\.displayName), ["cached node"])
        XCTAssertEqual(denied.updatedAt, cachedAt)
        XCTAssertTrue(denied.isCached)
        XCTAssertEqual(store.snapshot(for: instance.id)?.fetchedAt, cachedAt)

        let next = now.addingTimeInterval(10)
        service.results[instance.id] = .success(snapshot("fresh node", at: next))
        let refreshed = await ProbeWidgetLoader.load(store: store, service: service, instanceID: instance.id,
                                                    now: next, refreshKomari: true)
        XCTAssertEqual(refreshed.entries.map(\.displayName), ["fresh node"])
        XCTAssertEqual(refreshed.updatedAt, next)
        XCTAssertFalse(refreshed.isCached)
    }

    func testPickedProbeAndDeletedProbeFallsBackToAll() async {
        let store = makeStore(), service = CountingService()
        let home = instance("home"), office = instance("office")
        store.upsert(home)
        store.upsert(office)
        store.saveSnapshot(snapshot("h", at: now), for: home.id)
        store.saveSnapshot(snapshot("o", at: now), for: office.id)

        let picked = await ProbeWidgetLoader.load(store: store, service: service, instanceID: office.id, now: now)
        XCTAssertEqual(picked.entries.map(\.displayName), ["o"])
        let deleted = await ProbeWidgetLoader.load(store: store, service: service, instanceID: UUID(), now: now)
        XCTAssertEqual(deleted.entries.map(\.displayName), ["h", "o"])
    }

    func testCPUTrendSkipsMissingValues() async {
        let trend = await ProbeWidgetLoader.cpuTrend(instance: instance("home"), nodeID: "a", service: CountingService())
        XCTAssertEqual(trend, [3])
    }

    // MARK: - 点按跳转

    func testWidgetLinkOpensListThenDetailAndReusesList() throws {
        let navigation = UINavigationController(rootViewController: UIViewController())
        let viewModel = ProbeMonitorViewModel(store: makeStore(), service: CountingService(), now: { self.now })
        let make = { ProbeMonitorViewController(viewModel: viewModel) }

        ProbeMonitorViewController.show(ProbeWidgetLink(), in: navigation, animated: false, makeMonitor: make)
        XCTAssertEqual(navigation.viewControllers.count, 2)
        XCTAssertTrue(navigation.topViewController is ProbeMonitorViewController)

        let node = try XCTUnwrap(ProbeWidgetLink(entryID: "\(UUID().uuidString)/n1"))
        ProbeMonitorViewController.show(node, in: navigation, animated: false, makeMonitor: make)
        XCTAssertEqual(navigation.viewControllers.count, 3)
        XCTAssertTrue(navigation.topViewController is ProbeServerDetailViewController)

        // 再点一次：回到已有的探针页再进详情，不会越压越深。
        ProbeMonitorViewController.show(node, in: navigation, animated: false, makeMonitor: make)
        XCTAssertEqual(navigation.viewControllers.count, 3)
    }
}
