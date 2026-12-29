import XCTest
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

/// 小组件的整理逻辑：在线数、关注列表的取舍和顺序、最近到期，以及点按链接。
final class ProbeWidgetDigestTests: XCTestCase {
    private let calendar = Calendar.current
    private let instanceID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

    private func entry(_ id: String, online: Bool? = true, cpu: Double = 5, mem: Int64 = 10, disk: Int64 = 10, stale: Bool = false,
                       expires: Date? = nil, trafficLimit: Int64? = nil, used: Int64 = 0, sampledAt: Date? = nil,
                       index: Int = 0, latencies: [ProbeLatency]? = nil, region: String? = "JP") -> ProbeListEntry {
        let plan = (expires != nil || trafficLimit != nil) ? ProbePlan(expiresAt: expires, trafficLimit: trafficLimit, trafficMode: .sum) : nil
        let node = ProbeNode(id: id, name: id, region: region, group: nil, os: nil, cpuCores: 1,
                             memTotal: 100, diskTotal: 100, weight: 0, plan: plan)
        let metrics = ProbeMetrics(cpuPercent: cpu, memUsed: mem, memTotal: 100, diskUsed: disk, diskTotal: 100,
                                   trafficIn: used, trafficOut: 0)
        let status = online.map { ProbeStatus(nodeID: id, online: $0, sampledAt: sampledAt, metrics: metrics, latencies: latencies) }
        return ProbeListEntry(instanceID: instanceID, instanceName: "测试", server: ProbeServer(node: node, status: status),
                              displayName: id, isStale: stale, panelIndex: index)
    }

    private func overview(_ entries: [ProbeListEntry], incomplete: Bool = false) -> ProbeOverviewFooter {
        ProbeOverviewFooter(entries: entries, digest: ProbeWidgetDigest(entries: entries), hasIncompleteStatus: incomplete)
    }

    func testSingleWidgetShowsOnlyUsableCachedReadingsAndNeverCountsThemAsLive() {
        var cached = entry("cached", cpu: 99, stale: true)
        XCTAssertTrue(cached.showsWidgetMetrics)
        XCTAssertFalse(cached.isAlerting)
        XCTAssertNil(ProbeResourceAverages(entries: [cached]).cpu)
        cached.server.status?.metrics = ProbeMetrics(memUsed: 0, memTotal: 100)
        XCTAssertTrue(cached.showsWidgetMetrics)
        cached.server.status?.metrics = ProbeMetrics()
        XCTAssertFalse(cached.showsWidgetMetrics)
        XCTAssertFalse(entry("offline", online: false, stale: true).showsWidgetMetrics)
        XCTAssertFalse(entry("unknown", online: nil, stale: true).showsWidgetMetrics)
    }

    func testOverviewGroupsFlagsAndCodesByCountThenPanelOrder() {
        let entries = ["SG", "HK", "JP", "hk", "🇸🇬", "🇭🇰", "UK", "GB", "US", nil].enumerated().map {
            entry(String($0.offset), region: $0.element)
        }
        XCTAssertEqual(overview(entries), .regions([
            .init(code: "HK", count: 3), .init(code: "SG", count: 2), .init(code: "GB", count: 2),
            .init(code: "JP", count: 1), .init(code: "US", count: 1), .init(code: nil, count: 1)
        ]))
    }

    func testOverviewPrioritizesOfflineThenAlertThenExpiringSoon() {
        let offline = entry("SG-02", online: false, region: "SG")
        let alert = entry("HK-02", cpu: 97, region: "HK")
        let expiring = entry("JP-01", expires: Date().addingTimeInterval(3 * 86_400))
        let healthy = entry("JP-02", expires: Date().addingTimeInterval(90 * 86_400))
        guard case .issue(let down) = overview([expiring, alert, offline]),
              case .issue(let busy) = overview([expiring, alert]),
              case .expiry(let expiry) = overview([healthy, expiring]) else { return XCTFail("提醒优先级错误") }
        XCTAssertEqual(down.name, "SG-02")
        XCTAssertEqual(down.flag, "🇸🇬")
        XCTAssertEqual(busy.name, "HK-02")
        XCTAssertEqual(busy.value, "CPU 97%")
        XCTAssertEqual(expiry.name, "JP-01")
        XCTAssertEqual(overview([healthy]), .regions([.init(code: "JP", count: 1)]))
    }

