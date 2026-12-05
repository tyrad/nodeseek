import Foundation
import Testing
@testable import nodeseek

@MainActor
struct CheckInLedgerTests {
    let date = Date(timeIntervalSince1970: 1_796_169_600)

    func record(_ balance: Int, stamp: String = "2026-12-01T16:05:00.000Z", reward: Bool = true) -> UserCreditRecord {
        UserCreditRecord(diff: 5, balance: balance, reason: reward ? "签到收益5个鸡腿" : "其他收益", createdAt: stamp)
    }

    @Test func sameDayRewardsAndUTCBoundary() throws {
        let month = CheckInLedger.calendar.dateInterval(of: .month, for: try #require(NodeSeekUserContentClient.parseDate("2026-12-02T00:00:00Z")))!
        let now = month.start.addingTimeInterval(86400 * 3)
        let rows = [record(15), record(15), record(10, reward: false), record(5, stamp: "2026-11-30T16:01:00Z")]
        var ledger = CheckInLedger()
        try ledger.accept(.init(records: rows, total: 4), number: 1, at: now)
        let days = ledger.buckets(in: month, yearly: false, now: now)
        #expect(days.map(\.sum) == [5, 10, 0, 0])
        #expect(days[1].records.count == 2)
        #expect(days.allSatisfy { $0.complete })
        let year = CheckInLedger.calendar.dateInterval(of: .year, for: now)!
        #expect(ledger.buckets(in: year, yearly: true, now: now).last?.sum == 15)
    }

    @Test func prependedTransactionAndPartialPageOverlap() throws {
        var ledger = CheckInLedger()
        let rows = (1...43).reversed().map { record($0) }
        try ledger.accept(.init(records: Array(rows[1...20]), total: 42), number: 1, at: date)
        try ledger.accept(.init(records: Array(rows[21...40]), total: 42), number: 2, at: date)
        try ledger.accept(.init(records: Array(rows.prefix(20)), total: 43), number: 1, at: date)
        #expect(ledger.entries.count == 41)
        try ledger.accept(.init(records: Array(rows.suffix(3)), total: 43), number: 3, at: date)
        #expect(ledger.entries.map(\.balance) == rows.map(\.balance))
        #expect(ledger.reachedEnd)
    }

    @Test func partialHistoryDoesNotFillUnknownDays() throws {
        let now = try #require(NodeSeekUserContentClient.parseDate("2026-12-04T00:00:00Z"))
        let month = CheckInLedger.calendar.dateInterval(of: .month, for: now)!
        var ledger = CheckInLedger()
        try ledger.accept(.init(records: Array(repeating: record(10), count: 20), total: 21), number: 1, at: now)
        let buckets = ledger.buckets(in: month, yearly: false, now: now)
        #expect(buckets.count == 3)
        #expect(buckets.first?.complete == false)
        #expect(!ledger.covers(month.start))
        #expect(throws: CheckInLedger.PagingError.self) {
            try ledger.accept(.init(records: [record(6), record(5)], total: 22), number: 2, at: now)
        }
        #expect(ledger.entries.count == 20)
    }

    @Test func rateLimitSupportsBothHeaderFormatsAndFallback() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(CreditRateLimit(header: "27", now: now).until.timeIntervalSince(now) == 27)
        #expect(CreditRateLimit(header: "Thu, 01 Jan 1970 00:01:13 GMT", now: now).until.timeIntervalSince(now) == 73)
        #expect(CreditRateLimit(header: nil, now: now).until.timeIntervalSince(now) == 60)
    }
}

extension CheckInLedgerTests {
    @Test func batchStopsAtThreeAndCooldownSurvivesReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let identity = CheckInIdentity(uid: 73, session: UUID())
        var requests: [Int] = []
        func makeModel() -> CheckInStatisticsModel {
            CheckInStatisticsModel(identity: identity, cacheDirectory: directory, fetchPage: { page in
                requests.append(page)
                if page == 4 { throw CreditRateLimit(header: "75") }
                return UserCreditPage(records: Array(repeating: record(100), count: 20), total: 100)
            }, activeIdentity: { identity })
        }
        let model = makeModel()
        await model.load(since: .distantPast, onOpen: true)
        #expect(requests == [1, 2, 3])
        await model.load(since: .distantPast)
        #expect(model.ledger.entries.count == 60)
        let reopened = makeModel()
        await reopened.load(since: .distantPast, onOpen: true)
        #expect(reopened.ledger.cooldown != nil)
        #expect(reopened.ledger.entries.count == 60)
        #expect(requests == [1, 2, 3, 4])
    }

    @Test func switchedSessionCannotWriteReturnedPage() async {
        let identity = CheckInIdentity(uid: 19, session: UUID())
        var active: CheckInIdentity? = identity
        let model = CheckInStatisticsModel(identity: identity, cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fetchPage: { _ in
            active = nil
            return UserCreditPage(records: [record(8)], total: 1)
        }, activeIdentity: { active })
        await model.load(since: .distantPast)
        #expect(model.ledger.total == nil)
    }
}

