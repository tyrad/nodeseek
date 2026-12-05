import Foundation

struct CheckInLedger: Codable {
    struct Entry: Codable, Equatable {
        let date: Date
        let change: Int
        let balance: Int
        let checkInReason: String?

        init(_ record: UserCreditRecord) throws {
            guard let parsed = NodeSeekUserContentClient.parseDate(record.createdAt) else {
                throw UserContentClientError.unsuccessfulResponse
            }
            date = parsed
            change = record.diff
            balance = record.balance
            checkInReason = record.reason.hasPrefix("签到收益") ? record.reason : nil
        }
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = AutoCheckInDayIdentifier.shanghaiTimeZone
        return calendar
    }()

    // 以流水从旧到新的序号定位。新流水插在第一页，旧流水的序号保持不变。
    // 每段内部按接口顺序（从新到旧）保存；两段之间可以有尚未读取的页。
    private struct Segment: Codable {
        let newestIndex: Int
        var rows: [Entry]
        var oldestIndex: Int { newestIndex - rows.count + 1 }
    }

    private var segments: [Segment] = []
    var entries: [Entry] { segments.flatMap(\.rows) }
    private(set) var total: Int?
    private(set) var refreshedAt: Date?
    var cooldown: Date?

    var reachedEnd: Bool { total == 0 || (segments.count == 1 && segments[0].rows.count == total) }

    /// 已覆盖返回 nil，否则定位到目标日期区间的第一个缺口。
    func missingPage(since start: Date, before end: Date = .distantFuture) -> Int? {
        guard let total else { return 1 }
        var pendingIndex = total - 1
        for segment in segments {
            guard let newest = segment.rows.first, let oldest = segment.rows.last else { continue }
            if pendingIndex > segment.newestIndex && newest.date < end {
                break
            }
            if oldest.date < start { return nil }
            pendingIndex = segment.oldestIndex - 1
        }
        guard pendingIndex >= 0 else { return nil }
        return (total - 1 - pendingIndex) / 20 + 1
    }

    func covers(_ start: Date, before end: Date = .distantFuture) -> Bool {
        missingPage(since: start, before: end) == nil
    }

    /// 返回周期内从最新端连续读到的最早时间（遇到第一个未读缺口即停，避免跨过中间缺口误报）。
    func oldestLoaded(in period: DateInterval) -> Date? {
        guard let total else { return nil }
        var pendingIndex = total - 1
        var boundary: Date?
        for segment in segments {
            guard let newest = segment.rows.first, let oldest = segment.rows.last else { continue }
            if pendingIndex > segment.newestIndex && newest.date < period.end {
                break
            }
            if newest.date >= period.start && oldest.date < period.end {
                boundary = max(period.start, oldest.date)
            }
            if oldest.date < period.start { break }
            pendingIndex = segment.oldestIndex - 1
        }
        return boundary
    }

    enum PagingError: Error { case changed }

    mutating func accept(_ page: UserCreditPage, number: Int, at now: Date, rebuilding: Bool = false) throws {
        let offset = (number - 1) * 20
        guard page.total >= 0, page.records.count == min(20, max(0, page.total - offset)) else {
            throw UserContentClientError.unsuccessfulResponse
        }
        let incoming = try page.records.map { try Entry($0) }
        guard zip(incoming, incoming.dropFirst()).allSatisfy({ $0.date >= $1.date }) else {
            throw UserContentClientError.unsuccessfulResponse
        }
        // 删除或改写旧流水会使序号失效。只有重新拿到首页，才替换之前的缓存。
        if page.total < (total ?? 0), number != 1 { throw PagingError.changed }
        let reset = rebuilding || page.total < (total ?? 0)
        var pieces = reset ? [] : segments
        if !incoming.isEmpty {
            pieces.append(Segment(newestIndex: page.total - 1 - offset, rows: incoming))
        }
        do {
            segments = try Self.merge(pieces)
        } catch {
            guard number == 1 else { throw error }
            segments = incoming.isEmpty ? [] : [Segment(newestIndex: page.total - 1, rows: incoming)]
        }
        if number == 1 { refreshedAt = now }
        total = page.total
    }

