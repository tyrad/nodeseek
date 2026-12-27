import XCTest
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

/// fixture 来自真实 Komari 1.6.1 面板（2026-11-10 抓取），节点 UUID 已替换为固定假值。
/// 用内置的 komari 配置驱动通用引擎，断言与原先手写解析器的结果一致。
final class ProbeAdapterEngineTests: XCTestCase {
    private let hk = "11111111-1111-4111-8111-111111111111"
    private let sg = "22222222-2222-4222-8222-222222222222"
    private let base = URL(string: "https://pin.example.com")!

    // MARK: - Komari 内置配置

    func testLatencyMatchesTasksByIDAndKeepsPanelOrder() throws {
        let engine = try komari()
        let list: [[String: Any]] = [
            ["id": 3, "name": "DNS", "type": "icmp", "clients": [hk]],
            ["id": 1, "name": "web", "type": "http", "clients": [hk]],
            ["id": 2, "name": "web", "type": "tcp", "clients": [hk]],
            ["id": 4, "name": "other", "type": "tcp", "clients": [sg], "default_on": true],
        ]
        let tasks = try XCTUnwrap(engine.pingTasks(from: ["data": list]))
        XCTAssertNil(engine.pingTasks(from: ["data": "invalid"]))
        XCTAssertNil(engine.pingTasks(from: ["data": [["bad": 1]]]))
        XCTAssertEqual(engine.pingTasks(from: ["data": []])?.count, 0)
        let ping: [String: Any] = [
            "1": ["name": "web", "latest": -1, "avg": 0, "loss": 100],
            "3": ["name": "DNS", "latest": 0, "avg": 2, "loss": 1.7],
            "7": ["name": "new", "latest": 19, "avg": 20, "loss": 0],
            "9": "bad record",
        ]
        let response: [String: Any] = ["result": [hk: ["client": hk, "ping": ping], sg: ["client": sg]]]
        let statuses = try engine.statuses(from: response, pingTasks: tasks)
        let readings = try XCTUnwrap(statuses[hk]?.latencies)
        XCTAssertEqual(readings.map(\.id), ["3", "1", "2", "7"])
        XCTAssertEqual(readings.map(\.type), ["ICMP", "HTTP", "TCP", nil])
        XCTAssertEqual(readings[0].latest, 0)
        XCTAssertEqual(readings[0].failurePercent, 1.7)
        XCTAssertTrue(readings[1].hasFailed)
        XCTAssertNil(readings[1].latest)
        XCTAssertNil(readings[1].average)
        XCTAssertNil(readings[2].latest)
        XCTAssertFalse(readings[2].hasFailed)
        XCTAssertEqual(readings[3].latest, 19)
        XCTAssertEqual(statuses[sg]?.latencies?.map(\.id), ["4"])
        let fallback = try engine.statuses(from: response)
        XCTAssertEqual(fallback[hk]?.latencies?.map(\.id), ["1", "3", "7"])
        XCTAssertNil(fallback[sg]?.latencies)
    }

