import Foundation

/// 只有这里声明的字段可以跨设备传输。标题和篇数始终由本机维护。
nonisolated struct FolderSyncRecord: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        case folder(id: String, name: String)
        case entry(uid: Int, postID: Int, folderID: String)
    }

    let subject: Subject
    let sortIndex: Double
    let updatedAt: Date
    let isDeleted: Bool

    var key: String {
        switch subject {
        case .folder(let id, _): "folder-\(id)"
        case .entry(let uid, let postID, _): "entry-\(uid)-\(postID)"
        }
    }

    private var value: String {
        switch subject {
        case .folder(_, let name): name
        case .entry(_, _, let folderID): folderID
        }
    }

    func wins(over other: Self) -> Bool {
        if updatedAt != other.updatedAt { return updatedAt > other.updatedAt }
        if isDeleted != other.isDeleted { return isDeleted }
        if value != other.value { return value > other.value }
        return sortIndex > other.sortIndex
    }
}

nonisolated struct FolderCloudState: Codable {
    let owner: String
    var pending: Set<String>
    var systemFields: [String: Data] = [:]
    var checkpoint: Data?
    var legacyDatabaseToken: Data?
    var legacyZoneToken: Data?
    var legacySubscribed: Bool?
    var didImport = false
    var lastSync: Date?
}

nonisolated extension DeviceCollectionFolders {
    var syncRecords: [String: FolderSyncRecord] {
        var result: [String: FolderSyncRecord] = [:]
        for f in folders {
            let record = FolderSyncRecord(subject: .folder(id: f.id, name: f.name), sortIndex: f.sortIndex,
                                          updatedAt: f.updatedAt, isDeleted: f.isDeleted)
            result[record.key] = record
        }
        for (uid, account) in accounts {
            for e in account.entries {
                let record = FolderSyncRecord(subject: .entry(uid: uid, postID: e.postID, folderID: e.folderID),
                                              sortIndex: e.sortIndex, updatedAt: e.updatedAt, isDeleted: e.isDeleted)
                result[record.key] = record
            }
        }
        return result
    }

    mutating func bindCloud(owner: String) {
        guard cloud?.owner != owner else { return }
        cloud = FolderCloudState(owner: owner, pending: Set(syncRecords.keys))
    }

    /// 每批只建立一次索引，保留各账号本机标题。回执和下载使用同一套合并规则。
    mutating func merge(_ remote: [FolderSyncRecord]) {
        var local = syncRecords
        var folderIndex = Dictionary(uniqueKeysWithValues: folders.indices.map { (folders[$0].id, $0) })
        var entryIndex = accounts.mapValues { account in
            Dictionary(uniqueKeysWithValues: account.entries.indices.map { (account.entries[$0].postID, $0) })
        }
        for record in remote {
            if let existing = local[record.key], existing.wins(over: record) {
                cloud?.pending.insert(record.key)
                continue
            }
            local[record.key] = record
            cloud?.pending.remove(record.key)
            switch record.subject {
            case let .folder(id, name):
                let folder = CollectionFolder(id: id, name: name, sortIndex: record.sortIndex,
                                              updatedAt: record.updatedAt, isDeleted: record.isDeleted)
                if let index = folderIndex[id] { folders[index] = folder }
                else {
                    folderIndex[id] = folders.count
                    folders.append(folder)
                }
            case let .entry(uid, postID, folderID):
                let index = entryIndex[uid]?[postID]
                let title = index.flatMap { accounts[uid]?.entries[$0].title } ?? ""
                let entry = CollectionFolderEntry(postID: postID, title: title, folderID: folderID,
                                                  sortIndex: record.sortIndex, updatedAt: record.updatedAt, isDeleted: record.isDeleted)
                if let index { accounts[uid]?.entries[index] = entry }
                else {
                    entryIndex[uid, default: [:]][postID] = accounts[uid]?.entries.count ?? 0
                    accounts[uid, default: Account(entries: [])].entries.append(entry)
                }
            }
        }
    }
}

