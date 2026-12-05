import Foundation
import Testing
@testable import nodeseek

struct CacheDirectoryDiscarderTests {
    private func makeCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discarder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<20 {
            try Data(repeating: 1, count: 1024).write(to: directory.appendingPathComponent("\(index).img"))
        }
        return directory
    }

    @Test func directoryDisappearsAtOnceAndFilesAreDeletedLater() throws {
        let directory = try makeCacheDirectory()
        var scheduled: URL?
        try CacheDirectoryDiscarder.discard(directory) { scheduled = $0 }

        // 调用方马上看到目录已清空，真正的逐个删除交给后台。
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let trashed = try #require(scheduled)
        #expect(trashed != directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trashed.path).count == 20)
        try FileManager.default.removeItem(at: trashed)
    }

    @Test func defaultRemovalDeletesTheTrashedFilesInTheBackground() async throws {
        let directory = try makeCacheDirectory()
        try CacheDirectoryDiscarder.discard(directory)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let trash = CacheDirectoryDiscarder.trashDirectory
        for _ in 0..<40 {
            let remaining = (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
            if remaining.isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).isEmpty)
    }

    @Test func missingDirectoryIsIgnored() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        var scheduled = false
        try CacheDirectoryDiscarder.discard(missing) { _ in scheduled = true }
        #expect(!scheduled)
    }
}
