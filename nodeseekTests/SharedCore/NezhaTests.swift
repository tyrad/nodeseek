import XCTest
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

final class NezhaTests: XCTestCase {
    func testBadFramesZeroDateAndImplausibleFutureTime() throws {
        let engine = try ProbeAdapterEngine(data: BuiltinAdapterLoader.data(named: "probe-adapter-nezha"))
        func parse(_ body: String) throws -> [String: ProbeStatus] {
            try engine.statuses(from: engine.json(from: Data(body.utf8), httpStatus: 200))
        }
        for invalid in [#"{"online":3}"#, #"{"now":1234,"servers":[]}"#, #"{"now":1704067200000,"servers":false}"#,
                        #"{"now":1704067200000,"servers":[{"id":false}]}"#] {
            XCTAssertThrowsError(try parse(invalid))
        }
        XCTAssertTrue(try parse(#"{"now":1704067200000,"online":4}"#).isEmpty)
        let list = try parse("""
        {"now":1704067200000,"servers":[{"id":3,"name":"Empty","last_active":"0001-01-01T00:00:00Z"},
           {"id":4,"name":"Future","last_active":"2025-01-01T00:00:00Z"}]}
        """)
        XCTAssertNil(list["3"]?.sampledAt)
        XCTAssertNil(list["3"]?.metrics.cpuPercent)
        XCTAssertEqual(list["4"]?.online, false)
        XCTAssertNil(list["4"]?.sampledAt)
    }

    func testIntervalsPairByIndexAndNeverInferLoss() throws {
        let now = Date(timeIntervalSince1970: 1704067200)
        let generation = UUID()
        let rows: [[String: Any]] = [
            ["monitor_id": 3, "server_id": 1, "monitor_name": "HK",
             "created_at": [1704067199000, 1704067198000, 1704067198000, 1704067200000, 1500000000000, 1704067197000],
             "avg_delay": [31, 10, 9, 0, 123, NSNull(), 80]],
            ["monitor_id": 4, "server_id": 1, "monitor_name": "JP", "created_at": [1704067199000], "avg_delay": [0]],
            ["monitor_id": 3, "server_id": 2, "monitor_name": "Other"]
        ]
        let values = try NezhaPayload.intervals(rows, nodeID: "1", generation: generation, now: now)
        XCTAssertEqual(values.map(\.name), ["HK", "JP"])
        XCTAssertEqual(values.first?.latest, 31)
        XCTAssertEqual(values.first?.average, 20)
        XCTAssertNil(values.first?.failurePercent)
        XCTAssertNil(values.last?.latest)
        XCTAssertEqual(values.last?.hasFailed, false)
        XCTAssertTrue(values.first?.id.contains(generation.uuidString) == true)
        let cpu = try NezhaPayload.cpu(["server_id": 1, "metric": "cpu", "data_points": [
            ["ts": 1704067199000, "value": 0], ["ts": 1704067199, "value": 95]]], nodeID: "1", now: now)
        XCTAssertEqual(cpu.map(\.date), [now.addingTimeInterval(-1)])
        XCTAssertEqual(cpu.first?.metrics.cpuPercent, 0)
    }

    func testPublicFrameUsesServerClockAndOrder() throws {
        let engine = try ProbeAdapterEngine(data: BuiltinAdapterLoader.data(named: "probe-adapter-nezha"))
        let json = """
        {"now":1704067230000,"online":72,"servers":[
          {"id":9007199254740993,"name":"Z","country_code":"hk","last_active":"2024-01-01T00:00:00Z",
           "host":{"cpu":["x86"],"mem_total":100},"state":{"mem_used":25,"net_in_speed":1024}},
          {"id":2,"name":"A","last_active":"2023-12-31T23:59:59Z","state":{"cpu":12.5}}
        ]}
        """
        let obj = try engine.json(from: Data(json.utf8), httpStatus: 200)
        let nodes = try engine.nodes(from: obj)
        let states = try engine.statuses(from: obj)
        XCTAssertEqual(ProbeServer.merge(nodes: nodes, statuses: states).map(\.node.name), ["Z","A"])
        XCTAssertNil(nodes.first?.cpuCores)
        XCTAssertEqual(nodes.first?.region, "hk")
        let first = try XCTUnwrap(states["9007199254740993"])
        XCTAssertTrue(first.online)
        XCTAssertEqual(first.metrics.memPercent, 25)
        XCTAssertEqual(first.metrics.cpuPercent, 0)
        XCTAssertEqual(first.metrics.netInRate, 1024)
        XCTAssertEqual(states["2"]?.online, false)
    }
}
