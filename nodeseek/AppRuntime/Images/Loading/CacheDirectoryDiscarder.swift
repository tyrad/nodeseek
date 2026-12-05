import Foundation

/// 清空缓存目录：先整体改名移到临时目录（同一磁盘上几乎不耗时），再在后台逐个删除。
/// 上千张图的目录直接删除会卡住调用线程，「清除全部缓存」是在主线程发起的。
nonisolated enum CacheDirectoryDiscarder {
    static var trashDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DiscardedCaches", isDirectory: true)
    }

    static func discard(
        _ directory: URL,
        removeLater: (URL) -> Void = removeInBackground
    ) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        let trashed = trashDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.moveItem(at: directory, to: trashed)
        removeLater(trashed)
    }

    static func removeInBackground(_ url: URL) {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
