//
//  ReadLaterList.swift
//  nodeseek
//
//  稍后阅读清单：只存在本机，各账号共用，与站点收藏、浏览记录互不影响。
//

import Foundation

nonisolated struct ReadLaterRecord: Codable, Equatable, Sendable {
    let postID: String
    var title: String
    var url: URL
    var avatarURL: URL?
    var addedAt: Date
    /// 上次看到的评论页，从 1 开始。
    var page: Int
    /// 从清单里打开过的时间；没打开过为 nil。
    var openedAt: Date?

    init(
        postID: String,
        title: String,
        url: URL,
        avatarURL: URL? = nil,
        addedAt: Date = Date(),
        page: Int = 1,
        openedAt: Date? = nil
    ) {
        self.postID = postID
        self.title = title
        self.url = url
        self.avatarURL = avatarURL
        self.addedAt = addedAt
        self.page = max(1, page)
        self.openedAt = openedAt
    }
}

nonisolated struct ReadLaterList: Codable, Equatable, Sendable {
    static let currentVersion = 1

    private(set) var version = Self.currentVersion
    /// 最新加入的在最前面。
    private(set) var records: [ReadLaterRecord] = []

    init() {}

    func record(postID: String) -> ReadLaterRecord? {
        records.first { $0.postID == postID }
    }

    /// 重复加入时移到最前，并以新内容为准。
    mutating func add(_ record: ReadLaterRecord) {
        records.removeAll { $0.postID == record.postID }
        records.insert(record, at: 0)
    }

    mutating func remove(postID: String) {
        records.removeAll { $0.postID == postID }
    }

    mutating func markOpened(postID: String, at date: Date) {
        update(postID) { $0.openedAt = date }
    }

    /// 只更新已在清单里的帖子；加入时标题可能还没加载出来，这里一并补上。
    mutating func updateProgress(postID: String, page: Int, title: String? = nil, avatarURL: URL? = nil) {
        update(postID) {
            $0.page = max(1, page)
            if let title, !title.isEmpty { $0.title = title }
            if let avatarURL { $0.avatarURL = avatarURL }
        }
    }

    private mutating func update(_ postID: String, _ change: (inout ReadLaterRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.postID == postID }) else { return }
        change(&records[index])
    }
}

/// 清单文件。内容不可读或版本不支持时保留原文件并停止写入，避免覆盖用户数据。
nonisolated struct ReadLaterFile: Sendable {
    let url: URL

    static func defaultURL(fileManager: FileManager = .default) -> URL {
        let base = (try? fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("ReadLater", isDirectory: true).appendingPathComponent("list.json")
    }

    func read() throws -> ReadLaterList {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return ReadLaterList()
        }
        let list = try JSONDecoder().decode(ReadLaterList.self, from: data)
        guard list.version == ReadLaterList.currentVersion else { throw CocoaError(.fileReadCorruptFile) }
        return list
    }

    func write(_ list: ReadLaterList) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: url, options: .atomic)
    }
}
