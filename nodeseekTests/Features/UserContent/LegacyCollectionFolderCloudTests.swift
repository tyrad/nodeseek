import CloudKit
import Testing
@testable import nodeseek

@MainActor
struct LegacyCollectionFolderCloudTests {
    private final class Zone: LegacyFolderZoneAccess {
        var pages: [Result<LegacyFolderPage, Error>] = []
        var cursors: [Data?] = []
        var creates = 0
        var uploaded: [[CKRecord]] = []
        var write: (([CKRecord]) throws -> LegacyFolderWriteResult)?

        func create() async throws { creates += 1 }

        func fetch(since cursor: Data?) async throws -> LegacyFolderPage {
            cursors.append(cursor)
            return try pages.removeFirst().get()
        }

        func modify(saves: [CKRecord], deletes: [CKRecord.ID]) async throws -> LegacyFolderWriteResult {
            uploaded.append(saves)
            if let write { return try write(saves) }
            return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }),
                    Dictionary(uniqueKeysWithValues: deletes.map { ($0, .success(())) }))
        }
    }

    private func page(_ cursor: UInt8, _ records: [CKRecord] = [], more: Bool = false) -> Result<LegacyFolderPage, Error> {
        .success(.init(records: records, deletions: [], cursor: Data([cursor]), moreComing: more))
    }

    private func withStore(_ test: (CollectionFolderStore, Zone) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CollectionFolderStore(directory: directory)
        try store.transaction { $0.bindCloud(owner: "owner") }
        try await test(store, Zone())
    }

    @Test func failedSecondPageResumesAfterRestartBeforeFirstUpload() async throws {
        try await withStore { store, zone in
            let record = try FolderCloudRecord.encode(.init(subject: .folder(id: "remote", name: "工作"),
                sortIndex: 0, updatedAt: Date(), isDeleted: false), fields: nil)
            _ = try store.update(uid: 7) { _ = try $0.createFolder(name: "本机") }
            zone.pages = [page(1, [record], more: true), .failure(CKError(.networkUnavailable))]
            await #expect(throws: CKError.self) { try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone) }
            let interrupted = try #require(store.snapshot().cloud)
            #expect(interrupted.legacyZoneToken == Data([1]))
            #expect(!interrupted.didImport && !interrupted.pending.isEmpty && zone.uploaded.isEmpty)
            let reopened = CollectionFolderStore(directory: store.directory)
            zone.pages = [page(2)]
            try await LegacyCollectionFolderCloudDriver(store: reopened).synchronizeZone(zone)
            #expect(zone.cursors == [nil, Data([1]), Data([1])])
            #expect(try reopened.snapshot().cloud?.pending.isEmpty == true)
            #expect(try reopened.snapshot().cloud?.didImport == true)
            #expect(zone.uploaded.flatMap { $0 }.count == 1)
        }
    }

    @Test func expiredCursorRestartsFetchAndKeepsEngineCheckpointSeparate() async throws {
        try await withStore { store, zone in
            try store.transaction {
                $0.cloud?.legacyZoneToken = Data([3])
                $0.cloud?.checkpoint = Data([9])
            }
            zone.pages = [.failure(CKError(.changeTokenExpired)), page(4)]
            try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone)
            let cloud = try #require(store.snapshot().cloud)
            #expect(zone.cursors == [Data([3]), nil])
            #expect(cloud.legacyZoneToken == Data([4]))
            #expect(cloud.checkpoint == Data([9]))
        }
    }

    @Test func freshZoneCanBeCreatedAndOnlyMetadataIsUploaded() async throws {
        try await withStore { store, zone in
            _ = try store.update(uid: 2) {
                let f = try $0.createFolder(name: "同步")
                try $0.move([.init(postID: 8, title: "只在本机")], to: f.id)
            }
            zone.pages = [.failure(CKError(.zoneNotFound)), page(1)]
            try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone)
            #expect(zone.creates == 1)
            let entry = try #require(zone.uploaded.joined().first { $0.recordType == "CollectionFolderEntry" })
            #expect(Set(entry.allKeys()) == ["uid", "postID", "folderID", "sortIndex", "updatedAt", "isDeleted"])
            #expect(store.load(uid: 2).entries.first?.title == "只在本机")
        }
    }

    @Test func newerLocalEditSurvivesAnOlderAcknowledgement() async throws {
        try await withStore { store, zone in
            var folderID = ""
            _ = try store.update(uid: 1) { folderID = try $0.createFolder(name: "旧名").id }
            zone.pages = [page(1)]
            zone.write = { records in
                _ = try store.update(uid: 1) { try $0.renameFolder(id: folderID, to: "新名") }
                zone.write = nil
                return (Dictionary(uniqueKeysWithValues: records.map { ($0.recordID, .success($0)) }), [:])
            }
            try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone)
            #expect(zone.uploaded.compactMap { $0.first?["name"] as? String } == ["旧名", "新名"])
            #expect(try store.snapshot().cloud?.pending.isEmpty == true)
        }
    }

    @Test func partialWriteAcknowledgesOnlySuccessfulRecords() async throws {
        try await withStore { store, zone in
            _ = try store.update(uid: 2) {
                _ = try $0.createFolder(name: "甲")
                _ = try $0.createFolder(name: "乙")
            }
            zone.pages = [page(1)]
            zone.write = { records in
                ([records[0].recordID: .success(records[0]), records[1].recordID: .failure(CKError(.requestRateLimited))], [:])
            }
            await #expect(throws: CKError.self) { try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone) }
            let first = try #require(zone.uploaded.first)
            #expect(try store.snapshot().cloud?.pending == Set([first[1].recordID.recordName]))
            zone.pages = [page(2)]
            zone.write = nil
            try await LegacyCollectionFolderCloudDriver(store: store).synchronizeZone(zone)
            #expect(zone.uploaded.last?.map(\.recordID) == [first[1].recordID])
        }
    }
}
