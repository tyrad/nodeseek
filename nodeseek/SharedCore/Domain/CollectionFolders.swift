//
//  CollectionFolders.swift
//  nodeseek
//
//  本机共用分类；收藏归属、帖子排序与数量按 NodeSeek 账号分开。
//  删除只打标记不真正移除，后续接 iCloud 同步时可以按 updatedAt 合并。
//

import Foundation

nonisolated struct CollectionFolder: Codable, Equatable, Sendable {
    let id: String
    var name: String
    var sortIndex: Double
    var updatedAt: Date
    var isDeleted: Bool
}

/// 一篇收藏帖子所在的分类。没有记录或已删除的记录都表示「未分类」。
nonisolated struct CollectionFolderEntry: Codable, Equatable, Sendable {
    let postID: Int
    var title: String
    var folderID: String
    var sortIndex: Double
    var updatedAt: Date
    var isDeleted: Bool
}

nonisolated struct CollectionFolderPost: Equatable, Sendable {
    let postID: Int
    let title: String
}

nonisolated enum CollectionFolderError: Error, Equatable {
    case emptyName
    case folderNotFound
}

nonisolated struct CollectionFolderLibrary: Equatable, Sendable {
    /// 相邻排序值的差小于这个数时重新编号，避免浮点精度耗尽。
    static let minimumSortGap = 1e-6

    let uid: Int
    /// 上一次完整读取的站点总数。还没读完时为 nil，0 表示已确认没有收藏。
    var cachedTotalCount: Int?
    private(set) var folders: [CollectionFolder]
    private(set) var entries: [CollectionFolderEntry]

    init(uid: Int, folders: [CollectionFolder] = [], entries: [CollectionFolderEntry] = []) {
        self.uid = uid
        self.folders = folders
        self.entries = entries
    }

    // MARK: 查询

    var activeFolders: [CollectionFolder] {
        folders.filter { !$0.isDeleted }.sorted(by: Self.folderOrder)
    }

    var hasFolders: Bool {
        folders.contains { !$0.isDeleted }
    }

    func folder(id: String) -> CollectionFolder? {
        folders.first { $0.id == id && !$0.isDeleted }
    }

    /// 帖子所在的分类；未分类返回 nil。
    func folderID(for postID: Int) -> String? {
        guard let entry = entries.first(where: { $0.postID == postID && !$0.isDeleted }),
              folder(id: entry.folderID) != nil else { return nil }
        return entry.folderID
    }

    func entries(in folderID: String) -> [CollectionFolderEntry] {
        entries.filter { !$0.isDeleted && $0.folderID == folderID }.sorted(by: Self.entryOrder)
    }

    func count(in folderID: String) -> Int {
        entries.reduce(0) { $0 + (!$1.isDeleted && $1.folderID == folderID ? 1 : 0) }
    }

    // MARK: 分类

    @discardableResult
    mutating func createFolder(name: String, now: Date = Date()) throws -> CollectionFolder {
        let name = try Self.normalizedName(name)
        let last = activeFolders.last?.sortIndex ?? -1
        let folder = CollectionFolder(id: UUID().uuidString, name: name, sortIndex: last + 1, updatedAt: now, isDeleted: false)
        folders.append(folder)
        return folder
    }

    mutating func renameFolder(id: String, to name: String, now: Date = Date()) throws {
        let name = try Self.normalizedName(name)
        guard let index = folders.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw CollectionFolderError.folderNotFound
        }
        guard folders[index].name != name else { return }
        folders[index].name = name
        folders[index].updatedAt = now
    }

    /// 删除分类后，其中的帖子回到未分类；官方收藏不受影响。
    mutating func deleteFolder(id: String, now: Date = Date()) {
        guard let index = folders.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { return }
        folders[index].isDeleted = true
        folders[index].updatedAt = now
        for i in entries.indices where entries[i].folderID == id && !entries[i].isDeleted {
            entries[i].isDeleted = true
            entries[i].updatedAt = now
        }
    }

    /// 按 activeFolders 的下标移动分类。
    mutating func moveFolder(from source: Int, to destination: Int, now: Date = Date()) {
        var ordered = activeFolders
        guard ordered.indices.contains(source), ordered.indices.contains(destination), source != destination else { return }
        let moving = ordered.remove(at: source)
        ordered.insert(moving, at: destination)
        let indexes = ordered.map(\.sortIndex)
        guard let newIndex = Self.sortIndex(at: destination, in: indexes) else {
            renumberFolders(ordered.map(\.id), now: now)
            return
        }
        updateFolder(id: moving.id) {
            $0.sortIndex = newIndex
            $0.updatedAt = now
        }
    }

    // MARK: 帖子

    /// 把帖子移到分类；folderID 为 nil 表示移回未分类。
    /// 移入的帖子按传入顺序排在该分类最前面，已在目标分类的帖子保持原位。
    mutating func move(_ posts: [CollectionFolderPost], to folderID: String?, now: Date = Date()) throws {
        guard let folderID else {
            let ids = Set(posts.map(\.postID))
            for i in entries.indices where ids.contains(entries[i].postID) && !entries[i].isDeleted {
                entries[i].isDeleted = true
                entries[i].updatedAt = now
            }
            return
        }
        guard folder(id: folderID) != nil else { throw CollectionFolderError.folderNotFound }
        var seen = Set<Int>()
        let incoming = posts.filter { seen.insert($0.postID).inserted && self.folderID(for: $0.postID) != folderID }
        guard !incoming.isEmpty else { return }
        let top = entries(in: folderID).first?.sortIndex ?? Double(incoming.count)
        for (offset, post) in incoming.enumerated() {
            let sortIndex = top - Double(incoming.count - offset)
            if let index = entries.firstIndex(where: { $0.postID == post.postID }) {
                entries[index].title = post.title
                entries[index].folderID = folderID
                entries[index].sortIndex = sortIndex
                entries[index].updatedAt = now
                entries[index].isDeleted = false
            } else {
                entries.append(CollectionFolderEntry(
                    postID: post.postID, title: post.title, folderID: folderID,
                    sortIndex: sortIndex, updatedAt: now, isDeleted: false
                ))
            }
        }
    }

    /// 在分类内拖动排序，只改被拖动的那一条；间隔耗尽时整体重新编号。
    mutating func moveEntry(in folderID: String, from source: Int, to destination: Int, now: Date = Date()) {
        var ordered = entries(in: folderID)
        guard ordered.indices.contains(source), ordered.indices.contains(destination), source != destination else { return }
        let moving = ordered.remove(at: source)
        ordered.insert(moving, at: destination)
        guard let newIndex = Self.sortIndex(at: destination, in: ordered.map(\.sortIndex)) else {
            let ids = ordered.map(\.postID)
            for (rank, postID) in ids.enumerated() {
                updateEntry(postID: postID) {
                    $0.sortIndex = Double(rank)
                    $0.updatedAt = now
                }
            }
            return
        }
        updateEntry(postID: moving.postID) {
            $0.sortIndex = newIndex
            $0.updatedAt = now
        }
    }

    /// 取消收藏成功后清掉分类记录。
    mutating func removePosts(_ postIDs: Set<Int>, now: Date = Date()) {
        if let total = cachedTotalCount { cachedTotalCount = max(0, total - postIDs.count) }
        for i in entries.indices where postIDs.contains(entries[i].postID) && !entries[i].isDeleted {
            entries[i].isDeleted = true
            entries[i].updatedAt = now
        }
    }

    /// 用站点返回的帖子更新分类里的标题。
    /// 站点列表里没有的帖子不移出分类：翻页途中有帖子被取消时后面的帖子会前移，列表可能漏帖，
    /// 分类只在本机明确操作（取消收藏、移出分类）时删除。
    mutating func updateTitles(from posts: [CollectionFolderPost]) {
        var titles: [Int: String] = [:]
        for post in posts where titles[post.postID] == nil { titles[post.postID] = post.title }
        for i in entries.indices where !entries[i].isDeleted {
            guard let title = titles[entries[i].postID], !title.isEmpty, title != entries[i].title else { continue }
            entries[i].title = title
        }
    }

    // MARK: 内部

    private static func normalizedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CollectionFolderError.emptyName }
        return trimmed
    }

    /// 取目标位置前后两项的中间值；没有足够间隔时返回 nil。
    private static func sortIndex(at position: Int, in indexes: [Double]) -> Double? {
        let before = position > 0 ? indexes[position - 1] : nil
        let after = position + 1 < indexes.count ? indexes[position + 1] : nil
        switch (before, after) {
        case let (b?, a?):
            guard a - b > minimumSortGap * 2 else { return nil }
            return (a + b) / 2
        case let (b?, nil):
            return b + 1
        case let (nil, a?):
            return a - 1
        case (nil, nil):
            return 0
        }
    }

    private mutating func renumberFolders(_ ids: [String], now: Date) {
        for (rank, id) in ids.enumerated() {
            updateFolder(id: id) {
                $0.sortIndex = Double(rank)
                $0.updatedAt = now
            }
        }
    }

    private mutating func updateFolder(id: String, _ change: (inout CollectionFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        change(&folders[index])
    }

    private mutating func updateEntry(postID: Int, _ change: (inout CollectionFolderEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.postID == postID }) else { return }
        change(&entries[index])
    }

    private static func folderOrder(_ lhs: CollectionFolder, _ rhs: CollectionFolder) -> Bool {
        lhs.sortIndex != rhs.sortIndex ? lhs.sortIndex < rhs.sortIndex : lhs.id < rhs.id
    }

    private static func entryOrder(_ lhs: CollectionFolderEntry, _ rhs: CollectionFolderEntry) -> Bool {
        lhs.sortIndex != rhs.sortIndex ? lhs.sortIndex < rhs.sortIndex : lhs.postID < rhs.postID
    }
}

