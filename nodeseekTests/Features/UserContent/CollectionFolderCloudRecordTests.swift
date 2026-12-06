import CloudKit
import Testing
@testable import nodeseek

struct CollectionFolderCloudRecordTests {
    @Test func cloudEntryContainsOnlySyncFields() throws {
        let value = FolderSyncRecord(subject: .entry(uid: 3, postID: 7, folderID: "a"), sortIndex: -0.25,
                                     updatedAt: Date(timeIntervalSinceReferenceDate: 1234.56789), isDeleted: false)
        let record = try FolderCloudRecord.encode(value, fields: nil)
        #expect(Set(record.allKeys()) == ["uid", "postID", "folderID", "sortIndex", "updatedAt", "isDeleted"])
        #expect(try FolderCloudRecord.decode(record) == value)
        let restored = try FolderCloudRecord.encode(value, fields: FolderCloudRecord.systemFields(record))
        #expect(try FolderCloudRecord.decode(restored) == value)
    }

    @Test func twoStoresExchangeCloudRecordsWithoutTransferringTitles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = CollectionFolderStore(directory: directory.appendingPathComponent("phone"))
        let tablet = CollectionFolderStore(directory: directory.appendingPathComponent("tablet"))
        for store in [phone, tablet] { try store.transaction { $0.bindCloud(owner: "test") } }
        func send(from sender: CollectionFolderStore, to receiver: CollectionFolderStore) throws {
            let snapshot = try sender.snapshot()
            let batch = try snapshot.syncRecords.values.filter { snapshot.cloud?.pending.contains($0.key) == true }
                .map { try FolderCloudRecord.encode($0, fields: nil) }.map(FolderCloudRecord.decode)
            try receiver.transaction { $0.merge(batch) }
            try sender.transaction { $0.merge(batch) }
        }
        _ = try phone.update(uid: 7) { library in
            let folder = try library.createFolder(name: "收藏")
            try library.move([.init(postID: 42, title: "手机标题")], to: folder.id)
        }
        try send(from: phone, to: tablet)
        let emptyTitle = try #require(tablet.load(uid: 7).entries.first)
        #expect(emptyTitle.title.isEmpty)
        #expect(CollectionFolderPresentation.displayTitle(emptyTitle).contains("#42"))
        _ = try tablet.update(uid: 7) { $0.updateTitles(from: [.init(postID: 42, title: "平板标题")]) }
        #expect(try tablet.snapshot().cloud?.pending.isEmpty == true)
        _ = try tablet.update(uid: 7) { library in
            let folder = try library.createFolder(name: "离线整理")
            try library.move([.init(postID: 42, title: "平板标题")], to: folder.id)
        }
        try send(from: tablet, to: phone)
        #expect(phone.load(uid: 7).folderID(for: 42) == tablet.load(uid: 7).folderID(for: 42))
        #expect(phone.load(uid: 7).entries.first?.title == "手机标题")
        #expect(tablet.load(uid: 7).entries.first?.title == "平板标题")
    }

    @Test func malformedIdentityIsRejected() throws {
        let record = try FolderCloudRecord.encode(.init(subject: .entry(uid: 3, postID: 7, folderID: "a"),
                                                         sortIndex: 0, updatedAt: Date(), isDeleted: false), fields: nil)
        record["uid"] = 4
        #expect(throws: (any Error).self) { try FolderCloudRecord.decode(record) }
    }
}
