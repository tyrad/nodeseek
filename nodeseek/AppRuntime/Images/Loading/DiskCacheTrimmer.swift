//
//  DiskCacheTrimmer.swift
//  nodeseek
//

import Foundation

/// 按总大小和最近使用时间清理一个缓存目录。
/// 缓存文件删掉后读取方按未命中处理，会重新下载或重新生成，所以这里只求控制占用，不保证保留某个文件。
nonisolated struct DiskCacheTrimmer {
    struct Policy {
        /// 目录总占用超过该值才按时间淘汰。
        var byteLimit: Int
        /// 超过这么久没用过的文件直接删除。
        var maxAge: TimeInterval
        /// 超限后删到上限的这个比例，留出余量，避免每写一张就再清一次。
        var targetRatio: Double = 0.8
        /// 单轮最多删除的文件数；老用户首次升级目录很大，分几轮删完，避免一次占用太多磁盘读写。
        var maxDeletionsPerPass: Int = 1000
    }

    struct Result: Equatable {
        var deletedCount = 0
        var deletedBytes = 0
        var remainingBytes = 0
        /// 本轮受单轮删除数限制没删完时为 false，下次触发继续。
        var isComplete = true
    }

    /// 读命中时最多每隔这么久刷新一次使用时间，避免每次读图都写文件属性。
    static let usageRefreshInterval: TimeInterval = 24 * 60 * 60

    let directory: URL
    let policy: Policy

    /// 目录里普通文件的磁盘实际占用，口径与清理时判断是否超限一致；跳过写入中的隐藏临时文件。
    static func byteSize(of directory: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? values.fileSize ?? 0
        }
        return total
    }

    /// - Parameter continuing: 上一轮受单轮删除数限制没删完时传 true，本轮继续删到目标大小，而不是一回到上限以下就停。
    func trim(now: Date = Date(), continuing: Bool = false) -> Result {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return Result() }

        var files: [(url: URL, date: Date, bytes: Int)] = []
        var totalBytes = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let bytes = values.totalFileAllocatedSize ?? values.fileSize ?? 0
            files.append((fileURL, values.contentModificationDate ?? .distantPast, bytes))
            totalBytes += bytes
        }

        // 最久没用过的排在前面，过期文件自然都在最前。
        files.sort { $0.date < $1.date }
        let expiryDate = now.addingTimeInterval(-policy.maxAge)
        let targetBytes = Int(Double(policy.byteLimit) * policy.targetRatio)
        var result = Result()
        var isEvicting = false

        for file in files {
            let isExpired = file.date < expiryDate
            if !isExpired && !isEvicting {
                // 过期文件删完后再看剩余占用，没超限就不动有效文件。
                isEvicting = totalBytes > (continuing ? targetBytes : policy.byteLimit)
            }
            guard isExpired || (isEvicting && totalBytes > targetBytes) else { break }
            guard result.deletedCount < policy.maxDeletionsPerPass else {
                result.isComplete = false
                break
            }
            // 扫描后文件可能刚被读到或重新写入，时间变新就保留；URL 会缓存属性值，这里直接读文件属性。
            let currentDate = (try? FileManager.default.attributesOfItem(atPath: file.url.path))?[.modificationDate] as? Date
            guard let currentDate, currentDate <= file.date else { continue }
            guard (try? FileManager.default.removeItem(at: file.url)) != nil else { continue }
            totalBytes -= file.bytes
            result.deletedCount += 1
            result.deletedBytes += file.bytes
        }
        result.remainingBytes = totalBytes
        return result
    }

    /// 读命中后调用，把文件标记为最近使用，淘汰时排到后面。
    static func markUsed(_ fileURL: URL, now: Date = Date()) {
        guard let date = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now.timeIntervalSince(date) > usageRefreshInterval
        else { return }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: fileURL.path)
    }
}
