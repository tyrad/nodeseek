import XCTest
@testable import nodeseek

@MainActor
final class RegistrationIndexStoreTests: XCTestCase {
    private final class Clock {
        var date = Date()
        func now() -> Date { date }
    }

    private actor Server {
        var requests: [URLRequest] = []
        let body: Data

        init(body: Data) { self.body = body }

        func load(_ request: URLRequest, statusCode: Int? = nil) throws -> (Data, URLResponse) {
            requests.append(request)
            let status = statusCode ?? (request.value(forHTTPHeaderField: "If-None-Match") == nil ? 200 : 304)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["ETag": "\"snapshot\""])!
            return (status == 304 ? Data() : body, response)
        }
    }

    func testOptInSharedRefreshAndConditionalCache() async throws {
        let suite = "test.accountAge.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let seed = try RegistrationIndexFixture.url()
        let clock = Clock()
        let server = try Server(body: Data(contentsOf: seed))
        let store = RegistrationIndexStore(defaults: defaults, seed: seed, file: file, now: clock.now) {
            try await server.load($0)
        }
        XCTAssertFalse(RegistrationIndexStore.isEnabled(in: defaults))
        XCTAssertFalse(store.enabled)
        store.becameActive()
        XCTAssertNil(store.refresh)
        XCTAssertNil(store.index)

        store.setEnabled(true)
        XCTAssertTrue(RegistrationIndexStore.isEnabled(in: defaults))
        store.becameActive()
        await store.refresh?.value
        let index = try XCTUnwrap(store.index)
        for id in 1...100 { _ = index.age(uid: id, on: index.updatedAt) }
        clock.date.addTimeInterval(86400 - 1)
        store.becameActive()
        await store.refresh?.value
        let first = await server.requests
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.url?.absoluteString, "https://ns-ruling.mistj.dev/v1/registration-index")
        XCTAssertEqual(first.first?.httpShouldHandleCookies, false)
        XCTAssertNil(first.first?.value(forHTTPHeaderField: "If-None-Match"))

        clock.date.addTimeInterval(1)
        let restarted = RegistrationIndexStore(defaults: defaults, seed: nil, file: file, now: clock.now) {
            try await server.load($0)
        }
        restarted.becameActive()
        await restarted.refresh?.value
        // 304 同样从本次成功检查起再等 24 小时。
        clock.date.addTimeInterval(86400 - 1)
        restarted.becameActive()
        await restarted.refresh?.value
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"snapshot\"")
        XCTAssertEqual(restarted.index, index)
        restarted.setEnabled(false)
        XCTAssertNil(restarted.index)
        XCTAssertFalse(RegistrationIndexStore(defaults: defaults).enabled)
        store.setEnabled(false)
    }

    func testInvalidCacheAndNetworkFallback() async throws {
        let suite = "test.accountAge.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        try Data("{}".utf8).write(to: file)
        let clock = Clock()
        let seed = try RegistrationIndexFixture.url()
        let store = RegistrationIndexStore(defaults: defaults, seed: seed, file: file, now: clock.now) { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            throw URLError(.notConnectedToInternet)
        }
        store.setEnabled(true)
        await store.refresh?.value
        XCTAssertNotNil(store.index)
        store.setEnabled(false)
        let server = try Server(body: Data(contentsOf: seed))
        let restarted = RegistrationIndexStore(defaults: defaults, seed: nil, file: file, now: clock.now) {
            try await server.load($0)
        }
        clock.date.addTimeInterval(3599)
        restarted.setEnabled(true)
        await restarted.refresh?.value
        XCTAssertNil(restarted.index)
        let beforeRetry = await server.requests.count
        XCTAssertEqual(beforeRetry, 0)
        clock.date.addTimeInterval(1)
        restarted.becameActive()
        await restarted.refresh?.value
        XCTAssertNotNil(restarted.index)
        let afterRetry = await server.requests.count
        XCTAssertEqual(afterRetry, 1)
        restarted.setEnabled(false)
    }

    func testCancellationAllowsImmediateReopen() async throws {
        let suite = "test.accountAge.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seed = try RegistrationIndexFixture.url()
        let server = try Server(body: Data(contentsOf: seed))
        let started = expectation(description: "已发出第一次请求")
        let store = RegistrationIndexStore(defaults: defaults, seed: nil, file: nil, loader: { request in
            let response = try await server.load(request)
            if await server.requests.count == 1 {
                started.fulfill()
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
            return response
        })
        store.setEnabled(true)
        let task = try XCTUnwrap(store.refresh)
        await fulfillment(of: [started], timeout: 3)
        store.setEnabled(false)
        XCTAssertTrue(task.isCancelled)
        XCTAssertNil(store.index)
        store.setEnabled(true)
        await task.value
        await store.refresh?.value
        let count = await server.requests.count
        XCTAssertEqual(count, 2)
        XCTAssertNotNil(store.index)
        store.setEnabled(false)
    }

    func testRejectedResponsesUseFailureDelay() async throws {
        let seed = try RegistrationIndexFixture.url()
        let old = try String(contentsOf: seed, encoding: .utf8)
            .replacingOccurrences(of: "2026-12-28T22:28:28", with: "2026-12-28T22:28:27")
        for (status, data) in [(304, Data()), (503, Data()), (200, Data("{}".utf8)), (200, Data(old.utf8))] {
            let suite = "test.accountAge.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let clock = Clock()
            let server = Server(body: data)
            let store = RegistrationIndexStore(defaults: defaults, seed: seed, file: nil, now: clock.now) {
                try await server.load($0, statusCode: status)
            }
            store.setEnabled(true)
            await store.refresh?.value
            clock.date.addTimeInterval(3599)
            store.becameActive()
            await store.refresh?.value
            let first = await server.requests.count
            XCTAssertEqual(first, 1)
            clock.date.addTimeInterval(1)
            store.becameActive()
            await store.refresh?.value
            let second = await server.requests.count
            XCTAssertEqual(second, 2)
            XCTAssertEqual(store.index, try RegistrationIndex(data: Data(contentsOf: seed)))
            store.setEnabled(false)
        }
    }

    func testUnwritableCacheStillUsesNewIndex() async throws {
        let suite = "test.accountAge.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        // 父路径是普通文件，缓存目录建不出来。
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: blocker)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: blocker)
        }
        let body = try Data(contentsOf: RegistrationIndexFixture.url())
        let store = RegistrationIndexStore(defaults: defaults, seed: nil, file: blocker.appendingPathComponent("index.cache"), loader: { request in
            (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "\"new\""])!)
        })
        store.setEnabled(true)
        await store.refresh?.value
        XCTAssertEqual(store.index, try RegistrationIndex(data: body))
        store.setEnabled(false)
    }
}
