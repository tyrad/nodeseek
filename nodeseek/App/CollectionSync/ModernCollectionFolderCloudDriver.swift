import CloudKit

@available(iOS 17, *)
@MainActor
final class ModernCollectionFolderCloudDriver: FolderCloudDriver, CKSyncEngineDelegate {
    private unowned let service: CollectionFolderCloudSync
    private var engine: CKSyncEngine?

    init(service: CollectionFolderCloudSync) { self.service = service }

    func synchronize(database: CKDatabase) async throws {
        guard let cloud = try service.store.snapshot().cloud else { throw CancellationError() }
        if !cloud.didImport {
            _ = try await database.save(FolderCloudRecord.zone)
            try Task.checkCancellation()
        }
        let checkpoint = try cloud.checkpoint.map { try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let engine = CKSyncEngine(.init(database: database, stateSerialization: checkpoint, delegate: self))
        self.engine = engine
        try await engine.fetchChanges(.init(scope: .zoneIDs([FolderCloudRecord.zone.zoneID])))
        try Task.checkCancellation()
        if !cloud.didImport { try service.completeFirstImport() }
        try enqueue(engine)
        if !engine.state.pendingRecordZoneChanges.isEmpty { try await engine.sendChanges() }
    }

    func stop() {
        if let engine { Task { await engine.cancelOperations() } }
        engine = nil
    }

    func localEdit() throws {
        if let engine { try enqueue(engine) }
    }

    private func enqueue(_ engine: CKSyncEngine) throws {
        let device = try service.store.snapshot()
        guard let cloud = device.cloud, cloud.didImport else { return }
        var required = Set(cloud.pending.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(FolderCloudRecord.id($0)) })
        required.formUnion(device.expiredTombstones().map { .deleteRecord(FolderCloudRecord.id($0)) })
        let queued = Set(engine.state.pendingRecordZoneChanges)
        let remove = queued.subtracting(required)
        let add = required.subtracting(queued)
        if !remove.isEmpty { engine.state.remove(pendingRecordZoneChanges: Array(remove)) }
        if !add.isEmpty { engine.state.add(pendingRecordZoneChanges: Array(add)) }
    }

    func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        .init(scope: .zoneIDs([FolderCloudRecord.zone.zoneID]))
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard service.driver === self, engine === syncEngine else { return nil }
        do {
            let device = try service.store.snapshot()
            guard let cloud = device.cloud, cloud.didImport else { return nil }
            let values = device.syncRecords
            let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
            var records: [CKRecord] = []
            for case let .saveRecord(id) in pending.prefix(200) {
                if cloud.pending.contains(id.recordName), let value = values[id.recordName] {
                    records.append(try FolderCloudRecord.encode(value, fields: cloud.systemFields[value.key]))
                }
            }
            let expired = device.expiredTombstones()
            let deletes = pending.prefix(200).compactMap { change -> CKRecord.ID? in
                if case .deleteRecord(let id) = change, expired.contains(id.recordName) { return id }
                return nil
            }
            return records.isEmpty && deletes.isEmpty ? nil : .init(recordsToSave: records, recordIDsToDelete: deletes)
        } catch { service.fail(error); return nil }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard service.driver === self, engine === syncEngine else { return }
        do {
            switch event {
            case .accountChange(let change):
                if case .signIn(let user) = change.changeType, try service.store.snapshot().cloud?.owner == user.recordName { return }
                service.reconnect()
            case .stateUpdate(let update):
                let data = try JSONEncoder().encode(update.stateSerialization)
                try service.store.transaction { $0.cloud?.checkpoint = data }
            case .fetchedRecordZoneChanges(let changes):
                try service.receive(changes.modifications.map(\.record), deleted: changes.deletions.map(\.recordID))
                try enqueue(syncEngine)
            case .sentRecordZoneChanges(let sent):
                var accepted = sent.savedRecords
                var missing: [CKRecord.ID] = []
                var deletions = sent.deletedRecordIDs
                var failure: CKError?
                for save in sent.failedRecordSaves {
                    switch save.error.code {
                    case .serverRecordChanged:
                        guard let server = save.error.serverRecord else { throw save.error }
                        accepted.append(server)
                    case .unknownItem: missing.append(save.record.recordID)
                    case .zoneNotFound:
                        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(FolderCloudRecord.zone)])
                        missing.append(save.record.recordID)
                    case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                        break // 引擎按服务端节流时间重试。
                    default: failure = save.error
                    }
                }
                for (id, error) in sent.failedRecordDeletes {
                    if error.code == .unknownItem { deletions.append(id) }
                    else { failure = error }
                }
                if !missing.isEmpty {
                    try service.store.transaction { device in
                        for id in missing {
                            device.cloud?.systemFields.removeValue(forKey: id.recordName)
                            device.cloud?.pending.insert(id.recordName)
                        }
                    }
                }
                try service.receive(accepted, deleted: deletions)
                try enqueue(syncEngine)
                if let failure { throw failure }
            case .fetchedDatabaseChanges(let changes):
                if let deletion = changes.deletions.first(where: { $0.zoneID == FolderCloudRecord.zone.zoneID }) {
                    if deletion.reason == .purged || deletion.reason == .encryptedDataReset {
                        try service.store.transaction { $0.purgeCloudCache() }
                        NotificationCenter.default.post(name: CollectionFolderCloudSync.recordsChanged, object: nil)
                        service.reconnect()
                        return
                    }
                    try service.store.transaction { device in
                        device.cloud?.systemFields = [:]
                        let keys = Set(device.syncRecords.keys)
                        device.cloud?.pending = keys
                    }
                    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(FolderCloudRecord.zone)])
                    try enqueue(syncEngine)
                }
            case .sentDatabaseChanges(let changes):
                if let failure = changes.failedZoneSaves.first { throw failure.error }
            case .didFetchRecordZoneChanges(let change):
                if let error = change.error { throw error }
                if try service.store.snapshot().cloud?.pending.isEmpty == true { try service.recordSyncDate() }
            case .didSendChanges:
                if try service.store.snapshot().cloud?.pending.isEmpty == true { try service.recordSyncDate() }
            default: break
            }
        } catch { service.fail(error) }
    }

}