/// 一次原子写入同时保存共享分类和各账号私有的帖子归属。
nonisolated struct DeviceCollectionFolders: Codable {
    struct Account: Codable {
        var cachedTotalCount: Int?
        var entries: [CollectionFolderEntry]
    }

    static let currentVersion = 1
    var version = currentVersion
    var folders: [CollectionFolder] = []
    var accounts: [Int: Account] = [:]

    var cloud: FolderCloudState?

    func library(uid: Int) -> CollectionFolderLibrary {
        let account = accounts[uid]
        var library = CollectionFolderLibrary(uid: uid, folders: folders, entries: account?.entries ?? [])
        library.cachedTotalCount = account?.cachedTotalCount
        return library
    }

    mutating func apply(_ next: CollectionFolderLibrary) {
        let previouslyActive = Set(folders.lazy.filter { !$0.isDeleted }.map(\.id))
        folders = next.folders
        accounts[next.uid] = Account(cachedTotalCount: next.cachedTotalCount, entries: next.entries)

        let deleted = folders.filter { $0.isDeleted && previouslyActive.contains($0.id) }
        guard !deleted.isEmpty else { return }
        let dates = Dictionary(uniqueKeysWithValues: deleted.map { ($0.id, $0.updatedAt) })
        for uid in Array(accounts.keys) where uid != next.uid {
            guard var account = accounts[uid] else { continue }
            for i in account.entries.indices where !account.entries[i].isDeleted {
                if let date = dates[account.entries[i].folderID] {
                    account.entries[i].isDeleted = true
                    account.entries[i].updatedAt = date
                }
            }
            accounts[uid] = account
        }
    }
}