    func testOverviewDoesNotShowPartialOrUnrecognizedRegionsAsACompleteDistribution() {
        XCTAssertEqual(overview([entry("unknown", region: nil), entry("other", region: "??")]), .none)
        XCTAssertEqual(overview([entry("up")], incomplete: true), .none)
        XCTAssertEqual(overview([entry("up"), entry("stale", online: false, stale: true)]), .none)
        XCTAssertEqual(overview([entry("up"), entry("pending", online: nil)]), .none)
    }

    func testLatencyAndFailureLevelsUseIndependentInclusiveThresholds() {
        let fast = ProbeLatency(id: "1", name: "A", type: "ICMP", latest: 150, average: 150.1, failurePercent: 20.1)
        XCTAssertEqual(fast.latestLevel, .normal)
        XCTAssertEqual(fast.averageLevel, .warning)
        XCTAssertEqual(fast.failureLevel, .critical)
        let medium = ProbeLatency(id: "2", name: "B", type: "TCP", latest: 240, average: 240.1, failurePercent: 0)
        XCTAssertEqual(medium.latestLevel, .warning)
        XCTAssertEqual(medium.averageLevel, .critical)
        XCTAssertEqual(medium.failureLevel, .normal)
        let slow = ProbeLatency(id: "3", name: "C", type: "HTTP", latest: 241, average: 0, failurePercent: 20)
        XCTAssertEqual(slow.latestLevel, .critical)
        XCTAssertEqual(slow.averageLevel, .normal)
        XCTAssertEqual(slow.failureLevel, .warning)
    }

    func testSingleWidgetNeedsExplicitServerTaskAndKeepsPendingSelection() throws {
        let pending = ProbeLatency(id: "1", name: "A", type: "ICMP", latest: nil, average: nil, failurePercent: nil)
        let fast = ProbeLatency(id: "2", name: "B", type: "TCP", latest: 0, average: 20, failurePercent: 0.1)
        let slow = ProbeLatency(id: "3", name: "C", type: nil, latest: 170, average: 90, failurePercent: 0)
        let failed = ProbeLatency(id: "4", name: "D", type: "HTTP", latest: nil, average: nil, failurePercent: 100)
        XCTAssertNil(pending.latestLevel)
        XCTAssertNil(pending.failureLevel)
        XCTAssertEqual(fast.failureLevel, .warning)
        XCTAssertEqual(failed.latestLevel, .critical)
        let live = entry("a/b", latencies: [pending, fast, slow, failed])
        let options = ProbeWidgetTask.options(in: [live], perServer: true)
        XCTAssertEqual(options.map(\.name), ["A", "B", "C", "D"])
        XCTAssertNil(live.widgetLatency(selectionID: nil))
        XCTAssertNil(live.widgetLatency(selectionID: "none"))
        XCTAssertEqual(live.widgetLatency(selectionID: options[1].id), fast)
        XCTAssertEqual(live.widgetLatency(selectionID: options[0].id), pending)
        XCTAssertEqual(live.widgetLatency(selectionID: options[3].id), failed)
        XCTAssertNil(entry("a/b", stale: true, latencies: [fast]).widgetLatency(selectionID: options[1].id))
        XCTAssertNil(entry("a/b", online: false, latencies: [fast]).widgetLatency(selectionID: options[1].id))
        XCTAssertNil(entry("a/b", latencies: [slow]).widgetLatency(selectionID: options[1].id))
        XCTAssertNil(entry("other", latencies: [fast]).widgetLatency(selectionID: options[1].id))
    }

