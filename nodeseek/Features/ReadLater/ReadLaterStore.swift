//
//  ReadLaterStore.swift
//  nodeseek
//

import Foundation

@MainActor
final class ReadLaterStore {
    static let didChangeNotification = Notification.Name("ReadLaterStore.didChange")
    static let shared = ReadLaterStore()

    private let file: ReadLaterFile
    private let writeQueue = DispatchQueue(label: "com.nodeseek.app.read-later-store")
    private var list: ReadLaterList
    /// 文件读不出来时为 false，此时不接受修改。
    private let isWritable: Bool

    init(file: ReadLaterFile = ReadLaterFile(url: ReadLaterFile.defaultURL())) {
        self.file = file
        do {
            list = try file.read()
            isWritable = true
        } catch {
            AppLog.error(.postDetail, "稍后阅读清单读取失败，保留原文件: \(error.localizedDescription)")
            list = ReadLaterList()
            isWritable = false
        }
    }

    var records: [ReadLaterRecord] { list.records }

    func contains(postID: String) -> Bool { list.record(postID: postID) != nil }

    @discardableResult
    func add(_ record: ReadLaterRecord) -> Bool { update { $0.add(record) } }

    @discardableResult
    func remove(postID: String) -> Bool { update { $0.remove(postID: postID) } }

    func markOpened(postID: String, at date: Date = Date()) {
        update { $0.markOpened(postID: postID, at: date) }
    }

    func updateProgress(postID: String, page: Int, title: String?, avatarURL: URL?) {
        update { $0.updateProgress(postID: postID, page: page, title: title, avatarURL: avatarURL) }
    }

    /// 返回清单能否保存，供界面决定提示成功还是失败。
    @discardableResult
    private func update(_ change: (inout ReadLaterList) -> Void) -> Bool {
        guard isWritable else { return false }
        var next = list
        change(&next)
        guard next != list else { return true }
        list = next
        let file = file
        writeQueue.async {
            do {
                try file.write(next)
            } catch {
                AppLog.error(.postDetail, "稍后阅读清单保存失败: \(error.localizedDescription)")
            }
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        return true
    }

    /// 等待排队中的写入完成。
    func flush() { writeQueue.sync {} }
}
