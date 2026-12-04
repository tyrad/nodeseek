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
        let points = try await service.history(for: instance, nodeID: "node-1", hours: 1)
        XCTAssertEqual(points.first?.metrics.cpuPercent, 5)
    }

    func testSnapshotsAndHistoryUseTheKeyOfEachSelectedInstance() async throws {
        let first = makeInstance("private")
        let second = makeInstance("second")
        let keys = [first.id: "fixture-private-key", second.id: "fixture-second-key"]
        let service = makeService { keys[$0.id] }

        for (instance, cpu) in [(first, 14.5), (second, 27.25)] {
            let snapshot = try await service.snapshot(for: instance, reloadNodes: true)
            XCTAssertEqual(snapshot.statuses["node-1"]?.metrics.cpuPercent, cpu)
            let points = try await service.history(for: instance, nodeID: "node-1", hours: 1)
            XCTAssertEqual(points.first?.metrics.cpuPercent, cpu)
        }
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

private final class KomariURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }

        let result: (status: Int, body: String)
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let cpu: Double?
        switch (url.host, authorization) {
        case ("public.probe.test", nil): cpu = 5
        case ("private.probe.test", "Bearer fixture-private-key"): cpu = 14.5
        case ("private.probe.test", "Bearer fixture-replaced-key"): cpu = 38
        case ("second.probe.test", "Bearer fixture-second-key"): cpu = 27.25
        default: cpu = nil
        }
        switch (url.path, cpu, request.value(forHTTPHeaderField: "Cookie")) {
        case ("/api/public", _, nil):
            let isPrivate = url.host != "public.probe.test"
            result = (200, #"{"data":{"private_site":\#(isPrivate)}}"#)
        case ("/api/version", _, nil):
            result = (200, #"{"data":{"version":"1.6.1"}}"#)
        case ("/api/nodes", .some, nil):
            result = (200, #"{"data":[{"uuid":"node-1","name":"Test server"}]}"#)
        case ("/api/rpc2", .some(let cpu), nil):
            result = (200, #"{"result":{"node-1":{"client":"node-1","online":true,"cpu":\#(cpu)}}}"#)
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