    func testPanelWidgetMatchesOneTaskAcrossVisibleNodesAndNeverCrossesPanels() throws {
        let pending = ProbeLatency(id: "1", name: "Old", type: "TCP", latest: nil, average: nil, failurePercent: nil)
        let fast = ProbeLatency(id: "1", name: "New", type: "TCP", latest: 22, average: 30, failurePercent: 0)
        let failed = ProbeLatency(id: "2", name: "New", type: "HTTP", latest: nil, average: nil, failurePercent: 100)
        let one = entry("a", latencies: [pending])
        let two = entry("b", latencies: [fast, failed])
        let other = ProbeListEntry(instanceID: UUID(), instanceName: "Other", server: two.server,
                                   displayName: "Other", isStale: false, panelIndex: 0)
        let entries = [one, two, other, entry("empty")]
        let options = ProbeWidgetTask.options(in: entries, perServer: false)
        XCTAssertEqual(options.count, 4)
        XCTAssertEqual(Set(options.map(\.id)).count, 4)
        func board(_ id: String?, _ rows: [ProbeListEntry]) -> ProbeLoadBoard {
            ProbeLoadBoard(entries: rows, digest: ProbeWidgetDigest(entries: rows), selectionID: id)
        }
        XCTAssertNil(board(nil, entries).latencyName)
        XCTAssertNil(board("none", entries).latencyName)
        let selected = board(options[0].id, entries)
        XCTAssertEqual(selected.latencyName, "New")
        XCTAssertEqual(selected.rows.map(\.latency), [pending, fast, nil, nil])
        XCTAssertEqual(board(options[1].id, entries).rows.map(\.latency), [nil, failed, nil, nil])
        XCTAssertEqual(board(options[0].id, [one]).latencyName, "Old")
        XCTAssertNil(board(options[0].id, [other]).latencyName)
        XCTAssertNil(board(options[1].id, [one]).latencyName)
        XCTAssertNil(board(options[0].id, [entry("a", online: false, latencies: [fast])]).latencyName)
    }

    func testCFLineKeepsProtocolPerServerAndSharesOnlyTheLineAcrossServers() throws {
        let tcp = ProbeLatency(id: "cu", name: "CU-HK", type: "TCP", latest: 165, average: nil,
                               failurePercent: 3, currentRound: .success)
        let icmp = ProbeLatency(id: "cu", name: "CU-HK", type: "ICMP", latest: nil, average: nil,
                                failurePercent: 100, currentRound: .timeout)
        let entries = [entry("hk", latencies: [tcp]), entry("sg", latencies: [icmp]), entry("jp")]
        let servers = ProbeWidgetTask.options(in: entries, perServer: true)
        XCTAssertEqual(servers.map(\.type), ["TCP", "ICMP"])
        let selected = try XCTUnwrap(servers.first)
        XCTAssertEqual(entries[0].widgetLatency(selectionID: selected.id), tcp)
        XCTAssertNil(entries[1].widgetLatency(selectionID: selected.id))
        let lines = ProbeWidgetTask.options(in: entries, perServer: false)
        XCTAssertEqual(lines.map(\.name), ["CU-HK"])
        XCTAssertNil(lines.first?.type)
    }

    func testTaskMenuKeepsUnreportedNodeAndExcludesHiddenAssignments() throws {
        let one = entry("a", online: nil)
        let hidden = entry("hidden")
        let catalog: [ProbeAdapterEngine.PingTask] = [
            .init(id: "2", name: "HTTP", type: "HTTP", clients: ["a"]),
            .init(id: "1", name: "TCP", type: "TCP", clients: ["a", "hidden"]),
            .init(id: "3", name: "Private", type: "ICMP", clients: ["hidden"])
        ]
        let instance = ProbeInstance(id: instanceID, name: "Test", baseURL: URL(string: "https://probe.test")!,
                                     adapterID: "komari", hiddenNodeIDs: ["hidden"])
        let snapshot = ProbeSnapshot(nodes: [one.server.node, hidden.server.node], statuses: [:],
                                     fetchedAt: Date(), pingTasks: catalog)
        let entries = ProbeListEntry.entries(instance: instance, snapshot: snapshot, isStale: true)
        let options = ProbeWidgetTask.options(in: entries, perServer: false, catalog: snapshot.pingTasks)
        XCTAssertEqual(options.map(\.taskID), ["2", "1"])
        XCTAssertTrue(ProbeWidgetTask.options(in: entries, perServer: true, catalog: []).isEmpty)
        let old = ProbeSnapshot(nodes: [], statuses: [:], fetchedAt: Date())
        let decoded = try JSONDecoder().decode(ProbeSnapshot.self, from: JSONEncoder().encode(old))
        XCTAssertNil(decoded.pingTasks)
    }

