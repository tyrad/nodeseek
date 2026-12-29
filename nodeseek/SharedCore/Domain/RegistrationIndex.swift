import Foundation

nonisolated enum AccountAge: Equatable, Sendable {
    case thisWeek, lastWeek, recent, weeks(Int), months(Int), joined(year: Int, month: Int)
}

/// 每行是该周期首个 UID 的闭区间。空号可能让相邻周期都成为候选。
nonisolated struct RegistrationIndex: Equatable, Sendable {
    static let byteLimit = 128 * 1024
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        value.firstWeekday = 2
        return value
    }()

    private struct Payload: Decodable {
        let version: Int
        let timezone: String
        let updatedAt: String
        let maxUID: Int
        let months, weeks: [Row]
    }

    private struct Row: Decodable {
        let date: String
        let low, high: Int

        init(from decoder: Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            date = try fields.decode(String.self)
            low = try fields.decode(Int.self)
            high = try fields.decode(Int.self)
            guard fields.isAtEnd else { throw InvalidIndex.malformed }
        }
    }

    private struct Period: Equatable, Sendable {
        let start, end: Date
        let low, high: Int
    }

    private enum InvalidIndex: Error { case malformed }
    let updatedAt: Date
    let maxUID: Int
    private let months, weeks: [Period]
    private let observationDay: Date

    init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw InvalidIndex.malformed }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let iso = ISO8601DateFormatter()
        iso.timeZone = Self.calendar.timeZone
        guard payload.version == 1, payload.timezone == "UTC+08:00",
              let date = iso.date(from: payload.updatedAt), iso.string(from: date) == payload.updatedAt,
              payload.maxUID > 0 else { throw InvalidIndex.malformed }
        updatedAt = date
        observationDay = Self.calendar.startOfDay(for: date)
        maxUID = payload.maxUID
        months = try Self.periods(payload.months, monthly: true, through: observationDay)
        weeks = try Self.periods(payload.weeks, monthly: false, through: observationDay)
        // 最后一个已观测编号必须同时落在末周和末月内。
        guard let month = months.last, let week = weeks.last,
              max(month.start, week.start) <= min(month.end, week.end) else { throw InvalidIndex.malformed }
        let ordered = (months + weeks).sorted { $0.start < $1.start }
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            guard a.low <= b.low, a.high <= b.high, b.high <= maxUID,
                  a.start != b.start || (a.low == b.low && a.high == b.high) else {
                throw InvalidIndex.malformed
            }
        }
    }

    private static func periods(_ rows: [Row], monthly: Bool, through day: Date) throws -> [Period] {
        guard rows.first?.low == 1, rows.first?.high == 1 else { throw InvalidIndex.malformed }
        var start = calendar.date(from: DateComponents(year: 2022, month: 11, day: monthly ? 1 : 21))!
        return try rows.map { row in
            let parts = calendar.dateComponents([.year, .month, .day], from: start)
            let expected = String(format: "%04d-%02d", parts.year!, parts.month!)
                + (monthly ? "" : String(format: "-%02d", parts.day!))
            guard row.date == expected, start <= day, row.low > 0, row.low <= row.high,
                  let next = calendar.date(byAdding: monthly ? .month : .weekOfYear, value: 1, to: start),
                  let end = calendar.date(byAdding: .day, value: -1, to: next) else {
                throw InvalidIndex.malformed
            }
            defer { start = next }
            return Period(start: start, end: min(day, end), low: row.low, high: row.high)
        }
    }

    func supersedes(_ old: Self) -> Bool {
        func preserves(_ new: [Period], _ previous: [Period]) -> Bool {
            new.count >= previous.count && zip(new, previous).allSatisfy {
                $0.low >= $1.low && $0.high <= $1.high
            } && new.dropFirst(previous.count).allSatisfy { $0.low > old.maxUID }
        }
        return updatedAt > old.updatedAt && maxUID >= old.maxUID
            && preserves(months, old.months) && preserves(weeks, old.weeks)
    }

    private func candidates(_ rows: [Period], uid: Int) -> ArraySlice<Period> {
        func lastMatch(_ key: KeyPath<Period, Int>) -> Int {
            var lower = 0, upper = rows.count
            while lower + 1 < upper {
                let middle = (lower + upper) / 2
                if rows[middle][keyPath: key] <= uid { lower = middle } else { upper = middle }
            }
            return lower
        }
        return rows[lastMatch(\.high)...lastMatch(\.low)]
    }

    func age(uid: Int, on date: Date) -> AccountAge? {
        let calendar = Self.calendar
        let today = calendar.startOfDay(for: date)
        guard uid > 0, today >= observationDay,
              let monday = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return nil }
        if uid > maxUID {
            // UID 按注册顺序递增，超出索引的编号不会早于最大已确认编号所在的那一周。
            guard let newest = weeks.last?.start else { return nil }
            switch calendar.dateComponents([.day], from: newest, to: monday).day! / 7 {
            case 0: return .thisWeek
            case 1: return .recent
            default: return nil
            }
        }
        let possibleMonths = candidates(months, uid: uid)
        var result: AccountAge?
        for week in candidates(weeks, uid: uid) {
            let elapsed = calendar.dateComponents([.day], from: week.start, to: monday).day! / 7
            for month in possibleMonths {
                let latest = min(week.end, month.end)
                guard max(week.start, month.start) <= latest else { continue }
                let age = Self.age(latest: latest, today: today, weeks: elapsed)
                if let result, result != age { return nil }
                result = age
            }
        }
        return result
    }

    // 从同一候选日直接加日历月，避免 1 月 31 日经 2 月后把周年日提前。
    static func age(latest: Date, today: Date, weeks: Int) -> AccountAge {
        if weeks == 0 { return .thisWeek }
        if weeks == 1 { return .lastWeek }
        let parts = calendar.dateComponents([.year, .month], from: latest)
        if calendar.date(byAdding: .month, value: 12, to: latest)! <= today {
            return .joined(year: parts.year!, month: parts.month!)
        }
        let current = calendar.dateComponents([.year, .month], from: today)
        var count = (current.year! - parts.year!) * 12 + current.month! - parts.month!
        if calendar.date(byAdding: .month, value: count, to: latest)! > today { count -= 1 }
        return count > 0 ? .months(count) : .weeks(min(weeks, 4))
    }
}