nonisolated extension DeviceCollectionFolders {
    /// 首次导入时，只合并能一对一匹配的本地与云端分类。保留云端 UUID，避免重写其他设备的归属。
    mutating func completeFirstImport(now: Date = Date()) {
        guard let cloud, !cloud.didImport else { return }
        let groups = Dictionary(grouping: folders.indices.filter { !folders[$0].isDeleted }) { folders[$0].name }
        var redirects: [String: String] = [:]
        for indices in groups.values where indices.count == 2 {
            let remote = indices.filter { cloud.systemFields["folder-" + folders[$0].id] != nil }
            guard remote.count == 1, let keep = remote.first, let remove = indices.first(where: { $0 != keep }) else { continue }
            redirects[folders[remove].id] = folders[keep].id
            folders[remove].isDeleted = true
            folders[remove].updatedAt = max(now, folders[remove].updatedAt.addingTimeInterval(0.001))
            self.cloud?.pending.insert("folder-" + folders[remove].id)
        }
        if !redirects.isEmpty {
            for uid in accounts.keys {
                guard var account = accounts[uid] else { continue }
                for i in account.entries.indices where !account.entries[i].isDeleted {
                    guard let id = redirects[account.entries[i].folderID] else { continue }
                    account.entries[i].folderID = id
                    account.entries[i].updatedAt = max(now, account.entries[i].updatedAt.addingTimeInterval(0.001))
                    self.cloud?.pending.insert("entry-\(uid)-\(account.entries[i].postID)")
                }
                accounts[uid] = account
            }
        }
        self.cloud?.didImport = true
    }
}

nonisolated extension DeviceCollectionFolders {
    /// 收到分类墓碑时，其他设备可能还有本机未见过的归属。只结束该归属的旧版本，
    /// 以便另一设备上更新的「移到别的分类」仍能胜出。
    mutating func detachDeletedFolders() {
        let deleted = Set(folders.lazy.filter(\.isDeleted).map(\.id))
        guard !deleted.isEmpty else { return }
        for uid in accounts.keys {
            guard var account = accounts[uid] else { continue }
            for i in account.entries.indices where !account.entries[i].isDeleted && deleted.contains(account.entries[i].folderID) {
                account.entries[i].isDeleted = true
                cloud?.pending.insert("entry-\(uid)-\(account.entries[i].postID)")
            }
            accounts[uid] = account
        }
    }

    /// 云端确认已删除后才清掉本地墓碑；期间重新归类的记录仍须上传。
    mutating func acceptHardDeletions(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        folders.removeAll { $0.isDeleted && keys.contains("folder-" + $0.id) }
        for uid in accounts.keys {
            accounts[uid]?.entries.removeAll { $0.isDeleted && keys.contains("entry-\(uid)-\($0.postID)") }
        }
        let remaining = syncRecords
        for key in keys {
            cloud?.systemFields.removeValue(forKey: key)
            if remaining[key] != nil { cloud?.pending.insert(key) }
            else { cloud?.pending.remove(key) }
        }
    }

    func expiredTombstones(now: Date = Date()) -> Set<String> {
        guard let cloud else { return [] }
        let cutoff = now.addingTimeInterval(-90 * 86400)
        return Set(syncRecords.values.lazy.filter {
            $0.isDeleted && $0.updatedAt < cutoff && cloud.systemFields[$0.key] != nil && !cloud.pending.contains($0.key)
        }.map(\.key))
    }
}

nonisolated extension DeviceCollectionFolders {
    /// 用户在系统设置里抹掉了 iCloud 数据。仅保留从未同步过的本机分类。
    mutating func purgeCloudCache() {
        guard let previous = cloud else { return }
        let known = previous.systemFields
        let removed = Set(folders.compactMap { known["folder-" + $0.id] == nil ? nil : $0.id })
        folders.removeAll { removed.contains($0.id) }
        for uid in accounts.keys {
            accounts[uid]?.entries.removeAll { entry in
                removed.contains(entry.folderID) || known["entry-\(uid)-\(entry.postID)"] != nil
            }
        }
        cloud = nil
        bindCloud(owner: previous.owner)
    }
}