nonisolated final class CollectionFolderStore: @unchecked Sendable {
    static let didEdit = Notification.Name("CollectionFolderStore.didEdit")
    let directory: URL
    private let fileManager: FileManager
    private static let lock = NSLock()

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let base = (try? fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("CollectionFolders", isDirectory: true)
    }

    private var deviceFile: URL { directory.appendingPathComponent("device.json") }

    func load(uid: Int) -> CollectionFolderLibrary {
        Self.lock.withLock { (try? read().library(uid: uid)) ?? CollectionFolderLibrary(uid: uid) }
    }

    func update(uid: Int, _ change: (inout CollectionFolderLibrary) throws -> Void) throws -> CollectionFolderLibrary {
        var notify = false
        let result = try Self.lock.withLock {
            var device = try read()
            let previous = device.library(uid: uid)
            var next = previous
            try change(&next)
            if next != previous {
                let before = device.cloud == nil ? nil : device.syncRecords
                device.apply(next)
                if let before {
                    let changed = device.syncRecords.filter { before[$0.key] != $0.value }.keys
                    device.cloud?.pending.formUnion(changed)
                    notify = !changed.isEmpty
                }
                try write(device)
            }
            return next
        }
        if notify { NotificationCenter.default.post(name: Self.didEdit, object: directory) }
        return result
    }

    func snapshot() throws -> DeviceCollectionFolders {
        try Self.lock.withLock { try read() }
    }

    func transaction(_ change: (inout DeviceCollectionFolders) throws -> Void) throws {
        try Self.lock.withLock {
            var device = try read()
            try change(&device)
            try write(device)
        }
    }

    private func read() throws -> DeviceCollectionFolders {
        let data: Data
        do {
            data = try Data(contentsOf: deviceFile)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return DeviceCollectionFolders()
        }
        // 新格式不可读时保留原文件，写操作也会在这里停止，避免覆盖现有收藏分类。
        let device = try Self.decoder.decode(DeviceCollectionFolders.self, from: data)
        guard device.version == DeviceCollectionFolders.currentVersion else { throw CocoaError(.fileReadCorruptFile) }
        return device
    }

    private func write(_ device: DeviceCollectionFolders) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(device).write(to: deviceFile, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let seconds = try? value.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            let legacy = try value.decode(String.self)
            guard let date = ISO8601DateFormatter().date(from: legacy) else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid collection date")
            }
            return date
        }
        return decoder
    }()
}
