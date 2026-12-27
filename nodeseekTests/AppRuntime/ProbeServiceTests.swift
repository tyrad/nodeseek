import XCTest
@testable import nodeseek

final class ProbeServiceTests: XCTestCase {
    func testConnectsToPrivateKomariWithOnlyTheAPIKey() async throws {
        let service = makeService()
        let result = try await service.testConnection(
            baseURL: URL(string: "https://private.probe.test")!,
            adapterID: "komari",
            apiKey: "fixture-private-key"
        )

        XCTAssertEqual(result.version, "1.6.1")
        XCTAssertEqual(result.nodes.map(\.name), ["Test server"])
    }

    func testPrivateKomariDistinguishesMissingAndInvalidKeys() async {
        let service = makeService()
        let baseURL = URL(string: "https://private.probe.test")!
        let cases: [(String?, ProbeFetchError)] = [
            (nil, .privateSite),
            ("fixture-wrong-key", .unauthorized),
        ]
        for (key, expected) in cases {
            do {
                _ = try await service.testConnection(baseURL: baseURL, adapterID: "komari", apiKey: key)
                XCTFail("Private Komari should reject this connection")
            } catch {
                XCTAssertEqual(error as? ProbeFetchError, expected)
            }
        }
    }

    func testPublicKomariConnectsAndRefreshesWithoutAKey() async throws {
        let service = makeService()
        let instance = makeInstance("public")
        let result = try await service.testConnection(baseURL: instance.baseURL, adapterID: instance.adapterID)
        XCTAssertEqual(result.nodes.first?.id, "node-1")
        let snapshot = try await service.snapshot(for: instance, reloadNodes: true)
        XCTAssertEqual(snapshot.statuses["node-1"]?.metrics.cpuPercent, 5)
        XCTAssertEqual(snapshot.statuses["node-1"]?.latencies?.first?.latest, 22)
        XCTAssertEqual(snapshot.statuses["node-1"]?.latencies?.first?.type, "TCP")
        let points = try await service.history(for: instance, nodeID: "node-1", hours: 1)
        XCTAssertEqual(points.first?.metrics.cpuPercent, 5)
    }