    private static func merge(_ pieces: [Segment]) throws -> [Segment] {
        var result: [Segment] = []
        for next in pieces.sorted(by: { $0.newestIndex > $1.newestIndex }) {
            guard let last = result.last, next.newestIndex >= last.oldestIndex - 1 else {
                if let boundary = result.last?.rows.last, let first = next.rows.first, first.date > boundary.date {
                    throw PagingError.changed
                }
                result.append(next)
                continue
            }
            let offset = last.newestIndex - next.newestIndex
            let overlap = min(last.rows.count - offset, next.rows.count)
            guard last.rows[offset..<(offset + overlap)].elementsEqual(next.rows.prefix(overlap)) else {
                throw PagingError.changed
            }
            let extra = next.rows.dropFirst(overlap)
            if let first = extra.first, let boundary = last.rows.last, first.date > boundary.date {
                throw PagingError.changed
            }
            result[result.count - 1].rows.append(contentsOf: extra)
        }
        return result
    }

    struct Bucket: Identifiable {
        let start: Date
        let records: [Entry]
        let complete: Bool
        var id: Date { start }
        var sum: Int { records.reduce(0) { $0 + $1.change } }
    }

    func buckets(in period: DateInterval, yearly: Bool, now: Date) -> [Bucket] {
        let calendar = Self.calendar
        let unit: Calendar.Component = yearly ? .month : .day
        let groups = Dictionary(grouping: entries.filter {
            $0.checkInReason != nil && $0.date >= period.start && $0.date < period.end
        }) { calendar.dateInterval(of: unit, for: $0.date)!.start }
        var buckets: [Bucket] = []
        var start = period.start
        let observedThrough = min(now, refreshedAt ?? now)
        while start < period.end, start <= observedThrough {
            let end = calendar.date(byAdding: unit, value: 1, to: start)!
            let complete = covers(start, before: end)
            let observed = segments.contains { segment in
                guard let newest = segment.rows.first, let oldest = segment.rows.last else { return false }
                return oldest.date < end && (newest.date >= start || segment.newestIndex == (total ?? 0) - 1)
            }
            if refreshedAt != nil && (complete || observed) {
                buckets.append(Bucket(start: start, records: groups[start] ?? [], complete: complete))
            }
            start = end
        }
        // 年视图若两段缓存之间存在未读取的空档月，补出未读占位桶以便列表可见、不凭空跳月。
        if yearly, let earliest = buckets.first?.start, let latest = buckets.last?.start {
            let existing = Dictionary(uniqueKeysWithValues: buckets.map { ($0.start, $0) })
            var filled: [Bucket] = []
            var cursor = earliest
            while cursor <= latest {
                if let bucket = existing[cursor] {
                    filled.append(bucket)
                } else {
                    filled.append(Bucket(start: cursor, records: [], complete: false))
                }
                cursor = calendar.date(byAdding: .month, value: 1, to: cursor)!
            }
            return filled
        }
        return buckets
    }
}

enum CheckInStatisticsScope: Int, CaseIterable, Hashable {
    case last30Days
    case month
    case year

    var isYearly: Bool { self == .year }
}

struct CheckInLuckDistribution: Equatable {
    static let baselinePerDay = 5

    let jackpotDays: Int      // >= 10
    let aboveBaselineDays: Int // 6...9
    let baselineDays: Int     // == 5
    let belowBaselineDays: Int // < 5

    var totalDays: Int {
        jackpotDays + aboveBaselineDays + baselineDays + belowBaselineDays
    }

    var beatingBaselineDays: Int {
        jackpotDays + aboveBaselineDays
    }

    var beatingBaselineRatio: Double {
        guard totalDays > 0 else { return 0 }
        return Double(beatingBaselineDays) / Double(totalDays)
    }

