import Foundation
@testable import nodeseek
import Testing

struct DiskCacheTrimmerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test func byteSizeCountsDiskUsageTheSameWayTrimmingDoes() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0 ..< 3 {
            try Self.write(directory, "f\(index)", bytes: 3_000, modified: now)
        }
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Self.write(nested, "inner", bytes: 5_000, modified: now)
        // 写入中的临时文件是隐藏文件，不计入。
        try Self.write(directory, ".tmp-writing", bytes: 50_000, modified: now)

        let expected = Self.allocatedBytes(in: directory, prefix: "f") + Self.allocatedBytes(in: nested)
        #expect(DiskCacheTrimmer.byteSize(of: directory) == expected)
        #expect(DiskCacheTrimmer.byteSize(of: directory.appendingPathComponent("missing")) == 0)
    }

    @Test func underTheLimitNothingIsDeleted() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0 ..< 3 {
            try Self.write(directory, "f\(index)", bytes: 10_000, modified: now.addingTimeInterval(-day))
        }

        let result = Self.trimmer(directory, limit: 1_000_000).trim(now: now)

        #expect(result.deletedCount == 0)
        #expect(Self.names(in: directory) == ["f0", "f1", "f2"])
    }

    @Test func overTheLimitDeletesLeastRecentlyUsedUntilTarget() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 10 个文件，越大的序号越新。
        for index in 0 ..< 10 {
            try Self.write(directory, "f\(index)", bytes: 100_000, modified: now.addingTimeInterval(-Double(10 - index) * 60))
        }
        let total = Self.allocatedBytes(in: directory)
        let limit = total / 2

        let result = Self.trimmer(directory, limit: limit).trim(now: now)

        #expect(result.isComplete)
        #expect(result.remainingBytes <= Int(Double(limit) * 0.8))
        let kept = Self.names(in: directory)
        #expect(kept.contains("f9"))
        #expect(!kept.contains("f0"))
        // 留下的一定比删掉的新。
        let keptIndexes = kept.compactMap { Int($0.dropFirst()) }
        #expect(keptIndexes == Array((10 - keptIndexes.count) ..< 10))
    }

    @Test func expiredFilesAreDeletedEvenUnderTheLimit() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Self.write(directory, "old", bytes: 1_000, modified: now.addingTimeInterval(-15 * day))
        try Self.write(directory, "recent", bytes: 1_000, modified: now.addingTimeInterval(-13 * day))

        let result = Self.trimmer(directory, limit: 10_000_000).trim(now: now)

        #expect(result.deletedCount == 1)
        #expect(Self.names(in: directory) == ["recent"])
    }

    @Test func validFilesStayWhenDeletingExpiredOnesIsEnough() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Self.write(directory, "expired", bytes: 300_000, modified: now.addingTimeInterval(-20 * day))
        for index in 0 ..< 9 {
            try Self.write(directory, "f\(index)", bytes: 100_000, modified: now.addingTimeInterval(-Double(9 - index) * 60))
        }
        // 上限比全部小、比有效文件大：只删过期那张即可。
        let validBytes = Self.allocatedBytes(in: directory, prefix: "f")
        let limit = validBytes + 10_000

        let result = Self.trimmer(directory, limit: limit).trim(now: now)

        #expect(result.deletedCount == 1)
        #expect(Self.names(in: directory).count == 9)
    }

    @Test func continuingPassTrimsToTargetEvenBelowTheLimit() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0 ..< 10 {
            try Self.write(directory, "f\(index)", bytes: 100_000, modified: now.addingTimeInterval(-Double(10 - index) * 60))
        }
        // 当前占用略低于上限，但高于 80% 目标：新一轮不动，接着上一轮则删到目标。
        let limit = Self.allocatedBytes(in: directory) + 10_000
        let trimmer = Self.trimmer(directory, limit: limit)

        #expect(trimmer.trim(now: now).deletedCount == 0)
        let continued = trimmer.trim(now: now, continuing: true)
        #expect(continued.deletedCount > 0)
        #expect(continued.remainingBytes <= Int(Double(limit) * 0.8))
        #expect(!Self.names(in: directory).contains("f0"))
    }

    @Test func largeDirectoryIsTrimmedOverSeveralPasses() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0 ..< 25 {
            try Self.write(directory, "f\(index)", bytes: 1_000, modified: now.addingTimeInterval(-30 * day))
        }
        var policy = DiskCacheTrimmer.Policy(byteLimit: 10_000_000, maxAge: 14 * day)
        policy.maxDeletionsPerPass = 10
        let trimmer = DiskCacheTrimmer(directory: directory, policy: policy)

        let first = trimmer.trim(now: now)
        #expect(first.deletedCount == 10)
        #expect(!first.isComplete)
        _ = trimmer.trim(now: now)
        let third = trimmer.trim(now: now)
        #expect(third.deletedCount == 5)
        #expect(third.isComplete)
        #expect(Self.names(in: directory).isEmpty)
    }

    @Test func readHitMovesFileToTheBackOfTheQueue() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ImageDiskCache(directory: directory)
        let oldURL = try #require(URL(string: "https://example.com/old.jpg"))
        let newURL = try #require(URL(string: "https://example.com/new.jpg"))
        try cache.store(Data(count: 100_000), for: oldURL)
        try cache.store(Data(count: 100_000), for: newURL)
        // 读命中按真实时间刷新，这里也用真实时间。
        let realNow = Date()
        try Self.setModified(cache.cacheURL(for: oldURL), realNow.addingTimeInterval(-3 * day))
        try Self.setModified(cache.cacheURL(for: newURL), realNow.addingTimeInterval(-2 * day))

        // 旧文件刚被读过，淘汰时应保留它、删另一张。
        #expect(cache.data(for: oldURL) != nil)
        let limit = Self.allocatedBytes(in: directory) - 1
        _ = Self.trimmer(directory, limit: limit).trim(now: realNow)

        #expect(cache.data(for: oldURL) != nil)
        #expect(cache.data(for: newURL) == nil)
    }

    @Test func recentlyUsedFileIsNotRewrittenOnEveryRead() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = try Self.write(directory, "f", bytes: 10, modified: now.addingTimeInterval(-60))

        DiskCacheTrimmer.markUsed(fileURL, now: now)

        #expect(Self.modified(fileURL) == now.addingTimeInterval(-60))
    }

    @Test func legacyDirectoryIsRemovedWithoutTouchingCurrentCache() throws {
        let root = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("DetailImages/originals", isDirectory: true)
        let current = root.appendingPathComponent("DetailImages/thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try Self.write(legacy, "old", bytes: 1_000, modified: now)
        try Self.write(current, "thumb", bytes: 1_000, modified: now)

        ImageDiskCacheMaintenance(trimmers: [], legacyDirectories: [legacy]).removeLegacyDirectories()

        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(Self.names(in: current) == ["thumb"])
    }

    @Test func trimNowFinishesSeveralPassesBeforeReturning() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 模拟刚升级的历史缓存：全部超过上限，单轮删不完。
        let realNow = Date()
        for index in 0 ..< 25 {
            try Self.write(directory, "f\(index)", bytes: 100_000, modified: realNow.addingTimeInterval(-Double(25 - index) * 60))
        }
        let limit = Self.allocatedBytes(in: directory) / 5
        var policy = DiskCacheTrimmer.Policy(byteLimit: limit, maxAge: 14 * day)
        policy.maxDeletionsPerPass = 5
        let maintenance = ImageDiskCacheMaintenance(trimmers: [DiskCacheTrimmer(directory: directory, policy: policy)])

        await maintenance.trimNow()

        #expect(Self.allocatedBytes(in: directory) <= Int(Double(limit) * 0.8))
        #expect(Self.names(in: directory).contains("f24"))
    }

    // MARK: - Helpers

    private static func trimmer(_ directory: URL, limit: Int) -> DiskCacheTrimmer {
        DiskCacheTrimmer(directory: directory, policy: .init(byteLimit: limit, maxAge: 14 * 24 * 60 * 60))
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    private static func write(_ directory: URL, _ name: String, bytes: Int, modified: Date) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        try setModified(url, modified)
        return url
    }

    private static func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    private static func allocatedBytes(in directory: URL, prefix: String = "") -> Int {
        names(in: directory).filter { $0.hasPrefix(prefix) }.reduce(0) { total, name in
            let values = try? directory.appendingPathComponent(name)
                .resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return total + (values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
    }
}