extension CheckInLedgerTests {
    @Test func reopeningAndLoadingPreviousMonthReusesPagesOnDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let identity = CheckInIdentity(uid: 98712, session: UUID())
        let current = try #require(NodeSeekUserContentClient.parseDate("2026-03-01T00:00:00+08:00"))
        let previous = try #require(NodeSeekUserContentClient.parseDate("2026-02-01T00:00:00+08:00"))
        let rows = (0..<55).map { index in
            let stamp = index < 15 ? "2026-03-02T00:00:00Z" : (index < 43 ? "2026-02-02T00:00:00Z" : "2026-01-02T00:00:00Z")
            return record(550-index, stamp: stamp)
        }
        var now = current.addingTimeInterval(3 * 86400 + 3600)
        var requests: [Int] = []
        func open() -> CheckInStatisticsModel {
            CheckInStatisticsModel(identity: identity, cacheDirectory: directory, clock: { now }, fetchPage: { page in
                requests.append(page)
                return UserCreditPage(records: Array(rows.dropFirst((page-1)*20).prefix(20)), total: rows.count)
            }, activeIdentity: { identity })
        }
        await open().load(since: current, onOpen: true)
        #expect(requests == [1])
        now.addTimeInterval(6 * 3600)
        let reopened = open()
        await reopened.load(since: current, onOpen: true)
        #expect(requests == [1])
        await reopened.load(since: previous, before: current)
        #expect(requests == [1, 2, 3])
        let offline = open()
        await offline.load(since: previous, before: current)
        #expect(requests == [1, 2, 3])
        #expect(offline.ledger.entries.count == 55)
        now.addTimeInterval(86400)
        await offline.load(since: previous, before: current)
        #expect(requests == [1, 2, 3])
        await offline.load(since: current, onOpen: true)
        #expect(requests == [1, 2, 3, 1])
    }

    @Test func multipleNewPagesKeepOldMonthAndFillOnlyMissingPage() throws {
        let feb = try #require(NodeSeekUserContentClient.parseDate("2026-02-01T00:00:00+08:00"))
        let mar = try #require(NodeSeekUserContentClient.parseDate("2026-03-01T00:00:00+08:00"))
        var ledger = CheckInLedger()
        let prior = (0..<40).map { index in
            let stamp = index == 0 ? "2026-03-01T00:00:00Z" : (index < 22 ? "2026-02-10T00:00:00Z" : "2026-01-28T00:00:00Z")
            return record(40-index, stamp: stamp)
        }
        try ledger.accept(.init(records: Array(prior.prefix(20)), total: 40), number: 1, at: mar)
        try ledger.accept(.init(records: Array(prior.suffix(20)), total: 40), number: 2, at: mar)
        let arrivals = (0..<35).map { record(75-$0, stamp: "2026-03-03T00:00:00Z") }
        try ledger.accept(.init(records: Array(arrivals.prefix(20)), total: 75), number: 1, at: Date())
        #expect(ledger.missingPage(since: feb, before: mar) == nil)
        #expect(ledger.missingPage(since: mar) == 2)
        #expect(ledger.entries.count == 60)
        let second = Array((arrivals + prior).dropFirst(20).prefix(20))
        try ledger.accept(.init(records: second, total: 75), number: 2, at: Date())
        #expect(ledger.reachedEnd)
        #expect(ledger.entries.map(\.balance) == Array((1...75).reversed()))
    }

    @Test func summaryComputesDailyAverageBaselineDeltaAndLuckDistribution() throws {
        let now = try #require(NodeSeekUserContentClient.parseDate("2026-12-05T10:00:00+08:00"))
        let rows: [UserCreditRecord] = [
            .init(diff: 7, balance: 100, reason: "签到收益7个鸡腿", createdAt: "2026-12-05T08:03:00+08:00"),
            .init(diff: 3, balance: 93, reason: "签到收益3个鸡腿", createdAt: "2026-12-04T08:01:00+08:00"),
            .init(diff: 14, balance: 90, reason: "签到收益14个鸡腿", createdAt: "2026-12-03T08:02:00+08:00"),
            .init(diff: 5, balance: 76, reason: "签到收益5个鸡腿", createdAt: "2026-12-02T08:00:00+08:00"),
            .init(diff: 8, balance: 71, reason: "签到收益8个鸡腿", createdAt: "2026-11-20T08:00:00+08:00"),
            .init(diff: 12, balance: 63, reason: "签到收益12个鸡腿", createdAt: "2026-10-15T08:00:00+08:00")
        ]
        var ledger = CheckInLedger()
        try ledger.accept(.init(records: rows, total: rows.count), number: 1, at: now)

        // 近 30 天（11/6 ~ 12/5）：包含前 5 条，排除 10/15
        let last30 = CheckInLedger.period(for: .last30Days, anchor: now, now: now)
        let summary30 = ledger.summary(in: last30, scope: .last30Days, now: now)
        #expect(summary30.checkInDays == 5)
        #expect(summary30.totalDrumsticks == 37)
        #expect(summary30.totalDeltaVsBaseline == 12)
        #expect(abs((summary30.dailyAverage ?? 0) - 7.4) < 0.0001)
        #expect(abs((summary30.averageDeltaVsBaseline ?? 0) - 2.4) < 0.0001)
        #expect(summary30.highestDay?.amount == 14)
        #expect(summary30.lowestDay?.amount == 3)
        #expect(summary30.distribution == CheckInLuckDistribution(dailyAmounts: [14, 7, 8, 5, 3]))
        #expect(summary30.distribution.jackpotDays == 1)
        #expect(summary30.distribution.aboveBaselineDays == 2)
        #expect(summary30.distribution.baselineDays == 1)
        #expect(summary30.distribution.belowBaselineDays == 1)
        #expect(abs(summary30.distribution.beatingBaselineRatio - 0.6) < 0.0001)

        // 年视图：10 月均值为 12.0，应识别为最佳月
        let year = CheckInLedger.period(for: .year, anchor: now, now: now)
        let yearSummary = ledger.summary(in: year, scope: .year, now: now)
        #expect(yearSummary.checkInDays == 6)
        #expect(yearSummary.totalDrumsticks == 49)
        #expect(abs((yearSummary.bestMonth?.average ?? 0) - 12.0) < 0.0001)
    }

    @Test func switchingPeriodWhileLoadingQueuesAndFetchesTargetMonth() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = try #require(NodeSeekUserContentClient.parseDate("2026-12-05T12:00:00+08:00"))
        let decStart = try #require(NodeSeekUserContentClient.parseDate("2026-12-01T00:00:00+08:00"))
        let novStart = try #require(NodeSeekUserContentClient.parseDate("2026-11-01T00:00:00+08:00"))
        let octStart = try #require(NodeSeekUserContentClient.parseDate("2026-10-01T00:00:00+08:00"))
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var allRows: [UserCreditRecord] = []
        for i in 0..<80 {
            let d: Date
            if i < 40 { d = decStart.addingTimeInterval(TimeInterval((40 - i) * 3600)) }
            else if i < 60 { d = novStart.addingTimeInterval(TimeInterval((60 - i) * 3600)) }
            else { d = octStart.addingTimeInterval(TimeInterval((80 - i) * 3600)) }
            allRows.append(.init(diff: 6, balance: 1000 - i, reason: "签到收益6个鸡腿", createdAt: iso.string(from: d)))
        }

        let identity = CheckInIdentity(uid: 7771, session: UUID())
        var fetched: [Int] = []
        let model = CheckInStatisticsModel(
            identity: identity,
            cacheDirectory: dir,
            clock: { now },
            fetchPage: { page in
                try await Task.sleep(nanoseconds: 50_000_000)
                fetched.append(page)
                let slice = Array(allRows.dropFirst((page - 1) * 20).prefix(20))
                return UserCreditPage(records: slice, total: allRows.count)
            },
            activeIdentity: { identity }
        )

        let decPeriod = CheckInLedger.period(for: .month, anchor: decStart, now: now)
        let octPeriod = CheckInLedger.period(for: .month, anchor: octStart, now: now)
        let first = Task { await model.load(since: decPeriod.start, before: decPeriod.end, onOpen: true) }
        try await Task.sleep(nanoseconds: 20_000_000)
        let second = Task { await model.load(since: octPeriod.start, before: octPeriod.end) }
        await first.value
        await second.value

        #expect(fetched == [1, 2, 3, 4])
        #expect(model.ledger.covers(octPeriod.start, before: octPeriod.end))
    }

    @Test func switchingToCoveredMonthFinishesLoadingAndAllowsRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = try #require(NodeSeekUserContentClient.parseDate("2026-12-05T12:00:00+08:00"))
        let month = CheckInLedger.period(for: .month, anchor: now, now: now)
        let recent = CheckInLedger.period(for: .last30Days, anchor: now, now: now)
        let identity = CheckInIdentity(uid: 7772, session: UUID())
        var fetched: [Int] = []
        var switchToMonth: (() async -> Void)?
        let model = CheckInStatisticsModel(
            identity: identity, cacheDirectory: directory, clock: { now },
            fetchPage: { page in
                fetched.append(page)
                if fetched.count == 1 { await switchToMonth?() }
                return UserCreditPage(records: [record(5)], total: 1)
            },
            activeIdentity: { identity }
        )
        switchToMonth = { [weak model] in
            await model?.load(since: month.start, before: month.end)
        }

        await model.load(since: recent.start, before: recent.end, onOpen: true)
        #expect(model.ledger.covers(month.start, before: month.end))
        #expect(!model.loading)
        #expect(fetched == [1])

        await model.load(since: month.start, before: month.end, forceRefresh: true)
        #expect(fetched == [1, 1])
        #expect(!model.loading)
    }

    @Test func unloadedMiddleMonthBreaksChartSeriesKeepsPlaceholderAndBlocksSelection() throws {
        let now = try #require(NodeSeekUserContentClient.parseDate("2026-12-05T12:00:00+08:00"))
        let octDate = try #require(NodeSeekUserContentClient.parseDate("2026-10-15T08:00:00+08:00"))
        let decDate = try #require(NodeSeekUserContentClient.parseDate("2026-12-03T08:00:00+08:00"))
        let novMid = try #require(NodeSeekUserContentClient.parseDate("2026-11-15T08:00:00+08:00"))
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var ledger = CheckInLedger()
        let octRows = (0..<20).map { i in
            UserCreditRecord(diff: 6, balance: 200 - i, reason: "签到收益6个鸡腿", createdAt: iso.string(from: octDate.addingTimeInterval(TimeInterval(-i * 3600))))
        }
        try ledger.accept(UserCreditPage(records: octRows, total: 20), number: 1, at: octDate)

        let decRows = (0..<20).map { i in
            UserCreditRecord(diff: 8, balance: 600 - i, reason: "签到收益8个鸡腿", createdAt: iso.string(from: decDate.addingTimeInterval(TimeInterval(-i * 3600))))
        }
        try ledger.accept(UserCreditPage(records: decRows, total: 60), number: 1, at: now)

        let year = CheckInLedger.period(for: .year, anchor: now, now: now)
        let snap = ledger.snapshot(in: year, scope: .year, now: now)

        // 1. 折线在未读的 11 月断开（10 月与 12 月属于不同 series）
        #expect(snap.chartPoints.count == 2)
        #expect(snap.chartPoints[0].series != snap.chartPoints[1].series)

        // 2. 年列表保留 11 月占位行（complete == false，records 为空），不凭空跳月
        let cal = CheckInLedger.calendar
        let novBucket = snap.buckets.first { cal.component(.month, from: $0.start) == 11 }
        #expect(novBucket != nil)
        #expect(novBucket?.complete == false)
        #expect(novBucket?.records.isEmpty == true)

        // 3. oldestLoadedDate 停在 12 月连续已读边界，不跨过 11 月缺口误报 10 月
        let boundaryMonth = snap.summary.oldestLoadedDate.map { cal.component(.month, from: $0) }
        #expect(boundaryMonth == 12)

        // 4. 按在未读 11 月空档不会错误吸附到 10 月或 12 月
        let snapped = CheckInLineChart.selectNearestPoint(
            to: novMid,
            in: snap.chartPoints,
            unloadedRanges: snap.unloadedRanges,
            scope: .year
        )
        #expect(snapped == nil)
    }
}
