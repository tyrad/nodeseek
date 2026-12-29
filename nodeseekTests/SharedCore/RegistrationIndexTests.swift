import XCTest
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

// 固定回放周一、跨月同周和空号样例，独立于随版本更新的 App 索引。
enum RegistrationIndexFixture {
    static func url() throws -> URL {
        let name = "registration-index-2026-12-28"
        #if SWIFT_PACKAGE
        return try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        #else
        return try XCTUnwrap(Bundle(for: RegistrationIndexTests.self).url(forResource: name, withExtension: "json"))
        #endif
    }
}

final class RegistrationIndexTests: XCTestCase {
    private func fixture() throws -> Data {
        try Data(contentsOf: RegistrationIndexFixture.url())
    }

    func testBundledIndexDecodes() throws {
        #if SWIFT_PACKAGE
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("nodeseek/Resources/registration-index.json")
        #else
        let url = try XCTUnwrap(Bundle.main.url(forResource: "registration-index", withExtension: "json"))
        #endif
        _ = try RegistrationIndex(data: Data(contentsOf: url))
    }

    private func day(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value + "T00:00:00+08:00")!
    }

    func testBoundariesAndMonthIntersection() throws {
        let index = try RegistrationIndex(data: fixture())
        let now = day("2026-12-28")
        let expected: [Int: AccountAge] = [
            82461: .thisWeek, 82460: .lastWeek, 80444: .weeks(2), 79420: .weeks(3),
            69887: .months(3), 44479: .months(11), 17007: .joined(year: 2024, month: 6),
            5751: .joined(year: 2023, month: 6), 5752: .joined(year: 2023, month: 7)
        ]
        for (id, age) in expected {
            XCTAssertEqual(index.age(uid: id, on: now), age, "UID \(id)")
        }
        XCTAssertNil(index.age(uid: 0, on: now))
        XCTAssertNil(index.age(uid: 1, on: now.addingTimeInterval(-1)))
        XCTAssertEqual(index.age(uid: 44479, on: day("2026-12-31")), .joined(year: 2025, month: 12))
        XCTAssertEqual(index.age(uid: 82461, on: day("2027-01-04").addingTimeInterval(-1)), .thisWeek)
        XCTAssertEqual(index.age(uid: 82461, on: day("2027-01-04")), .lastWeek)
    }

    func testUnconfirmedUIDUsesNewestIndexedWeek() throws {
        // 样本最新一周从 2026-12-28（周一）开始。
        let index = try RegistrationIndex(data: fixture())
        let newer = index.maxUID + 1
        XCTAssertEqual(index.age(uid: newer, on: day("2026-12-28")), .thisWeek)
        XCTAssertEqual(index.age(uid: newer, on: day("2027-01-04").addingTimeInterval(-1)), .thisWeek)
        XCTAssertEqual(index.age(uid: newer, on: day("2027-01-04")), .recent)
        XCTAssertEqual(index.age(uid: newer, on: day("2027-01-11").addingTimeInterval(-1)), .recent)
        // 索引太久没更新时不猜；设备时间早于索引时也不显示。
        XCTAssertNil(index.age(uid: newer, on: day("2027-01-11")))
        XCTAssertNil(index.age(uid: newer, on: day("2028-01-01")))
        XCTAssertNil(index.age(uid: newer, on: day("2026-12-27")))
        // 已确认的编号不受影响。
        XCTAssertEqual(index.age(uid: index.maxUID, on: day("2027-01-04")), .lastWeek)
    }

    func testMonthEnds() {
        func age(_ created: String, _ today: String) -> AccountAge {
            RegistrationIndex.age(latest: day(created), today: day(today), weeks: 5)
        }
        XCTAssertEqual(age("2024-01-31", "2024-02-28"), .weeks(4))
        XCTAssertEqual(age("2024-01-31", "2024-02-29"), .months(1))
        XCTAssertEqual(age("2024-01-31", "2024-03-30"), .months(1))
        XCTAssertEqual(age("2024-02-29", "2025-02-28"), .joined(year: 2024, month: 2))
    }

    func testUncertainWeekAndInvalidData() throws {
        let source = String(decoding: try fixture(), as: UTF8.self)
        func replacing(_ from: String, _ to: String) throws -> RegistrationIndex {
            try RegistrationIndex(data: Data(source.replacingOccurrences(of: from, with: to).utf8))
        }
        let ambiguous = try replacing("82461,82461", "82460,82461")
        XCTAssertNil(ambiguous.age(uid: 82460, on: day("2026-12-28")))
        XCTAssertEqual(ambiguous.age(uid: 82460, on: day("2028-01-01")), .joined(year: 2026, month: 12))
        XCTAssertThrowsError(try replacing("82461,82461", "82462,82461"))
        XCTAssertThrowsError(try replacing("UTC+08:00", "UTC+00:00"))
        XCTAssertThrowsError(try replacing("2022-11-21", "2022-11-22"))
        XCTAssertThrowsError(try replacing("2022-12", "2023-01"))
        XCTAssertThrowsError(try replacing("82461,82461", "1,1"))
        XCTAssertThrowsError(try replacing("\"version\":1", "\"version\":2"))
        XCTAssertThrowsError(try RegistrationIndex(data: Data(count: RegistrationIndex.byteLimit + 1)))
        let current = try RegistrationIndex(data: fixture())
        XCTAssertTrue(try replacing("2026-12-28T", "2026-12-29T").supersedes(ambiguous))
        XCTAssertFalse(current.supersedes(current))
    }
}