    func testLatencyIsOptionalForOtherAdaptersAndOldSnapshots() throws {
        XCTAssertNil(try monitor().spec.pingTasks)
        XCTAssertNil(try cfsm().spec.pingTasks)
        let old = Data(#"{"nodeID":"n","online":true,"metrics":{"cpuPercent":35}}"#.utf8)
        let status = try JSONDecoder().decode(ProbeStatus.self, from: old)
        XCTAssertNil(status.latencies)
        XCTAssertEqual(status.metrics.cpuPercent, 35)
    }

    func testKomariSendsAPIKeyOnlyAsBearerHeader() throws {
        let engine = try komari()
        let key = "fixture-komari-key"
        let request = try engine.request("history", baseURL: base, nodeID: hk, hours: 1, token: key)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-komari-key")
        XCTAssertEqual(request.url?.absoluteString, "https://pin.example.com/api/records/load?hours=1&uuid=\(hk)")
        XCTAssertNil(request.httpBody)
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testDecodesGuestNodeListWithoutSensitiveFields() throws {
        let engine = try komari()
        let nodes = try engine.nodes(from: json(engine, "komari-nodes"))
        XCTAssertEqual(nodes.map(\.name), ["HK-01", "SG-01"])
        let first = try XCTUnwrap(nodes.first { $0.id == hk })
        XCTAssertEqual(first.region, "🇭🇰")
        XCTAssertEqual(first.cpuCores, 4)
        XCTAssertEqual(first.memTotal, 4_115_853_312)
        XCTAssertNil(first.group, "空字符串分组按缺失处理")
        let raw = try XCTUnwrap(String(data: fixture("komari-nodes"), encoding: .utf8))
        XCTAssertFalse(raw.contains("ipv4"))
    }

    func testDecodesBatchLatestStatus() throws {
        let engine = try komari()
        let statuses = try engine.statuses(from: json(engine, "komari-latest-status"))
        XCTAssertEqual(Set(statuses.keys), [hk, sg])
        let status = try XCTUnwrap(statuses[hk])
        XCTAssertNil(status.latencies)
        XCTAssertTrue(status.online)
        XCTAssertNotNil(status.sampledAt, "纳秒精度的时间也要能解析")
        XCTAssertNotNil(status.metrics.cpuPercent)
        XCTAssertNotNil(status.metrics.memPercent)
        XCTAssertNotNil(status.metrics.diskPercent)
        XCTAssertNotNil(status.metrics.netInRate)
        XCTAssertNotNil(status.metrics.uptime)
        XCTAssertNil(status.metrics.swapTotal, "swap_total 为 0 表示没有 swap，不能算出百分比")
    }

    func testOfflineNodeKeepsLastReportedMetrics() throws {
        let engine = try komari()
        let statuses = try engine.statuses(from: json(engine, "komari-latest-status-offline"))
        let offline = try XCTUnwrap(statuses[sg])
        XCTAssertFalse(offline.online)
        XCTAssertNotNil(offline.sampledAt)
        XCTAssertNotNil(offline.metrics.cpuPercent, "离线后面板仍返回最后一次上报的指标")
        XCTAssertEqual(statuses[hk]?.online, true)
    }

    func testMapsAllStatusFieldsFromRealResponse() throws {
        let engine = try komari()
        // 单节点响应 result 是对象而不是字典，把它包成批量结构再解析，验证字段映射。
        let single = try XCTUnwrap(try JSONSerialization.jsonObject(with: fixture("komari-latest-status-single")) as? [String: Any])
        let wrapped: [String: Any] = ["result": [hk: single["result"]!]]
        let status = try XCTUnwrap(try engine.statuses(from: wrapped)[hk])
        let metrics = status.metrics
        XCTAssertEqual(metrics.memUsed, 437_231_616)
        XCTAssertEqual(metrics.diskTotal, 32_061_511_680)
        XCTAssertEqual(metrics.netInRate, 58_369)
        XCTAssertEqual(metrics.netOutRate, 64_639)
        XCTAssertEqual(metrics.netTotalOut, 354_386_652_918)
        XCTAssertEqual(metrics.load5, 0.02)
        XCTAssertEqual(metrics.uptime, 5_680_265)
        XCTAssertEqual(metrics.processCount, 132)
        XCTAssertEqual(metrics.connectionCount, 369)
        XCTAssertEqual(try XCTUnwrap(status.sampledAt).timeIntervalSince1970, 1_794_291_129.212, accuracy: 0.001)
    }

    func testDecodesHistoryInAscendingOrder() throws {
        let engine = try komari()
        let points = try engine.history(from: json(engine, "komari-records-load"))
        XCTAssertEqual(points.count, 6)
        XCTAssertEqual(points.map(\.date), points.map(\.date).sorted())
        XCTAssertNotNil(points.last?.metrics.cpuPercent)
        XCTAssertNotNil(points.last?.metrics.memUsed)
        XCTAssertNil(points.last?.metrics.memTotal, "历史记录里没有内存总量")
    }

    func testClassifiesErrors() throws {
        let engine = try komari()
        XCTAssertThrowsError(try engine.json(from: fixture("komari-latest-status-not-found"), httpStatus: 200)) {
            XCTAssertEqual($0 as? ProbeFetchError, .nodeNotFound)
        }
        XCTAssertThrowsError(try engine.json(from: fixture("komari-rpc-permission-denied"), httpStatus: 200)) {
            XCTAssertEqual($0 as? ProbeFetchError, .unauthorized)
        }
        // 私有站点下 rpc2 和 REST 都返回 REST 风格错误 + 401。
        XCTAssertThrowsError(try engine.json(from: fixture("komari-private-site"), httpStatus: 401)) {
            XCTAssertEqual($0 as? ProbeFetchError, .privateSite)
        }
        XCTAssertThrowsError(try engine.json(from: Data("<html>502 Bad Gateway</html>".utf8), httpStatus: 502)) {
            XCTAssertEqual($0 as? ProbeFetchError, .unreachable)
        }
        XCTAssertThrowsError(try engine.json(from: Data("404 page not found".utf8), httpStatus: 404)) {
            XCTAssertEqual($0 as? ProbeFetchError, .unsupported)
        }
        // 格式变了：路径对不上时报解析错误，而不是返回空列表。
        XCTAssertThrowsError(try engine.statuses(from: ["unexpected": true])) {
            XCTAssertEqual($0 as? ProbeFetchError, .decoding)
        }
        // 面板刚重启时结果确实为空，这是正常情况。
        XCTAssertEqual(try engine.statuses(from: ["result": [String: Any]()]).count, 0)
    }

    func testPreflightDetectsPrivateSite() throws {
        let engine = try komari()
        XCTAssertNoThrow(try engine.runChecks(for: "public", object: json(engine, "komari-public")))
        XCTAssertThrowsError(try engine.runChecks(for: "public", object: ["data": ["private_site": true]])) {
            XCTAssertEqual($0 as? ProbeFetchError, .privateSite)
        }
        XCTAssertEqual(engine.version(from: ["data": ["version": "1.6.1"]]), "1.6.1")
    }

    func testMergeMarksNodesMissingFromLatestAsUnknown() throws {
        let engine = try komari()
        let nodes = try engine.nodes(from: json(engine, "komari-nodes"))
        var statuses = try engine.statuses(from: json(engine, "komari-latest-status-offline"))
        XCTAssertEqual(ProbeServer.merge(nodes: nodes, statuses: statuses).map(\.availability), [.online, .offline])
        statuses.removeValue(forKey: sg)
        XCTAssertEqual(ProbeServer.merge(nodes: nodes, statuses: statuses).map(\.availability), [.online, .unknown])
    }

    func testBuildsRequestsInsidePanelHost() throws {
        let engine = try komari()
        let latest = try engine.request("latest", baseURL: base)
        XCTAssertEqual(latest.url?.absoluteString, "https://pin.example.com/api/rpc2")
        XCTAssertEqual(latest.httpMethod, "POST")
        XCTAssertFalse(latest.httpShouldHandleCookies)
        let body = try XCTUnwrap(latest.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["method"] as? String, "common:getNodesLatestStatus")
        XCTAssertNil(latest.value(forHTTPHeaderField: "Authorization"))

        let history = try engine.request("history", baseURL: base, nodeID: hk, hours: 6)
        XCTAssertEqual(history.url?.absoluteString, "https://pin.example.com/api/records/load?hours=6&uuid=\(hk)")
    }

    func testNormalizesBaseURL() {
        XCTAssertEqual(ProbeAdapterEngine.normalizedBaseURL(" pin.example.com/admin?x=1 ")?.absoluteString, "https://pin.example.com")
        XCTAssertEqual(ProbeAdapterEngine.normalizedBaseURL("https://Pin.Example.com:8443/")?.absoluteString, "https://pin.example.com:8443")
        XCTAssertNil(ProbeAdapterEngine.normalizedBaseURL("http://pin.example.com"))
        XCTAssertNil(ProbeAdapterEngine.normalizedBaseURL("https://user:pass@pin.example.com"))
    }

    // MARK: - 配置安全校验

    func testRejectsRequestPathsThatLeaveThePanel() {
        for path in ["https://evil.example/x", "//evil.example/x", "/a/../b", "/x?token=1", "relative", "/a@evil", "/a b", "/a%2Fb", "/中文"] {
            XCTAssertThrowsError(try ProbeAdapterEngine(data: minimalSpec(path: path)), path) {
                XCTAssertEqual($0 as? ProbeAdapterSpecError, .unsafeRequestPath(path))
            }
        }
    }

    func testRejectsMalformedSpecs() {
        XCTAssertThrowsError(try ProbeAdapterEngine(data: Data("{".utf8))) {
            XCTAssertEqual($0 as? ProbeAdapterSpecError, .invalidJSON)
        }
        XCTAssertThrowsError(try ProbeAdapterEngine(data: minimalSpec(version: 2))) {
            XCTAssertEqual($0 as? ProbeAdapterSpecError, .unsupportedSpecVersion(2))
        }
        XCTAssertThrowsError(try ProbeAdapterEngine(data: minimalSpec(itemsPath: "data[*]"))) {
            XCTAssertEqual($0 as? ProbeAdapterSpecError, .invalidPath("data[*]"))
        }
    }

    func testNodeIDCannotInjectPathSegments() throws {
        let engine = try ProbeAdapterEngine(data: minimalSpec(path: "/api/recent/{nodeID}"))
        let request = try engine.request("list", baseURL: base, nodeID: "../../admin?x=1")
        XCTAssertEqual(request.url?.host, "pin.example.com")
        XCTAssertFalse(request.url?.absoluteString.contains("/admin") ?? true)
    }

    // MARK: - 通用性：哪吒 V2 风格的配置

    func testNezhaStyleSpecWithBearerFreshnessAndSums() throws {
        let spec = """
        {
          "id": "nezha", "name": "哪吒", "specVersion": 1,
          "auth": { "type": "header", "header": "Authorization", "prefix": "Bearer " },
          "requests": { "servers": { "method": "GET", "path": "/api/v1/server" } },
          "nodes": { "request": "servers", "items": "$.data[*]",
                     "fields": { "id": "$.id", "name": "$.name", "memTotal": "$.host.mem_total" } },
          "status": { "request": "servers", "items": "$.data[*]",
                      "online": { "type": "freshness", "path": "$.last_active", "seconds": 60 },
                      "fields": { "id": "$.id", "cpu": "$.state.cpu", "memUsed": "$.state.mem_used",
                                  "memTotal": "$.host.mem_total", "sampledAt": { "path": "$.last_active", "format": "iso8601" },
                                  "connectionCount": { "sum": ["$.state.tcp_conn_count", "$.state.udp_conn_count"] } } }
        }
        """
        let engine = try ProbeAdapterEngine(data: Data(spec.utf8))
        let request = try engine.request("servers", baseURL: base, token: "nzp_secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer nzp_secret")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = ISO8601DateFormatter().string(from: now.addingTimeInterval(-20))
        let stale = ISO8601DateFormatter().string(from: now.addingTimeInterval(-300))
        let response: [String: Any] = ["success": true, "data": [
            ["id": 7, "name": "a", "last_active": fresh, "host": ["mem_total": 1000],
             "state": ["cpu": 12.5, "mem_used": 250, "tcp_conn_count": 10, "udp_conn_count": 2]],
            // omitempty：值为 0 的字段整体缺失，不能当成解析失败。
            ["id": 8, "name": "b", "last_active": stale, "host": ["mem_total": 1000], "state": ["cpu": 1]],
        ]]
        XCTAssertEqual(try engine.nodes(from: response).map(\.id), ["7", "8"])
        let statuses = try engine.statuses(from: response, now: now)
        XCTAssertEqual(statuses["7"]?.online, true)
        XCTAssertEqual(statuses["8"]?.online, false)
        XCTAssertEqual(statuses["7"]?.metrics.memPercent, 25)
        XCTAssertEqual(statuses["7"]?.metrics.connectionCount, 12)
        XCTAssertNil(statuses["8"]?.metrics.connectionCount, "求和字段缺任一项时显示缺失")
        XCTAssertNil(statuses["8"]?.metrics.memUsed)
    }

    // MARK: - 极简探针

    func testBuiltinMonitorSpecLoads() throws {
        let engine = try monitor()
        XCTAssertEqual(engine.spec.id, "monitor")
        XCTAssertEqual(engine.spec.name, "极简探针")
        XCTAssertEqual(engine.spec.auth, .none)
    }

    func testMonitorDecodesPublicNodesAndKeepsBytesUnscaled() throws {
        let engine = try monitor()
        let nodes = try engine.nodes(from: json(engine, "monitor-nodes"))
        XCTAssertEqual(nodes.map(\.id), ["7", "8", "9"])
        XCTAssertEqual(nodes.map(\.name), ["SG-01", "HK-01", "刚连上"])
        let online = try XCTUnwrap(nodes.first { $0.id == "7" })
        XCTAssertEqual(online.region, "SG")
        XCTAssertEqual(online.group, "亚太")
        XCTAssertEqual(online.cpuCores, 4)
        XCTAssertEqual(online.memTotal, 4_115_853_312)
        XCTAssertEqual(online.weight, 1)
        let offline = try XCTUnwrap(nodes.first { $0.id == "8" })
        XCTAssertNil(offline.region, "空的国家代码按缺失处理")
        XCTAssertNil(offline.group)
        let raw = try XCTUnwrap(String(data: fixture("monitor-nodes"), encoding: .utf8))
        XCTAssertFalse(raw.contains("ipv4"))
        XCTAssertFalse(raw.contains("hostname"))
    }

    func testMonitorStatusUsesOnlineFlagAndByteRates() throws {
        let engine = try monitor()
        let statuses = try engine.statuses(from: json(engine, "monitor-nodes"))
        let online = try XCTUnwrap(statuses["7"])
        XCTAssertTrue(online.online)
        XCTAssertEqual(try XCTUnwrap(online.sampledAt).timeIntervalSince1970, 1_794_291_129, accuracy: 0.001)
        XCTAssertEqual(online.metrics.cpuPercent, 12.5)
        XCTAssertEqual(online.metrics.memUsed, 437_231_616)
        XCTAssertEqual(online.metrics.memTotal, 4_115_853_312)
        XCTAssertEqual(online.metrics.diskUsed, 10_000_000_000)
        XCTAssertNil(online.metrics.swapTotal, "swap_total 为 0 表示没有 swap")
        XCTAssertEqual(online.metrics.netInRate, 58_369, "net_rx 已是 B/s，不能再乘 1024")
        XCTAssertEqual(online.metrics.netOutRate, 64_639)
        XCTAssertEqual(online.metrics.netTotalIn, 1_000)
        XCTAssertEqual(online.metrics.netTotalOut, 2_000)
        XCTAssertEqual(online.metrics.load1, 0.4)
        XCTAssertEqual(online.metrics.load5, 0.2)
        XCTAssertEqual(online.metrics.load15, 0.1)
        XCTAssertEqual(online.metrics.uptime, 3_600)
        XCTAssertEqual(online.metrics.processCount, 132)
        XCTAssertEqual(online.metrics.connectionCount, 12, "tcp 与 udp 相加")

        let offline = try XCTUnwrap(statuses["8"])
        XCTAssertFalse(offline.online)
        XCTAssertNotNil(offline.sampledAt)
        XCTAssertNil(offline.metrics.cpuPercent, "离线时 metrics 为 null，不能显示成 0%")

        let pending = try XCTUnwrap(statuses["9"])
        XCTAssertTrue(pending.online, "刚连上、还没有指标时仍以 online 为准")
        XCTAssertNil(pending.metrics.cpuPercent)
        XCTAssertNil(pending.metrics.connectionCount)
    }

    func testMonitorHistoryUsesUnixSecondsAndSkipsUnsetTimestamps() throws {
        let engine = try monitor()
        let points = try engine.history(from: json(engine, "monitor-metrics"))
        XCTAssertEqual(points.count, 2, "ts 为 0 的点不是有效采样时间")
        XCTAssertEqual(points.map(\.date), points.map(\.date).sorted())
        XCTAssertEqual(points.first?.metrics.cpuPercent, 1.5)
        XCTAssertEqual(points.last?.metrics.memUsed, 110)
        XCTAssertEqual(points.last?.metrics.netInRate, 30)
        XCTAssertNil(points.last?.metrics.memTotal, "历史点没有内存总量")
        let empty = try JSONSerialization.jsonObject(with: Data(#"{"metrics":[]}"#.utf8))
        XCTAssertEqual(try engine.history(from: empty).count, 0)
        let wrongShape = try JSONSerialization.jsonObject(with: Data(#"{"ping":[]}"#.utf8))
        XCTAssertThrowsError(try engine.history(from: wrongShape)) {
            XCTAssertEqual($0 as? ProbeFetchError, .decoding)
        }
    }

    func testMonitorClosedPageAndHistoryRequest() throws {
        let engine = try monitor()
        XCTAssertThrowsError(try engine.json(from: Data("需要登录后查看".utf8), httpStatus: 401)) {
            XCTAssertEqual($0 as? ProbeFetchError, .unauthorized)
        }
        let history = try engine.request("history", baseURL: base, nodeID: "7", hours: 24)
        XCTAssertEqual(history.url?.absoluteString, "https://pin.example.com/api/nodes/7/metrics?hours=24&series=metrics")
        XCTAssertEqual(history.httpMethod, "GET")
    }

    // MARK: - CF-Server-Monitor

    /// fixture 的结构参照 CF-Server-Monitor 2.8.7 的接口，数值全部是编造的。
    func testBuiltinCFSMSpecLoads() throws {
        let engine = try cfsm()
        XCTAssertEqual(engine.spec.id, "cfsm")
        XCTAssertEqual(engine.spec.name, "CF-Server-Monitor")
        XCTAssertEqual(engine.spec.auth, .none)
        XCTAssertEqual(engine.version(from: try json(engine, "cfsm-config")), "2.8.7 Beta6")
    }

    func testCFSMDecodesServersAndConvertsMegabytes() throws {
        let engine = try cfsm()
        let nodes = try engine.nodes(from: json(engine, "cfsm-servers"))
        XCTAssertEqual(nodes.map(\.name), ["HK-01", "US-01", "刚添加"])
        let hk = try XCTUnwrap(nodes.first)
        XCTAssertEqual(hk.region, "HK")
        XCTAssertEqual(hk.group, "香港")
        XCTAssertEqual(hk.cpuCores, 1)
        XCTAssertEqual(hk.memTotal, 1_024 * 1_048_576, "面板给的是 MB")
        XCTAssertEqual(hk.diskTotal, 40_960 * 1_048_576)
        XCTAssertEqual(hk.weight, 1)
        XCTAssertNil(nodes.last?.region, "还没上报的机器地区为空")
    }

    func testCFSMReplaysNewerSamplesByServerAndKeepsMissingFields() throws {
        let engine = try cfsm()
        let response = """
        {
          "servers": [
            {"id":"a","last_updated":1799999400000,"cpu":12,"ram_total":1024,"disk_used":40,
             "ping_ct":20,"loss_ct":0,"ping":[{"ct":30}]},
            {"id":"b","last_updated":1800000000000,"cpu":50}
          ],
          "latestReportUpdates": [
            {"serverId":"a","samples":[
              {"ts":1800000003000,"data":{"cpu":18,"net_in_speed":0,"ping_ct":null,"loss_ct":100}},
              {"ts":1800000001000,"data":{"cpu":15,"ram_used":256}}
            ]},
            {"serverId":"a","samples":[{"ts":1800000002000,"data":{"cpu":16,"ram_used":512}}]},
            {"serverId":"b","samples":[{"ts":1800000004000,"data":{"cpu":0}}]},
            {"serverId":"unknown","samples":[{"ts":1800000005000,"data":{"cpu":90}}]}
          ]
        }
        """
        let object = try engine.json(from: Data(response.utf8), httpStatus: 200)
        let statuses = try engine.statuses(from: object, now: Date(timeIntervalSince1970: 1_800_000_010))
        XCTAssertEqual(statuses.count, 2)
        let a = try XCTUnwrap(statuses["a"])
        XCTAssertTrue(a.online)
        XCTAssertEqual(a.sampledAt, Date(timeIntervalSince1970: 1_800_000_003))
        XCTAssertEqual(a.metrics.cpuPercent, 18)
        XCTAssertEqual(a.metrics.memPercent, 50)
        XCTAssertEqual(a.metrics.diskUsed, 40 * 1_048_576)
        XCTAssertEqual(a.metrics.netInRate, 0)
        XCTAssertEqual(a.latencies?.first?.currentRound, .timeout)
        XCTAssertEqual(a.latencies?.first?.average, 30)
        XCTAssertEqual(statuses["b"]?.metrics.cpuPercent, 0)
    }

    func testCFSMUsesInstantReadingWhenAggregateEndsAtSameSample() throws {
        let response = """
        {
          "servers": [{"id":"hk","last_updated":1798362245503,"cpu":2.2187,"ram_total":3911,"ping_ct":24}],
          "latestReportUpdates": [{"serverId":"hk","samples":[
            {"ts":1798362245503,"data":{"cpu":3.17,"ping_ct":17}},
            {"ts":1798362243503,"data":{"cpu":1.5,"ram_total":4000}}
          ]}]
        }
        """
        let engine = try cfsm()
        let object = try engine.json(from: Data(response.utf8), httpStatus: 200)
        let status = try XCTUnwrap(engine.statuses(from: object)["hk"])
        XCTAssertEqual(status.metrics.cpuPercent, 3.17)
        XCTAssertEqual(status.latencies?.first?.latest, 17)
        XCTAssertEqual(status.metrics.memTotal, 3911 * 1_048_576)
        XCTAssertEqual(status.sampledAt, Date(timeIntervalSince1970: 1_798_362_245.503))
    }

    func testCFSMIgnoresOldOrInvalidSamplesAndUsesEmbeddedSampleTime() throws {
        let engine = try cfsm()
        let response = """
        {
          "servers": [{"id":"a","last_updated":1800000000000,"cpu":12,"ram_used":32},{"id":"b"}],
          "latestReportUpdates": [
            null,
            {"serverId":"a","reportTs":1800000006000,"samples":[
              {"ts":1799999999000,"data":{"ram_used":20}},
              {"ts":1799999999999,"data":{"cpu":13}},
              {"data":{"cpu":14}},
              {"ts":1800000002000,"data":{"cpu":null}},
              {"ts":1800000003000,"data":{"id":"b","cpu":"nan"}},
              {"ts":1800000004000,"data":{}},
              {"ts":1800000005000,"data":{"ram_used":"1e30"}}
            ]},
            {"serverId":"b","samples":[null,{"data":{"sample_timestamp":"1800000005000","cpu":42}}]}
          ]
        }
        """
        let object = try engine.json(from: Data(response.utf8), httpStatus: 200)
        let statuses = try engine.statuses(from: object, now: Date(timeIntervalSince1970: 1_800_000_010))
        XCTAssertEqual(statuses["a"]?.sampledAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(statuses["a"]?.metrics.cpuPercent, 12)
        XCTAssertEqual(statuses["a"]?.metrics.memUsed, 32 * 1_048_576)
        XCTAssertEqual(statuses["b"]?.metrics.cpuPercent, 42)
        XCTAssertEqual(statuses["b"]?.online, true)
    }

    func testCFSMInvalidLatencyDoesNotChangeReadingOrReviveOfflineServer() throws {
        let engine = try cfsm()
        let server: [String: Any] = ["id": "a", "last_updated": 1_799_999_400_000, "ping_ct": 28, "loss_ct": 3]
        let invalid: [[String: Any]] = [
            ["ping_ct": NSNull()], ["ping_ct": NSNull(), "loss_ct": 0], ["loss_ct": 100],
            ["ping_ct": "nan"], ["ping_ct": true], ["ping_ct": 0], ["ping_bd": false, "loss_bd": false]
        ]
        for data in invalid {
            let sample: [String: Any] = ["ts": 1_800_000_000_000, "data": data]
            let response: [String: Any] = [
                "servers": [server], "latestReportUpdates": [["serverId": "a", "samples": [sample]]]
            ]
            let now = Date(timeIntervalSince1970: 1_800_000_001)
            let status = try XCTUnwrap(engine.statuses(from: response, now: now)["a"])
            XCTAssertFalse(status.online, "\(data)")
            XCTAssertEqual(status.sampledAt, Date(timeIntervalSince1970: 1_799_999_400))
            XCTAssertEqual(status.latencies?.first?.latest, 28)
            XCTAssertEqual(status.latencies?.first?.failurePercent, 3)
        }
    }

    func testCFSMLatencyNeverInheritsLossFromAnotherRound() throws {
        let response = """
        {
          "servers": [{"id":"a","last_updated":1800000000000,"ping_ct":null,"loss_ct":100}],
          "latestReportUpdates": [{"serverId":"a","samples":[
            {"ts":1800000003000,"data":{"loss_ct":100,"cpu":15}},
            {"ts":1800000002000,"data":{"ping_ct":"25","ping_cu":null,"loss_cu":"100"}},
            {"ts":1800000001000,"data":{"ping_ct":30,"loss_ct":10,"ping_cu":12,"loss_cu":0}}
          ]}]
        }
        """
        let engine = try cfsm()
        let object = try engine.json(from: Data(response.utf8), httpStatus: 200)
        let status = try XCTUnwrap(engine.statuses(from: object)["a"])
        XCTAssertEqual(status.metrics.cpuPercent, 15)
        let ct = try XCTUnwrap(status.latencies?.first { $0.id == "ct" })
        XCTAssertEqual(ct.latest, 25)
        XCTAssertEqual(ct.currentRound, .success)
        XCTAssertNil(ct.failurePercent)
        XCTAssertEqual(status.latencies?.first { $0.id == "cu" }?.currentRound, .timeout)
    }

    func testCFSMChoosesFirstValidTimestampAndIgnoresInvalidBaseline() throws {
        let response = """
        {
          "servers": [{"id":"a","last_updated":1800000000000},{"id":"b","last_updated":"nan"},
                      {"id":"c","last_updated":"inf"},{"id":"d","last_updated":"inf"}],
          "latestReportUpdates": [
            {"serverId":"a","samples":[{"ts":null,"data":{"sample_timestamp":1800000001000,"cpu":11}}]},
            {"serverId":"b","samples":[{"ts":1800000002000,"data":{"cpu":22}}]},
            {"serverId":"c","samples":[{"ts":"nan","data":{"sample_timestamp":null,"last_updated":1800000003000,"cpu":33}}]}
          ]
        }
        """
        let engine = try cfsm()
        let object = try engine.json(from: Data(response.utf8), httpStatus: 200)
        let statuses = try engine.statuses(from: object, now: Date(timeIntervalSince1970: 1_800_000_004))
        for (index, id) in ["a", "b", "c"].enumerated() {
            XCTAssertEqual(statuses[id]?.sampledAt, Date(timeIntervalSince1970: 1_800_000_001 + Double(index)))
            XCTAssertEqual(statuses[id]?.metrics.cpuPercent, Double(11 * (index + 1)))
        }
        XCTAssertNil(statuses["d"]?.sampledAt)
        XCTAssertEqual(statuses["d"]?.online, false)
    }

    func testCFSMLatenciesUsePanelNamesAndOnlyAverageValidSamples() throws {
        let engine = try cfsm()
        let server: [String: Any] = [
            "id": "a", "ping_mode": "icmp", "ping_ct": "150", "loss_ct": "0",
            "ping_cu": NSNull(), "loss_cu": 100, "ping_cm": 240.5, "loss_cm": 4,
            "ping_bd": 45, "loss_bd": 0, "ping_node_1": "18", "ping_node_2": 152,
            "ping_node_3": 72, "ping_node_4": 300, "loss_node_4": "20",
            "ping": [["ts": 10, "ct": 40, "cu": 55], ["ts": 20, "ct": 60, "cu": NSNull()],
                     ["ts": 30, "ct": 0], ["ts": 40, "ct": false], ["ts": 50, "ct": NSNull()]],
        ]
        let response: [String: Any] = [
            "servers": [server],
            "sysConfig": ["custom_ct_name": "广州电信", "custom_cu_name": "广东联通", "node_4_name": "香港"]
        ]
        let status = try XCTUnwrap(engine.statuses(from: response)["a"])
        let readings = try XCTUnwrap(status.latencies)
        XCTAssertEqual(readings.map(\.id), ["ct", "cu", "cm", "bd", "node_1", "node_2", "node_3", "node_4"])
        XCTAssertTrue(readings.allSatisfy { $0.type == "ICMP" })
        XCTAssertEqual(readings[0].name, "广州电信")
        XCTAssertEqual(readings[0].latestLevel, .normal)
        XCTAssertEqual(readings[0].failurePercent, 0)
        XCTAssertEqual(readings[0].average, 50)
        XCTAssertEqual(readings[1].name, "广东联通")
        XCTAssertNil(readings[1].latest)
        XCTAssertEqual(readings[1].currentRound, .timeout)
        XCTAssertEqual(readings[1].average, 55)
        XCTAssertEqual(readings[1].latestLevel, .critical)
        XCTAssertEqual(readings[2].latestLevel, .critical)
        XCTAssertEqual(readings[2].failureLevel, .warning)
        XCTAssertNil(readings[2].average)
        XCTAssertEqual(readings[7].name, "香港")
        XCTAssertEqual(readings[7].failurePercent, 20)
        XCTAssertEqual(try JSONDecoder().decode(ProbeStatus.self, from: JSONEncoder().encode(status)), status)
    }

    func testCFSMDisabledOrMissingSlotsDoNotCreateReadingsFromHistory() throws {
        let disabled: [String: Any] = [
            "id": "x", "ping_ct": false, "ping_cu": "false", "ping_cm": NSNull(), "loss_cm": NSNull(),
            "ping_bd": 0, "ping_node_1": -1, "ping_node_2": "nan", "ping_node_3": true,
            "ping": [["ct": 20, "cu": 20, "cm": 20]]
        ]
        let status = try XCTUnwrap(cfsm().statuses(from: ["servers": [disabled]])["x"])
        XCTAssertNil(status.latencies)
        let server: [String: Any] = ["id": "y", "ping_mode": "tcp", "ping_cm": "82", "loss_cm": false]
        let item = try XCTUnwrap(cfsm().statuses(from: ["servers": [server]])["y"]?.latencies?.first)
        XCTAssertEqual(item.type, "TCP")
        XCTAssertNil(item.failurePercent)
        XCTAssertNil(item.average)
        XCTAssertEqual(item.currentRound, .success)
    }

    func testCFSMStatusUsesLastUpdatedWithinFiveMinutes() throws {
        let engine = try cfsm()
        let now = Date(timeIntervalSince1970: 1_800_000_040)
        let statuses = try engine.statuses(from: json(engine, "cfsm-servers"), now: now)

        let hk = try XCTUnwrap(statuses["11111111-1111-4111-8111-111111111111"])
        XCTAssertTrue(hk.online, "40 秒前上报")
        XCTAssertEqual(hk.latencies?.map(\.id), ["ct"])
        XCTAssertEqual(hk.latencies?.first?.latest, 40)
        XCTAssertNil(hk.latencies?.first?.failurePercent)
        XCTAssertEqual(try XCTUnwrap(hk.sampledAt).timeIntervalSince1970, 1_800_000_000, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(hk.metrics.cpuPercent), 1.25, accuracy: 0.001)
        XCTAssertEqual(hk.metrics.memUsed, 300 * 1_048_576)
        XCTAssertEqual(hk.metrics.memTotal, 1_024 * 1_048_576)
        XCTAssertEqual(hk.metrics.diskUsed, 8_192 * 1_048_576)
        XCTAssertEqual(hk.metrics.swapUsed, 16 * 1_048_576)
        XCTAssertEqual(hk.metrics.netInRate, 4_000, "网速已是 B/s")
        XCTAssertEqual(hk.metrics.netOutRate, 3_000)
        XCTAssertEqual(hk.metrics.netTotalIn, 10_000_000_000)
        XCTAssertEqual(hk.metrics.processCount, 100)
        XCTAssertEqual(hk.metrics.connectionCount, 7, "tcp 与 udp 相加")
        XCTAssertNil(hk.metrics.load1, "load_avg 是整段文字，暂不解析")

        let us = try XCTUnwrap(statuses["22222222-2222-4222-8222-222222222222"])
        XCTAssertFalse(us.online, "15 分钟没上报算离线")
        XCTAssertEqual(Double(try XCTUnwrap(us.metrics.memUsed)), 288.5 * 1_048_576, accuracy: 1_048_576 * 0.001, "内存可能带小数")

        let fresh = try XCTUnwrap(statuses["33333333-3333-4333-8333-333333333333"])
        XCTAssertFalse(fresh.online, "从未上报")
        XCTAssertNil(fresh.sampledAt)
        XCTAssertNil(fresh.metrics.cpuPercent)
    }

    func testCFSMHistoryIsTopLevelArrayInMilliseconds() throws {
        let engine = try cfsm()
        let points = try engine.history(from: json(engine, "cfsm-history"))
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(try XCTUnwrap(points.first).date.timeIntervalSince1970, 1_799_996_400, accuracy: 0.001)
        XCTAssertEqual(points.first?.metrics.memUsed, 300 * 1_048_576)
        XCTAssertEqual(points.first?.metrics.netInRate, 3_900)
        XCTAssertEqual(try engine.history(from: [Any]()).count, 0)

        let request = try engine.request("history", baseURL: base, nodeID: "abc", hours: 6)
        let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.path, "/api/history/all")
        XCTAssertEqual(Set(components.queryItems ?? []), [URLQueryItem(name: "id", value: "abc"), URLQueryItem(name: "hours", value: "6")])
    }

    func testPlanFieldsFromAllThreeProbes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_040)
        let gb: Int64 = 1_073_741_824

        // CF-Server-Monitor：价格是文字，流量上限按 GB 填，用开机时间算运行时长。
        let cfsm = try cfsm()
        let object = try json(cfsm, "cfsm-servers")
        let hk = try XCTUnwrap(cfsm.nodes(from: object).first)
        let plan = try XCTUnwrap(hk.plan)
        XCTAssertEqual(plan.price, 99)
        XCTAssertEqual(plan.currency, "¥")
        XCTAssertEqual(plan.cycle, .months(12))
        XCTAssertEqual(plan.trafficLimit, 500 * gb)
        XCTAssertEqual(plan.trafficMode, .sum)
        XCTAssertEqual(plan.trafficResetDay, 1)
        let expiry = try XCTUnwrap(plan.expiresAt)
        XCTAssertEqual(Calendar.current.dateComponents([.year, .month, .day], from: expiry), DateComponents(year: 2030, month: 1, day: 1))
        XCTAssertEqual(hk.tags, ["vps", "中转"])
        XCTAssertEqual(hk.arch, "amd64")
        XCTAssertNil(try cfsm.nodes(from: object)[1].plan, "价格、到期、上限都没填")
        let status = try XCTUnwrap(cfsm.statuses(from: object, now: now)[hk.id])
        XCTAssertEqual(status.metrics.trafficIn, 30_000_000_000)
        XCTAssertEqual(status.metrics.trafficOut, 20_000_000_000)
        XCTAssertEqual(status.metrics.uptime, Int64(now.timeIntervalSince1970 - 1_799_000_000))

        // Komari：周期是天数，上限是字节，已用流量取累计值。
        let komari = try komari()
        let komariNode: [String: Any] = [
            "uuid": "k1", "name": "k", "virtualization": "kvm", "arch": "amd64", "tags": "中转;香港",
            "public_remark": "公开备注\n", "price": 5, "currency": "$", "billing_cycle": 30,
            "expired_at": "2026-12-01T00:00:00Z", "traffic_limit": 4 * 1_099_511_627_776, "traffic_limit_type": "max",
        ]
        let node = try XCTUnwrap(komari.nodes(from: ["data": [komariNode]]).first)
        XCTAssertEqual(node.virtualization, "kvm")
        XCTAssertEqual(node.tags, ["中转", "香港"])
        XCTAssertEqual(node.remark, "公开备注")
        XCTAssertEqual(node.plan?.cycle, .months(1))
        XCTAssertEqual(node.plan?.trafficMode, .max)
        XCTAssertNotNil(node.plan?.expiresAt)
        let unset = try XCTUnwrap(komari.nodes(from: json(komari, "komari-nodes")).first)
        XCTAssertNil(unset.plan, "Komari 默认价格 0、周期 0、上限 0，都算未填")
        let komariStatus = try komari.statuses(from: ["result": ["k1": ["client": "k1", "online": true, "net_total_down": 10, "net_total_up": 20]]])
        XCTAssertEqual(komariStatus["k1"]?.metrics.trafficIn, 10)
        XCTAssertEqual(komariStatus["k1"]?.metrics.trafficOut, 20)

        // 极简探针：到期只有日期，币种是三字母，本月流量在节点顶层。
        let monitor = try monitor()
        let monitorNode: [String: Any] = [
            "id": 7, "name": "m", "virt": "kvm", "arch": "x86_64", "public_remark": "", "price": 10, "currency": "USD",
            "billing_cycle": "yearly", "expires_at": "2027-07-21", "traffic_limit": 1_099_511_627_776, "traffic_mode": "up",
            "traffic_reset_day": 5, "online": true, "month_rx": 100, "month_tx": 200, "metrics": ["uptime": 60],
        ]
        let mNode = try XCTUnwrap(monitor.nodes(from: ["nodes": [monitorNode]]).first)
        XCTAssertEqual(mNode.virtualization, "kvm")
        XCTAssertNil(mNode.remark, "空备注不显示")
        XCTAssertEqual(mNode.plan?.cycle, .months(12))
        XCTAssertEqual(mNode.plan?.trafficMode, .up)
        XCTAssertEqual(mNode.plan?.trafficResetDay, 5)
        XCTAssertEqual(ProbePlanSummary(plan: mNode.plan, metrics: nil)?.price, "$10/年")
        let mStatus = try XCTUnwrap(monitor.statuses(from: ["nodes": [monitorNode]])["7"])
        XCTAssertEqual(mStatus.metrics.trafficOut, 200)
        XCTAssertEqual(mStatus.metrics.uptime, 60)
    }

    func testCFSMPreflightAndErrors() throws {
        let engine = try cfsm()
        XCTAssertNoThrow(try engine.runChecks(for: "version", object: json(engine, "cfsm-config")))
        XCTAssertThrowsError(try engine.runChecks(for: "version", object: ["is_public": false, "turnstile_enabled": false])) {
            XCTAssertEqual($0 as? ProbeFetchError, .privateSite)
        }
        XCTAssertThrowsError(try engine.runChecks(for: "version", object: ["is_public": true, "turnstile_enabled": true])) {
            XCTAssertEqual($0 as? ProbeFetchError, .humanVerification)
        }
        let cases: [(String, Int, ProbeFetchError)] = [
            (#"{"error":"Unauthorized","code":401}"#, 401, .privateSite),
            (#"{"error":"Turnstile verification failed","code":403}"#, 403, .humanVerification),
            (#"{"error":"Server not found","code":404}"#, 404, .nodeNotFound),
            (#"{"message":"databaseUpgradeRequired"}"#, 409, .unsupported),
        ]
        for (body, status, expected) in cases {
            XCTAssertThrowsError(try engine.json(from: Data(body.utf8), httpStatus: status)) {
                XCTAssertEqual($0 as? ProbeFetchError, expected, body)
            }
        }
    }

    func testJSONPathSupportsArraysDictionariesAndIndexes() {
        let root: [String: Any] = ["a": ["b": [["c": 1], ["c": 2]]], "m": ["y": ["v": 2], "x": ["v": 1]]]
        XCTAssertEqual(ProbeJSONPath.values("$.a.b[*].c", in: root).compactMap { ProbeJSONPath.number($0) }, [1, 2])
        XCTAssertEqual(ProbeJSONPath.number(ProbeJSONPath.first("$.a.b[1].c", in: root)), 2)
        XCTAssertEqual(ProbeJSONPath.values("$.m.*.v", in: root).compactMap { ProbeJSONPath.number($0) }, [1, 2], "字典按键排序")
        XCTAssertNil(ProbeJSONPath.parse("a.b"))
        XCTAssertTrue(ProbeJSONPath.values("$.missing[*]", in: root).isEmpty)
    }

    // MARK: - 辅助

    private func komari() throws -> ProbeAdapterEngine {
        try ProbeAdapterEngine(data: BuiltinAdapterLoader.data(named: "probe-adapter-komari"))
    }

    private func monitor() throws -> ProbeAdapterEngine {
        try ProbeAdapterEngine(data: BuiltinAdapterLoader.data(named: "probe-adapter-monitor"))
    }

    private func cfsm() throws -> ProbeAdapterEngine {
        try ProbeAdapterEngine(data: BuiltinAdapterLoader.data(named: "probe-adapter-cfsm"))
    }

    private func json(_ engine: ProbeAdapterEngine, _ name: String) throws -> Any {
        try engine.json(from: fixture(name), httpStatus: 200)
    }

    private func minimalSpec(path: String = "/api/list", version: Int = 1, itemsPath: String = "$.data[*]") -> Data {
        Data("""
        { "id": "t", "name": "t", "specVersion": \(version), "auth": { "type": "none" },
          "requests": { "list": { "method": "GET", "path": "\(path)" } },
          "nodes": { "request": "list", "items": "\(itemsPath)", "fields": { "id": "$.id" } },
          "status": { "request": "list", "items": "$.data[*]", "online": { "type": "bool", "path": "$.on" }, "fields": { "id": "$.id" } } }
        """.utf8)
    }

    private func fixture(_ name: String) throws -> Data {
        #if SWIFT_PACKAGE
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        #else
        let url = try XCTUnwrap(Bundle(for: ProbeAdapterEngineTests.self).url(forResource: name, withExtension: "json"))
        #endif
        return try Data(contentsOf: url)
    }
}

/// 读取 App 内置的适配器配置。SwiftPM 测试进程没有 App bundle，按源码路径读取同一个文件。
enum BuiltinAdapterLoader {
    static func data(named name: String) throws -> Data {
        if let url = Bundle.main.url(forResource: name, withExtension: "json") {
            return try Data(contentsOf: url)
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: repoRoot.appendingPathComponent("nodeseek/Resources/ProbeAdapters/\(name).json"))
    }
}
