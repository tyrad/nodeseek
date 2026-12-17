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
                       index: Int = 0) -> ProbeListEntry {
        let plan = (expires != nil || trafficLimit != nil) ? ProbePlan(expiresAt: expires, trafficLimit: trafficLimit, trafficMode: .sum) : nil
        let node = ProbeNode(id: id, name: id, region: "JP", group: nil, os: nil, cpuCores: 1,
                             memTotal: 100, diskTotal: 100, weight: 0, plan: plan)
        let metrics = ProbeMetrics(cpuPercent: cpu, memUsed: mem, memTotal: 100, diskUsed: disk, diskTotal: 100,
                                   trafficIn: used, trafficOut: 0)
        let status = online.map { ProbeStatus(nodeID: id, online: $0, sampledAt: sampledAt, metrics: metrics) }
        return ProbeListEntry(instanceID: instanceID, instanceName: "测试", server: ProbeServer(node: node, status: status),
                              displayName: id, isStale: stale, panelIndex: index)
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
