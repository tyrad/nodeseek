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
            directory: ImageDiskCacheMaintenance.cachesDirectory.appendingPathComponent("Images/originals", isDirectory: true),
            policy: .init(byteLimit: 500 * 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        ),
        DiskCacheTrimmer(
            directory: ImageDiskCacheMaintenance.cachesDirectory.appendingPathComponent("DetailImages/thumbnails", isDirectory: true),
            policy: .init(byteLimit: 150 * 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        )
    ])

    static let launchDelay: TimeInterval = 30
    static let nextPassDelay: TimeInterval = 5
    /// 本次运行累计写入超过该值时整理一次，覆盖长时间不退后台的连续浏览。
    static let writtenBytesThreshold = 100 * 1024 * 1024

    private static var cachesDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    private let trimmers: [DiskCacheTrimmer]
    private let queue = DispatchQueue(label: "com.nodeseek.app.imageDiskCache.maintenance", qos: .utility)
    private var isScheduled = false
    private var writtenBytes = 0
    private var observer: NSObjectProtocol?

    init(trimmers: [DiskCacheTrimmer]) {
        self.trimmers = trimmers
    }

    /// 启动时调用一次。
    func start() {
        schedule(after: Self.launchDelay)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.runInBackgroundTask()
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

    /// 立即执行一轮，返回每个目录的结果；供测试和后台任务使用。
    @discardableResult
    func runPass(now: Date = Date()) -> [DiskCacheTrimmer.Result] {
        queue.sync { performPass(now: now) }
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
        trimmers.map { trimmer in
            let result = trimmer.trim(now: now)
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
            let results = self.performPass(now: Date())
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