    func testPingTasksRetryWithoutReloadingNodesAndOnlyClearOnSuccessfulEmptyList() async throws {
        let service = makeService()
        let instance = makeInstance("retry")
        KomariURLProtocol.pingResponses.set([
            (404, "{}"),
            (200, #"{"data":[{"id":1,"name":"HK","clients":["node-1"],"type":"tcp"}]}"#),
            (503, "{}"),
            (200, #"{"data":[{"id":1,"name":"HK","clients":["node-1"],"type":"http"}]}"#),
            (200, #"{"data":[]}"#),
        ])
        func reading(reload: Bool, include: Bool = true) async throws -> ProbeLatency {
            let snapshot = try await service.snapshot(for: instance, reloadNodes: reload, includePingTasks: include)
            return try XCTUnwrap(snapshot.statuses["node-1"]?.latencies?.first)
        }

        let first = try await reading(reload: false)
        XCTAssertEqual(first.latest, 22)
        XCTAssertNil(first.type)
        let retry = try await reading(reload: false)
        XCTAssertEqual(retry.type, "TCP")
        _ = try await reading(reload: true, include: false)
        _ = try await reading(reload: false)
        XCTAssertEqual(KomariURLProtocol.pingResponses.remaining, 3)

        let failed = try await reading(reload: true)
        XCTAssertEqual(failed.type, "TCP")
        let recovered = try await reading(reload: false)
        XCTAssertEqual(recovered.type, "HTTP")
        let cleared = try await reading(reload: true)
        XCTAssertNil(cleared.type)
        _ = try await reading(reload: false)
        XCTAssertEqual(KomariURLProtocol.pingResponses.remaining, 0)
    }

    func testSnapshotsAndHistoryUseTheKeyOfEachSelectedInstance() async throws {
        let first = makeInstance("private")
        let second = makeInstance("second")
        let keys = [first.id: "fixture-private-key", second.id: "fixture-second-key"]
        let service = makeService { keys[$0.id] }

        for (instance, cpu) in [(first, 14.5), (second, 27.25)] {
            let snapshot = try await service.snapshot(for: instance, reloadNodes: true)
            XCTAssertEqual(snapshot.statuses["node-1"]?.metrics.cpuPercent, cpu)
            XCTAssertEqual(snapshot.statuses["node-1"]?.latencies?.first?.type, "TCP")
            let points = try await service.history(for: instance, nodeID: "node-1", hours: 1)
            XCTAssertEqual(points.first?.metrics.cpuPercent, cpu)
        }
    }

    func testCFSMUsesOneServersRequestForNodeAndWidgetLatency() async throws {
        let service = makeService()
        let instance = ProbeInstance(name: "CF", baseURL: URL(string: "https://cf.probe.test")!, adapterID: "cfsm")
        func response(cpu: Int, ping: Int, time: Int64) -> String {
            """
            {
              "servers":[{"id":"a","name":"HK","last_updated":1800000000000,"cpu":12,"ping_cu":32,"loss_cu":0,"ping_mode":"tcp"}],
              "sysConfig":{"custom_cu_name":"广东联通"},
              "latestReportUpdates":[{"serverId":"a","samples":[{"ts":\(time),"data":{"cpu":\(cpu),"ping_cu":\(ping)}}]}]
            }
            """
        }
        KomariURLProtocol.serverResponses.set([
            (200, response(cpu: 14, ping: 35, time: 1_800_000_002_000)),
            (200, response(cpu: 18, ping: 40, time: 1_800_000_004_000))
        ])
        for (include, cpu, ping) in [(true, 14.0, 35.0), (false, 18.0, 40.0)] {
            let snapshot = try await service.snapshot(for: instance, reloadNodes: true, includePingTasks: include)
            XCTAssertNil(snapshot.pingTasks)
            XCTAssertEqual(snapshot.nodes.map(\.name), ["HK"])
            XCTAssertEqual(snapshot.statuses["a"]?.metrics.cpuPercent, cpu)
            XCTAssertEqual(snapshot.statuses["a"]?.latencies?.first?.name, "广东联通")
            XCTAssertEqual(snapshot.statuses["a"]?.latencies?.first?.latest, ping)
        }
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 0)
    }

    func testChangedKeyDoesNotReusePreviouslyAuthorizedHistory() async throws {
        let instance = makeInstance("private")
        let key = TestAPIKey()
        let service = makeService { _ in key.value }
        let original = try await service.history(for: instance, nodeID: "node-1", hours: 1)
        XCTAssertEqual(original.first?.metrics.cpuPercent, 14.5)

        key.value = "fixture-replaced-key"
        let updated = try await service.history(for: instance, nodeID: "node-1", hours: 1)
        XCTAssertEqual(updated.first?.metrics.cpuPercent, 38)

        key.value = nil
        do {
            _ = try await service.history(for: instance, nodeID: "node-1", hours: 1)
            XCTFail("Clearing the key should require a new request")
        } catch {
            XCTAssertEqual(error as? ProbeFetchError, .privateSite)
        }
    }

    private func makeInstance(_ host: String) -> ProbeInstance {
        ProbeInstance(name: host, baseURL: URL(string: "https://\(host).probe.test")!, adapterID: "komari")
    }

    func testNezhaPATNeverFallsBackAndStopsAfterRevocation() async throws {
        var instance = ProbeInstance(name: "NZ", baseURL: URL(string: "https://nz.probe.test")!, adapterID: "nezha")
        instance.authMode = .token
        instance.configurationID = UUID()
        defer { instance.nezhaFailure = nil }
        let key = TestAPIKey()
        key.value = nil
        let service = makeService { _ in key.value }
        KomariURLProtocol.serverResponses.set([
            (200, #"{"success":true,"data":[{"id":1,"name":"HK","state":{"cpu":31}}]}"#),
            (200, #"{"success":false,"error":"ApiErrorUnauthorized"}"#),
            (500, "{}")
        ])
        func failure(_ expected: ProbeFetchError) async {
            do {
                _ = try await service.snapshot(for: instance, reloadNodes: false, includePingTasks: false)
                XCTFail("Unexpected success")
            } catch { XCTAssertEqual(error as? ProbeFetchError, expected) }
        }
        await failure(.credentialUnavailable)
        key.value = "nzp_short"
        await failure(.unauthorized)
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 3)
        key.value = "nzp_" + String(repeating: "a", count: 32)
        let snapshot = try await service.snapshot(for: instance, reloadNodes: false, includePingTasks: false)
        XCTAssertEqual(snapshot.statuses["1"]?.metrics.cpuPercent, 31)
        await failure(.unauthorized)
        await failure(.unauthorized)
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 1)
    }

    func testNezhaLimitsServiceQueriesAndHandlesOptionalScopes() async throws {
        var instance = ProbeInstance(name: "NZ", baseURL: URL(string: "https://nz.probe.test")!, adapterID: "nezha")
        instance.authMode = .token
        instance.configurationID = UUID()
        defer { instance.nezhaFailure = nil }
        let service = makeService { _ in "nzp_" + String(repeating: "a", count: 32) }
        let live = #"{"success":true,"data":[{"id":1,"name":"HK","state":{"cpu":31}}]}"#
        KomariURLProtocol.serverResponses.set([
            (200, live),
            (200, #"{"success":true,"data":{"services":{"7":{"service_name":"HK"},"8":{"service_name":"SG","display_index":1}}}}"#),
            (200, live),
            (403, "{}"),
            (200, live),
            (401, "{}"),
        ])
        let initial = try await service.snapshot(for: instance, reloadNodes: true)
        XCTAssertEqual(initial.nezhaCatalog?.tasks.map(\.name), ["SG", "HK"])
        _ = try await service.snapshot(for: instance, reloadNodes: false)
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 3)
        let delays = try await service.latencies(for: instance, nodeID: "1")
        XCTAssertTrue(delays.isEmpty)
        XCTAssertNil(instance.nezhaFailure)
        do {
            _ = try await service.snapshot(for: instance, reloadNodes: true)
            XCTFail("401 on an optional endpoint should pause requests")
        } catch { XCTAssertEqual(error as? ProbeFetchError, .unauthorized) }
        XCTAssertEqual(instance.nezhaFailure, .unauthorized)
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 0)
    }

    func testNezhaOnlyUsesOptionalScopesAfterCurrentInventoryAndDropsDeletedNode() async throws {
        var panel = ProbeInstance(name: "NZ", baseURL: URL(string: "https://nz.probe.test")!, adapterID: "nezha")
        panel.authMode = .token
        panel.configurationID = UUID()
        defer { panel.nezhaFailure = nil }
        let service = makeService { _ in "nzp_" + String(repeating: "a", count: 32) }
        let stamp = Int(Date().addingTimeInterval(-10).timeIntervalSince1970 * 1000)
        KomariURLProtocol.serverResponses.set([
            (200, #"{"success":true,"data":[{"id":1,"name":"HK","state":{}}]}"#),
            (200, #"{"success":true,"data":{"config":{},"tsdb_enabled":true}}"#),
            (200, #"{"success":true,"data":{"server_id":1,"metric":"cpu","data_points":[{"ts":\#(stamp),"value":42}]}}"#),
            (200, #"{"success":true,"data":[]}"#),
            (403, #"{"error":"ApiErrorForbidden"}"#)
        ])
        let premature = try await service.history(for: panel, nodeID: "1", hours: 1)
        XCTAssertTrue(premature.isEmpty)
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 5)
        _ = try await service.snapshot(for: panel, reloadNodes: true, includePingTasks: false)
        let history = try await service.history(for: panel, nodeID: "1", hours: 1)
        XCTAssertEqual(history.map(\.metrics.cpuPercent), [42])
        _ = try await service.snapshot(for: panel, reloadNodes: true, includePingTasks: false)
        let afterRemoval = try await service.history(for: panel, nodeID: "1", hours: 1)
        XCTAssertTrue(afterRemoval.isEmpty)
        for _ in 0..<2 {
            do {
                _ = try await service.snapshot(for: panel, reloadNodes: false, includePingTasks: false)
                XCTFail("Missing inventory permission")
            } catch { XCTAssertEqual(error as? ProbeFetchError, .forbidden) }
        }
        XCTAssertEqual(KomariURLProtocol.serverResponses.remaining, 0)
    }

    private func makeService(
        apiKeyForInstance: @escaping @Sendable (ProbeInstance) throws -> String? = { _ in nil }
    ) -> ProbeService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KomariURLProtocol.self]
        return ProbeService(session: URLSession(configuration: configuration), apiKeyForInstance: apiKeyForInstance)
    }
}

private final class TestAPIKey: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: String? = "fixture-private-key"

    var value: String? {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}

private final class PingResponses: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(Int, String)] = []

    var remaining: Int { lock.withLock { responses.count } }

    func set(_ responses: [(Int, String)]) {
        lock.withLock { self.responses = responses }
    }

    func next() -> (Int, String) {
        lock.withLock {
            guard !responses.isEmpty else {
                XCTFail("意外请求了任务清单")
                return (500, "{}")
            }
            return responses.removeFirst()
        }
    }
}

private final class KomariURLProtocol: URLProtocol, @unchecked Sendable {
    static let pingResponses = PingResponses()
    static let serverResponses = PingResponses()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }

        let result: (status: Int, body: String)
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let cpu: Double?
        switch (url.host, authorization) {
        case ("public.probe.test", nil), ("retry.probe.test", nil): cpu = 5
        case ("private.probe.test", "Bearer fixture-private-key"): cpu = 14.5
        case ("private.probe.test", "Bearer fixture-replaced-key"): cpu = 38
        case ("second.probe.test", "Bearer fixture-second-key"): cpu = 27.25
        default: cpu = nil
        }
        switch (url.path, cpu, request.value(forHTTPHeaderField: "Cookie")) {
        case (_, _, nil) where url.host == "nz.probe.test":
            XCTAssertEqual(authorization, "Bearer nzp_" + String(repeating: "a", count: 32))
            result = Self.serverResponses.next()
        case ("/api/servers", _, nil) where url.host == "cf.probe.test" && authorization == nil:
            result = Self.serverResponses.next()
        case ("/api/public", _, nil):
            let isPrivate = url.host != "public.probe.test"
            result = (200, #"{"data":{"private_site":\#(isPrivate)}}"#)
        case ("/api/version", _, nil):
            result = (200, #"{"data":{"version":"1.6.1"}}"#)
        case ("/api/nodes", .some, nil):
            result = (200, #"{"data":[{"uuid":"node-1","name":"Test server"}]}"#)
        case ("/api/task/ping", .some, nil) where url.host == "retry.probe.test":
            result = Self.pingResponses.next()
        case ("/api/task/ping", .some, nil):
            result = (200, #"{"data":[{"id":1,"name":"HK","clients":["node-1"],"type":"tcp"}]}"#)
        case ("/api/rpc2", .some(let cpu), nil):
            result = (200, #"{"result":{"node-1":{"client":"node-1","online":true,"cpu":\#(cpu),"ping":{"1":{"name":"HK","latest":22,"avg":24,"loss":0}}}}}"#)
        case ("/api/records/load", .some(let cpu), nil):
            result = (200, #"{"data":{"records":[{"time":"2026-12-04T00:00:00Z","cpu":\#(cpu)}]}}"#)
        default:
            result = (401, #"{"status":"error","message":"Private site is enabled, please login first."}"#)
        }
        let response = HTTPURLResponse(url: url, statusCode: result.status, httpVersion: nil, headerFields: nil)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data(result.body.utf8))
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