    init(dailyAmounts: [Int]) {
        var jackpot = 0
        var above = 0
        var baseline = 0
        var below = 0
        for amount in dailyAmounts {
            if amount >= 10 {
                jackpot += 1
            } else if amount > Self.baselinePerDay {
                above += 1
            } else if amount == Self.baselinePerDay {
                baseline += 1
            } else {
                below += 1
            }
        }
        self.jackpotDays = jackpot
        self.aboveBaselineDays = above
        self.baselineDays = baseline
        self.belowBaselineDays = below
    }
}

struct CheckInPeriodSummary: Equatable {
    struct DayExtreme: Equatable {
        let date: Date
        let amount: Int
    }

    struct BestMonth: Equatable {
        let date: Date
        let average: Double
    }

    let totalDrumsticks: Int
    let checkInDays: Int
    let dailyAverage: Double?
    let averageDeltaVsBaseline: Double?
    let totalDeltaVsBaseline: Int
    let highestDay: DayExtreme?
    let lowestDay: DayExtreme?
    let bestMonth: BestMonth?
    let distribution: CheckInLuckDistribution
    let isComplete: Bool
    let oldestLoadedDate: Date?
}

struct CheckInPeriodSnapshot {
    let period: DateInterval
    let buckets: [CheckInLedger.Bucket]
    let summary: CheckInPeriodSummary
    let chartPoints: [CheckInChartPoint]
    let chartRange: ClosedRange<Date>
    let unloadedRanges: [ClosedRange<Date>]
}

extension CheckInLedger.Bucket {
    var checkInDayCount: Int {
        Set(records.map { CheckInLedger.calendar.startOfDay(for: $0.date) }).count
    }

    var dailyAverage: Double? {
        let days = checkInDayCount
        guard days > 0 else { return nil }
        return Double(sum) / Double(days)
    }
}