    func testAttentionOrderAndCounts() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 10)))
        let entries = [
            entry("traffic", trafficLimit: 100, used: 95, index: 0),
            entry("expiry", expires: now.addingTimeInterval(3 * 86_400), index: 1),
            entry("busy", mem: 93, index: 2),
            entry("down", online: false, sampledAt: now.addingTimeInterval(-7200), index: 3),
            entry("calm", cpu: 30, expires: now.addingTimeInterval(200 * 86_400), index: 4),
            entry("warm", mem: 80, index: 5),
        ]
        let digest = ProbeWidgetDigest(entries: entries, now: now, calendar: calendar)
        XCTAssertEqual(digest.total, 6)
        XCTAssertEqual(digest.online, 5)
        XCTAssertEqual(digest.offline, 1)
        XCTAssertEqual(digest.alerts, 1, "80% 只是 App 里的黄色，小组件只把 ≥90% 算告警")
        XCTAssertEqual(digest.attention.map(\.name), ["down", "busy", "expiry", "traffic"])
        XCTAssertEqual(digest.attention.map(\.value), ["离线 2 小时", "内存 93%", "3 天后到期", "流量 95%"])
        XCTAssertEqual(digest.attention.first?.compactValue, "离线 2h")
        XCTAssertEqual(digest.nearestExpiry?.name, "expiry")
        XCTAssertEqual(digest.nearestExpiryLevel, .warning)
        let board = ProbeLoadBoard(entries: entries, digest: digest, now: now, calendar: calendar)
        XCTAssertEqual(board.rows.map(\.name), ["down", "busy", "expiry"], "放不下时先列关注的服务器")
        XCTAssertEqual(board.rows.first?.offline, "离线 2 小时")
        XCTAssertNil(board.rows.first?.cpu, "离线不显示负载")
        XCTAssertEqual(board.rows[1].memory, 93)
        XCTAssertEqual(board.rows[2].badge, .expiry(days: 3))
        XCTAssertEqual(board.rest, ProbeLoadBoard.Rest(count: 3, cpuMax: 30, memoryMax: 80, attention: 1),
                       "其余里还有流量告警，界面只提示台数")
    }

    func testExpiryItemsSortBySoonest() {
        let now = Date()
        let digest = ProbeWidgetDigest(entries: [
            entry("five", expires: now.addingTimeInterval(5 * 86_400 + 3600), index: 0),
            entry("three", expires: now.addingTimeInterval(3 * 86_400 + 3600), index: 1),
            entry("four", expires: now.addingTimeInterval(4 * 86_400 + 3600), index: 2),
        ], now: now)
        XCTAssertEqual(digest.attention.map(\.name), ["three", "four", "five"], "到期按剩余天数排，不按面板顺序")
    }

    func testOneServerAppearsOnceWithItsWorstProblem() {
        let now = Date()
        let digest = ProbeWidgetDigest(entries: [
            entry("both", online: false, expires: now.addingTimeInterval(-86_400)),
        ], now: now)
        XCTAssertEqual(digest.attention.count, 1)
        XCTAssertEqual(digest.attention.first?.kind, .offline)
    }

    func testStaleEntriesSkipLiveProblemsButKeepExpiry() {
        let now = Date()
        let digest = ProbeWidgetDigest(entries: [
            entry("old-down", online: false, stale: true),
            entry("old-busy", mem: 99, stale: true),
            entry("old-expiry", stale: true, expires: now.addingTimeInterval(2 * 86_400)),
        ], now: now)
        XCTAssertEqual(digest.online, 0)
        XCTAssertEqual(digest.offline, 0)
        XCTAssertEqual(digest.attention.map(\.name), ["old-expiry"])
    }

    func testResourceSummarySkipsMissingMetricsAndStaleServers() {
        let node = ProbeNode(id: "cpu-only", name: "CPU", weight: 0)
        let status = ProbeStatus(nodeID: node.id, online: true, metrics: ProbeMetrics(cpuPercent: 50))
        let partial = ProbeListEntry(instanceID: instanceID, instanceName: "测试", server: ProbeServer(node: node, status: status),
                                     displayName: node.name, isStale: false, panelIndex: 0)
        let stale = [entry("old", mem: 99, stale: true), entry("down", online: false, stale: true)]
        let entries = stale + [partial, entry("live", cpu: 14, mem: 82)]
        let averages = ProbeResourceAverages(entries: entries)
        XCTAssertEqual(averages.cpu, 32)
        XCTAssertEqual(averages.memory, 82)
        XCTAssertEqual(averages.disk, 10)
        XCTAssertNil(ProbeResourceAverages(entries: [partial]).memory)
        XCTAssertNil(ProbeResourceAverages(entries: stale).cpu)
        XCTAssertNil(ProbeResourceSpotlight.pick(from: stale))
        guard case let .busiest(server, metric, value) = ProbeResourceSpotlight.pick(from: entries) else {
            return XCTFail("过期的离线状态不应覆盖最忙服务器")
        }
        XCTAssertEqual(server.displayName, "live")
        XCTAssertEqual(metric, "内存")
        XCTAssertEqual(value, 82)
    }

    func testLoadBoardListsBusiestByCPUAndBoundsTheRest() {
        let entries = [
            entry("a", cpu: 10, mem: 85, index: 0),
            entry("b", cpu: 72, mem: 58, index: 1),
            entry("c", cpu: 61, mem: 30, index: 2),
            entry("d", cpu: 40, mem: 70, index: 3),
            entry("e", cpu: 35, mem: 20, index: 4),
            entry("old", cpu: 99, mem: 99, stale: true, index: 5),
            entry("unknown", online: nil, index: 6),
        ]
        let board = ProbeLoadBoard(entries: entries, digest: ProbeWidgetDigest(entries: entries))
        XCTAssertEqual(board.rows.map(\.name), ["b", "c", "d"], "全部正常时按 CPU 排，不让内存长期偏高的机器占位")
        XCTAssertEqual(board.rest, ProbeLoadBoard.Rest(count: 2, cpuMax: 35, memoryMax: 85, attention: 0),
                       "汇总取各项最大值；过期缓存和状态未知的不计入")

        let few = Array(entries.prefix(4))
        let fewBoard = ProbeLoadBoard(entries: few, digest: ProbeWidgetDigest(entries: few))
        XCTAssertEqual(fewBoard.rows.map(\.name), ["b", "c", "d", "a"], "四台以内全部列出")
        XCTAssertNil(fewBoard.rest)
    }

    func testLoadBoardHidesStaleNumbers() {
        let now = Date()
        let entries = [entry("old", cpu: 50, mem: 50, stale: true, expires: now.addingTimeInterval(86_400))]
        let board = ProbeLoadBoard(entries: entries, digest: ProbeWidgetDigest(entries: entries, now: now), now: now)
        XCTAssertEqual(board.rows.map(\.name), ["old"], "缓存里快到期的照常提示")
        XCTAssertNil(board.rows.first?.cpu, "过期缓存不显示旧负载")
        XCTAssertNil(board.rows.first?.offline)
    }

    func testLoadBoardBadgesExplainWhyARowIsListed() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 10)))
        let entries = [
            entry("disk", disk: 96, index: 0),
            entry("over", trafficLimit: 100, used: 120, index: 1),
            entry("today", expires: now.addingTimeInterval(3600), index: 2),
            entry("expired", expires: now.addingTimeInterval(-2 * 86_400), index: 3),
        ]
        let board = ProbeLoadBoard(entries: entries, digest: ProbeWidgetDigest(entries: entries, now: now, calendar: calendar),
                                   now: now, calendar: calendar)
        let badges = Dictionary(uniqueKeysWithValues: board.rows.map { ($0.name, $0.badge) })
        XCTAssertEqual(badges["disk"], .disk(percent: 96), "行里只画 CPU 和内存，硬盘告警要靠角标说明")
        XCTAssertEqual(badges["over"], .traffic(percent: 120, isOver: true))
        XCTAssertEqual(badges["today"], .expiry(days: 0))
        XCTAssertEqual(badges["expired"], .expiry(days: -2))

        let near = [entry("traffic", trafficLimit: 100, used: 92)]
        let nearBoard = ProbeLoadBoard(entries: near, digest: ProbeWidgetDigest(entries: near, now: now, calendar: calendar),
                                       now: now, calendar: calendar)
        XCTAssertEqual(nearBoard.rows.first?.badge, .traffic(percent: 92, isOver: false))
    }

    func testLoadBoardKnowsWhenNoLoadIsShown() {
        let now = Date()
        let live = [entry("a")]
        XCTAssertTrue(ProbeLoadBoard(entries: live, digest: ProbeWidgetDigest(entries: live)).hasMetrics)
        let cached = [entry("old", stale: true, expires: now.addingTimeInterval(86_400))]
        XCTAssertFalse(ProbeLoadBoard(entries: cached, digest: ProbeWidgetDigest(entries: cached, now: now), now: now).hasMetrics,
                       "只剩缓存里的到期提醒时没有负载可看，不显示图例")
        let down = [entry("down", online: false)]
        XCTAssertFalse(ProbeLoadBoard(entries: down, digest: ProbeWidgetDigest(entries: down)).hasMetrics)
    }

    func testLongTermPlansAreNotNearestExpiry() {
        let now = Date()
        let digest = ProbeWidgetDigest(entries: [entry("forever", expires: now.addingTimeInterval(80 * 365 * 86_400))], now: now)
        XCTAssertNil(digest.nearestExpiry)
        XCTAssertTrue(digest.attention.isEmpty)
    }

    func testOfflineText() {
        let now = Date()
        XCTAssertEqual(ProbeWidgetDigest.offlineText(since: nil, now: now), "离线")
        XCTAssertEqual(ProbeWidgetDigest.offlineText(since: now.addingTimeInterval(-30), now: now), "离线 1 分钟")
        XCTAssertEqual(ProbeWidgetDigest.offlineText(since: now.addingTimeInterval(-3 * 86_400), now: now), "离线 3 天")
    }

    func testWidgetLinkRoundTrip() throws {
        let link = ProbeWidgetLink(instanceID: instanceID, nodeID: "node/1")
        XCTAssertEqual(ProbeWidgetLink(url: link.url), link)
        XCTAssertEqual(ProbeWidgetLink(url: try XCTUnwrap(URL(string: "nsconnect://probe"))), ProbeWidgetLink())
        XCTAssertEqual(ProbeWidgetLink(url: try XCTUnwrap(URL(string: "nsconnect://probe?node=1"))), ProbeWidgetLink(), "缺探针时只进列表")
        XCTAssertNil(ProbeWidgetLink(url: try XCTUnwrap(URL(string: "https://probe"))))
        XCTAssertNil(ProbeWidgetLink(url: try XCTUnwrap(URL(string: "nsconnect://post/1"))))
    }

    func testWidgetLinkFromEntryID() {
        let link = ProbeWidgetLink(entryID: "\(instanceID.uuidString)/node/1")
        XCTAssertEqual(link?.instanceID, instanceID)
        XCTAssertEqual(link?.nodeID, "node/1", "节点 ID 里的斜杠保留")
        XCTAssertNil(ProbeWidgetLink(entryID: "not-a-uuid/1"))
        XCTAssertNil(ProbeWidgetLink(entryID: "\(instanceID.uuidString)/"))
        XCTAssertNil(ProbeWidgetLink(entryID: instanceID.uuidString))
    }
}
