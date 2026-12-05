//
//  ImageDiskCacheMaintenance.swift
//  nodeseek
//

import Foundation
import UIKit

/// 在后台低优先级队列里定期整理图片磁盘缓存。
/// 触发时机：启动后延迟一段时间、进入后台、本次运行累计写入较多时；没删完的分轮继续，不在启动时集中读写磁盘。
nonisolated final class ImageDiskCacheMaintenance: @unchecked Sendable {
    static let shared = ImageDiskCacheMaintenance(trimmers: [
        DiskCacheTrimmer(
            directory: ImageDataLoader.defaultCacheDirectory,
            policy: .init(byteLimit: 100 * 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        ),
        DiskCacheTrimmer(
            directory: DetailImageCacheFiles(cacheDirectory: DetailImageLoader.defaultCacheDirectory).thumbnailCacheDirectory,
            policy: .init(byteLimit: 50 * 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        )
    ], legacyDirectories: [
        // 2026-05 之前原图存在详情图目录下，之后改存 Images/originals，旧目录一直没人读写也没被清理。
        DetailImageLoader.defaultCacheDirectory.appendingPathComponent("originals", isDirectory: true)
    ])

    static let launchDelay: TimeInterval = 30
    static let nextPassDelay: TimeInterval = 5
    static let maxBackgroundPasses = 5
    /// 立即整理最多连续删的轮数，每轮最多 1000 个文件，足够覆盖老用户的历史缓存。
    static let maxImmediatePasses = 20
    /// 本次运行累计写入超过该值时整理一次，覆盖长时间不退后台的连续浏览。
    static let writtenBytesThreshold = 100 * 1024 * 1024

    private let trimmers: [DiskCacheTrimmer]
    private let queue = DispatchQueue(label: "com.nodeseek.app.imageDiskCache.maintenance", qos: .utility)
    private var isScheduled = false
    /// 上一轮没删完的目录，下一轮继续删到目标大小。
    private var unfinishedDirectories: Set<URL> = []
    private var writtenBytes = 0
    private let legacyDirectories: [URL]
    private var hasRemovedLegacyDirectories = false
    private var observer: NSObjectProtocol?

    init(trimmers: [DiskCacheTrimmer], legacyDirectories: [URL] = []) {
        self.trimmers = trimmers
        self.legacyDirectories = legacyDirectories
    }

    /// 删除旧版本留下、现在已不再读写的缓存目录。
    func removeLegacyDirectories() {
        for directory in legacyDirectories where FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.removeItem(at: directory)
                AppLog.info(.image, "已删除旧版图片缓存目录 dir=\(directory.path)")
            } catch {
                AppLog.error(.image, "删除旧版图片缓存目录失败 dir=\(directory.path) error=\(error.localizedDescription)")
            }
        }
    }

    /// 启动时调用一次。
    func start() {
        schedule(after: Self.launchDelay)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // 通知注册在主队列，这里一定在主线程。
            MainActor.assumeIsolated { self?.runInBackgroundTask() }
        }
    }

    /// 立即整理到上限以内再返回。缓存管理页统计占用前调用：刚升级的用户历史缓存可能远超上限，
    /// 不等定时整理，避免页面显示的占用和写着的上限对不上。
    func trimNow() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                var passes = 0
                var results: [DiskCacheTrimmer.Result]
                repeat {
                    results = self.performPass(now: Date())
                    passes += 1
                } while results.contains(where: { !$0.isComplete }) && passes < Self.maxImmediatePasses
                continuation.resume()
            }
        }
    }

    /// 缓存写入后调用，累计到阈值时安排一次整理。
    func noteWrite(bytes: Int) {
        queue.async {
            self.writtenBytes += bytes
            guard self.writtenBytes >= Self.writtenBytesThreshold else { return }
            self.writtenBytes = 0
            self.scheduleOnQueue(after: 0)
        }
    }

    private func schedule(after delay: TimeInterval) {
        queue.async { self.scheduleOnQueue(after: delay) }
    }

    private func scheduleOnQueue(after delay: TimeInterval) {
        guard !isScheduled else { return }
        isScheduled = true
        queue.asyncAfter(deadline: .now() + delay) {
            self.isScheduled = false
            let results = self.performPass(now: Date())
            if results.contains(where: { !$0.isComplete }) {
                self.scheduleOnQueue(after: Self.nextPassDelay)
            }
        }
    }

    private func performPass(now: Date) -> [DiskCacheTrimmer.Result] {
        if !hasRemovedLegacyDirectories {
            hasRemovedLegacyDirectories = true
            removeLegacyDirectories()
        }
        return trimmers.map { trimmer in
            let result = trimmer.trim(now: now, continuing: unfinishedDirectories.contains(trimmer.directory))
            if result.isComplete {
                unfinishedDirectories.remove(trimmer.directory)
            } else {
                unfinishedDirectories.insert(trimmer.directory)
            }
            if result.deletedCount > 0 {
                AppLog.info(
                    .image,
                    "图片磁盘缓存整理 dir=\(trimmer.directory.lastPathComponent) deleted=\(result.deletedCount) deletedBytes=\(result.deletedBytes) remainingBytes=\(result.remainingBytes) complete=\(result.isComplete)"
                )
            }
            return result
        }
    }

    /// 进入后台后系统只给很短的执行时间，用后台任务包住一轮整理，超时就停在已删的位置。
    @MainActor
    private func runInBackgroundTask() {
        var taskID = UIBackgroundTaskIdentifier.invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "ImageDiskCacheTrim") {
            UIApplication.shared.endBackgroundTask(taskID)
            taskID = .invalid
        }
        queue.async {
            // 挂起后计时器不会按时触发，所以在后台执行时间内连续删完；时间用尽时系统会结束任务，删到哪算哪。
            var results = self.performPass(now: Date())
            var passes = 1
            while results.contains(where: { !$0.isComplete }), passes < Self.maxBackgroundPasses {
                results = self.performPass(now: Date())
                passes += 1
            }
            if results.contains(where: { !$0.isComplete }) {
                self.scheduleOnQueue(after: Self.nextPassDelay)
            }
            DispatchQueue.main.async {
                guard taskID != .invalid else { return }
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
    }
}