extension CheckInLedger {
    static func period(for scope: CheckInStatisticsScope, anchor: Date, now: Date = Date()) -> DateInterval {
        switch scope {
        case .last30Days:
            let todayStart = calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            let end = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86400)
            return DateInterval(start: start, end: end)
        case .month:
            return calendar.dateInterval(of: .month, for: anchor) ?? DateInterval(start: anchor, duration: 86400)
        case .year:
            return calendar.dateInterval(of: .year, for: anchor) ?? DateInterval(start: anchor, duration: 86400)
        }
    }

    func summary(in period: DateInterval, scope: CheckInStatisticsScope, now: Date = Date()) -> CheckInPeriodSummary {
        snapshot(in: period, scope: scope, now: now).summary
    }

    /// 一次聚合产出图表点、未读区间、摘要指标与明细列表，避免页面与摘要重复分组。
    func snapshot(in period: DateInterval, scope: CheckInStatisticsScope, now: Date = Date()) -> CheckInPeriodSnapshot {
        let calendar = Self.calendar
        let unit: Calendar.Component = scope.isYearly ? .month : .day
        let cappedEnd = min(now, period.end.addingTimeInterval(-1))
        let lastSlotStart = calendar.dateInterval(of: unit, for: max(period.start, cappedEnd))?.start ?? period.start
        let chartRange = period.start...max(period.start, lastSlotStart)

        let displayBuckets = buckets(in: period, yearly: scope.isYearly, now: now)
        let dailyGroups = Dictionary(grouping: entries.filter {
            $0.checkInReason != nil && $0.date >= period.start && $0.date < period.end
        }) { calendar.startOfDay(for: $0.date) }

        let activeDays: [(date: Date, sum: Int)] = dailyGroups.map { date, records in
            (date, records.reduce(0) { $0 + $1.change })
        }
        let totalDrumsticks = activeDays.reduce(0) { $0 + $1.sum }
        let checkInDays = activeDays.count
        let dailyAverage = checkInDays > 0 ? Double(totalDrumsticks) / Double(checkInDays) : nil
        let averageDelta = dailyAverage.map { $0 - Double(CheckInLuckDistribution.baselinePerDay) }
        let totalDelta = totalDrumsticks - checkInDays * CheckInLuckDistribution.baselinePerDay

        let highestDay = activeDays
            .max(by: { lhs, rhs in lhs.sum != rhs.sum ? lhs.sum < rhs.sum : lhs.date < rhs.date })
            .map { CheckInPeriodSummary.DayExtreme(date: $0.date, amount: $0.sum) }
        let lowestDay = activeDays
            .min(by: { lhs, rhs in lhs.sum != rhs.sum ? lhs.sum < rhs.sum : lhs.date > rhs.date })
            .map { CheckInPeriodSummary.DayExtreme(date: $0.date, amount: $0.sum) }

        let bestMonth: CheckInPeriodSummary.BestMonth?
        if scope == .year {
            bestMonth = displayBuckets.compactMap { bucket -> CheckInPeriodSummary.BestMonth? in
                guard let avg = bucket.dailyAverage else { return nil }
                return .init(date: bucket.start, average: avg)
            }.max(by: { lhs, rhs in
                if abs(lhs.average - rhs.average) > 0.0001 { return lhs.average < rhs.average }
                return lhs.date < rhs.date
            })
        } else {
            bestMonth = nil
        }

        let complete = covers(period.start, before: period.end)
        let summary = CheckInPeriodSummary(
            totalDrumsticks: totalDrumsticks,
            checkInDays: checkInDays,
            dailyAverage: dailyAverage,
            averageDeltaVsBaseline: averageDelta,
            totalDeltaVsBaseline: totalDelta,
            highestDay: highestDay,
            lowestDay: lowestDay,
            bestMonth: bestMonth,
            distribution: CheckInLuckDistribution(dailyAmounts: activeDays.map(\.sum)),
            isComplete: complete,
            oldestLoadedDate: oldestLoaded(in: period)
        )

        // 按时间槽扫描：未读取的槽位触发折线分段并记录阴影区间，已读但未签到的槽位不断线。
        let bucketByStart = Dictionary(uniqueKeysWithValues: displayBuckets.map { ($0.start, $0) })
        var chartPoints: [CheckInChartPoint] = []
        var unloadedRanges: [ClosedRange<Date>] = []
        var series = 0
        var openGapStart: Date?
        var cursor = chartRange.lowerBound

        while cursor <= chartRange.upperBound {
            let next = calendar.date(byAdding: unit, value: 1, to: cursor) ?? cursor.addingTimeInterval(86400)
            let bucket = bucketByStart[cursor]
            let isUnloaded = (bucket == nil) || (bucket?.complete == false && bucket?.records.isEmpty == true)

            if isUnloaded {
                if openGapStart == nil {
                    openGapStart = cursor
                    if !chartPoints.isEmpty { series += 1 }
                }
            } else {
                if let gapStart = openGapStart {
                    unloadedRanges.append(gapStart...cursor)
                    openGapStart = nil
                }
                if let bucket {
                    if scope.isYearly {
                        if let avg = bucket.dailyAverage {
                            chartPoints.append(CheckInChartPoint(
                                date: bucket.start,
                                value: avg,
                                total: bucket.sum,
                                complete: bucket.complete,
                                series: series
                            ))
                        }
                    } else if !bucket.records.isEmpty {
                        chartPoints.append(CheckInChartPoint(
                            date: bucket.start,
                            value: Double(bucket.sum),
                            total: bucket.sum,
                            complete: bucket.complete,
                            series: series
                        ))
                    }
                }
            }

            // 当前槽位本身部分未读时，若紧挨更早的未读槽位已在上面断开；若紧挨更晚槽位有缺口也会在下一轮断开。
            if next <= cursor { break }
            cursor = next
        }
        if let gapStart = openGapStart, gapStart < chartRange.upperBound {
            unloadedRanges.append(gapStart...chartRange.upperBound)
        }

        return CheckInPeriodSnapshot(
            period: period,
            buckets: displayBuckets,
            summary: summary,
            chartPoints: chartPoints,
            chartRange: chartRange,
            unloadedRanges: unloadedRanges
        )
    }
}
