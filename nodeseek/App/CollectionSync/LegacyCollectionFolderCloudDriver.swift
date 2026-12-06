import CloudKit

/// iOS 15/16 的增量游标只供本驱动使用，升级系统后由 CKSyncEngine 建立自己的进度。
@MainActor
final class LegacyCollectionFolderCloudDriver: FolderCloudDriver {
    static let subscriptionID = "CollectionFolders.private.changes"
    private(set) var appliedChanges = false
    private let store: CollectionFolderStore

    init(store: CollectionFolderStore) { self.store = store }

    func synchronize(database: CKDatabase) async throws {
        try await readDatabaseChanges(database)
        try await synchronizeZone(LegacyFolderZone(database: database))
        if try store.snapshot().cloud?.legacySubscribed != true {
            let subscription = CKRecordZoneSubscription(zoneID: FolderCloudRecord.zone.zoneID,
                                                        subscriptionID: Self.subscriptionID)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await database.save(subscription)
            try Task.checkCancellation()
            try store.transaction { $0.cloud?.legacySubscribed = true }
        }
    }

    private func readDatabaseChanges(_ database: CKDatabase) async throws {
        var token = try Self.decodeToken(store.snapshot().cloud?.legacyDatabaseToken)
        while true {
            try Task.checkCancellation()
            do {
                let page = try await database.databaseChanges(since: token)
                try Task.checkCancellation()
                let deleted = page.deletions.filter { $0.zoneID == FolderCloudRecord.zone.zoneID }
                let cursor = try Self.encodeToken(page.changeToken)
                try store.transaction { device in
                    if !deleted.isEmpty {
                        if deleted.contains(where: { $0.purged }) { device.purgeCloudCache() }
                        else { device.resetLegacyZone() }
                    }
                    device.cloud?.legacyDatabaseToken = cursor
                }
                if !deleted.isEmpty { notifyChanges() }
                if !page.moreComing { return }
                token = page.changeToken
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                try Task.checkCancellation()
                token = nil
                try store.transaction { $0.cloud?.legacyDatabaseToken = nil }
            }
        }
    }

    func synchronizeZone(_ zone: any LegacyFolderZoneAccess) async throws {
        let state = try store.snapshot().cloud
        var token = state?.legacyZoneToken
        var createdZone = false
        while true {
            try Task.checkCancellation()
            do {
                let page = try await zone.fetch(since: token)
                try Task.checkCancellation()
                try store.transaction { device in
                    try device.receiveCloudRecords(page.records, deleted: page.deletions)
                    device.cloud?.legacyZoneToken = page.cursor
                    if !page.moreComing { device.completeFirstImport() }
                }
                if !page.records.isEmpty || !page.deletions.isEmpty || (state?.didImport == false && !page.moreComing) {
                    notifyChanges()
                }
                if !page.moreComing { break }
                token = page.cursor
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                try Task.checkCancellation()
                token = nil
                try store.transaction { $0.cloud?.legacyZoneToken = nil }
            } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) && !createdZone {
                try Task.checkCancellation()
                try store.transaction { device in
                    if error.code == .userDeletedZone { device.purgeCloudCache() }
                    else { device.resetLegacyZone() }
                }
                notifyChanges()
                createdZone = true
                token = nil
                try await zone.create()
            }
        }
        while true {
            try Task.checkCancellation()
            let device = try store.snapshot()
            guard let cloud = device.cloud else { throw CancellationError() }
            let values = device.syncRecords
            let keys = cloud.pending.sorted().prefix(200)
            let saves = try keys.map { key in
                guard let value = values[key] else { throw CocoaError(.coderInvalidValue) }
                return try FolderCloudRecord.encode(value, fields: cloud.systemFields[key])
            }
            let deletes = device.expiredTombstones().sorted().prefix(200 - saves.count).map(FolderCloudRecord.id)
            if saves.isEmpty && deletes.isEmpty { return }
            let result = try await zone.modify(saves: saves, deletes: deletes)
            try Task.checkCancellation()
            try apply(result)
        }
    }

    private func apply(_ result: LegacyFolderWriteResult) throws {
        var records: [CKRecord] = []
        var missing: [String] = []
        var deleted: [CKRecord.ID] = []
        var failure: Error?
        for (id, save) in result.saveResults {
            do { records.append(try save.get()) }
            catch let error as CKError where error.code == .serverRecordChanged {
                if let remote = error.serverRecord { records.append(remote) } else { failure = error }
            } catch let error as CKError where error.code == .unknownItem {
                missing.append(id.recordName)
            }
            catch { failure = error }
        }
        for (id, deletion) in result.deleteResults {
            do { _ = try deletion.get(); deleted.append(id) }
            catch let error as CKError where error.code == .unknownItem { deleted.append(id) }
            catch { failure = error }
        }
        try store.transaction { device in
            try device.receiveCloudRecords(records, deleted: deleted)
            for key in missing {
                // 只有旧的 change tag 才需要清除重传，避免不断重发同一个无效请求。
                if device.cloud?.systemFields.removeValue(forKey: key) == nil { failure = CKError(.unknownItem) }
            }
        }
        if !records.isEmpty || !deleted.isEmpty { notifyChanges() }
        if let failure { throw failure }
    }

    private func notifyChanges() {
        appliedChanges = true
        NotificationCenter.default.post(name: CollectionFolderCloudSync.recordsChanged, object: nil)
    }

    fileprivate static func decodeToken(_ data: Data?) throws -> CKServerChangeToken? {
        try data.map {
            guard let token = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) else {
                throw CocoaError(.coderReadCorrupt)
            }
            return token
        }
    }

    fileprivate static func encodeToken(_ token: CKServerChangeToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }
}

private extension DeviceCollectionFolders {
    mutating func resetLegacyZone() {
        cloud?.legacyZoneToken = nil
        cloud?.legacySubscribed = nil
        cloud?.systemFields = [:]
        let pending = Set(syncRecords.keys)
        cloud?.pending = pending
    }
}

struct LegacyFolderPage {
    let records: [CKRecord]
    let deletions: [CKRecord.ID]
    let cursor: Data
    let moreComing: Bool
}

typealias LegacyFolderWriteResult = (saveResults: [CKRecord.ID: Result<CKRecord, Error>],
                                    deleteResults: [CKRecord.ID: Result<Void, Error>])

@MainActor
protocol LegacyFolderZoneAccess {
    func fetch(since cursor: Data?) async throws -> LegacyFolderPage
    func create() async throws
    func modify(saves: [CKRecord], deletes: [CKRecord.ID]) async throws -> LegacyFolderWriteResult
}

private struct LegacyFolderZone: LegacyFolderZoneAccess {
    let database: CKDatabase

    func fetch(since cursor: Data?) async throws -> LegacyFolderPage {
        let token = try LegacyCollectionFolderCloudDriver.decodeToken(cursor)
        let page = try await database.recordZoneChanges(inZoneWith: FolderCloudRecord.zone.zoneID, since: token)
        return LegacyFolderPage(records: try page.modificationResultsByID.values.map { try $0.get().record },
                                deletions: page.deletions.map(\.recordID),
                                cursor: try LegacyCollectionFolderCloudDriver.encodeToken(page.changeToken),
                                moreComing: page.moreComing)
    }

    func create() async throws {
        _ = try await database.save(FolderCloudRecord.zone)
    }

    func modify(saves: [CKRecord], deletes: [CKRecord.ID]) async throws -> LegacyFolderWriteResult {
        try await database.modifyRecords(saving: saves, deleting: deletes, savePolicy: .ifServerRecordUnchanged, atomically: false)
    }
}
