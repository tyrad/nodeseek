import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct CollectionFolderSyncTests {
    let time = Date(timeIntervalSinceReferenceDate: 123456.789)
    func entry(_ folder: String, uid: Int = 1, seconds: Double = 0, deleted: Bool = false) -> FolderSyncRecord {
        FolderSyncRecord(subject: .entry(uid: uid, postID: 10, folderID: folder), sortIndex: 0,
                         updatedAt: time.addingTimeInterval(seconds), isDeleted: deleted)
    }

    func folder(_ id: String, deleted: Bool = false) -> FolderSyncRecord {
        FolderSyncRecord(subject: .folder(id: id, name: "工作"), sortIndex: 0, updatedAt: time, isDeleted: deleted)
    }

    @Test func interruptedSaveAndLateReceipt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CollectionFolderStore(directory: directory)
        try store.transaction { $0.bindCloud(owner: "A") }
        let lib = try store.update(uid: 1) { lib in
            let f = try lib.createFolder(name: "one", now: time)
            try lib.move([CollectionFolderPost(postID: 10, title: "本机标题")], to: f.id, now: time)
        }
        let reopened = CollectionFolderStore(directory: directory)
        let old = try reopened.snapshot().syncRecords
        #expect(try reopened.snapshot().cloud?.pending == Set(old.keys))
        let id = try #require(lib.activeFolders.first?.id)
        _ = try reopened.update(uid: 1) { try $0.renameFolder(id: id, to: "two", now: time.addingTimeInterval(0.01)) }
        try reopened.transaction { $0.merge(Array(old.values)) }
        #expect(try reopened.snapshot().cloud?.pending == ["folder-" + id])
        #expect(reopened.load(uid: 1).folder(id: id)?.name == "two")
        #expect(reopened.load(uid: 1).entries.first?.title == "本机标题")
    }

    @Test func titleRefreshAndRemoteMoveAreIndependent() throws {
        var device = DeviceCollectionFolders()
        device.bindCloud(owner: "A")
        device.merge([folder("x"), folder("y"), entry("x"), entry("x", uid: 2)])
        var local = device.library(uid: 1)
        local.updateTitles(from: [.init(postID: 10, title: "标题")])
        device.apply(local)
        #expect(device.syncRecords["entry-1-10"] == entry("x"))
        device.merge([entry("y", seconds: 1)])
        #expect(device.library(uid: 1).entries.first?.title == "标题")
        #expect(device.library(uid: 1).folderID(for: 10) == "y")
        #expect(device.library(uid: 2).folderID(for: 10) == "x")
        #expect(device.library(uid: 2).entries.first?.title == "")
    }

    @Test func sameTimestampConvergesAndDeletedFolderDoesNotUndoNewerMove() {
        var a = DeviceCollectionFolders(), b = DeviceCollectionFolders()
        a.merge([entry("x"), entry("y")])
        b.merge([entry("y"), entry("x")])
        #expect(a.syncRecords == b.syncRecords)
        a.bindCloud(owner: "A")
        a.merge([folder("y", deleted: true)])
        a.detachDeletedFolders()
        #expect(a.syncRecords["entry-1-10"]?.isDeleted == true)
        a.merge([entry("z", seconds: 1)])
        #expect(a.syncRecords["entry-1-10"] == entry("z", seconds: 1))
    }

    @Test func switchingAccountKeepsLocalDataAndStartsCleanSession() {
        var device = DeviceCollectionFolders()
        device.bindCloud(owner: "A")
        device.merge([folder("x"), entry("x")])
        device.cloud?.checkpoint = Data([1])
        device.cloud?.legacyDatabaseToken = Data([3])
        device.cloud?.legacyZoneToken = Data([4])
        device.cloud?.legacySubscribed = true
        device.cloud?.systemFields = ["folder-x": Data([2])]
        device.cloud?.didImport = true
        device.bindCloud(owner: "B")
        #expect(device.cloud?.checkpoint == nil)
        #expect(device.cloud?.legacyDatabaseToken == nil)
        #expect(device.cloud?.legacyZoneToken == nil)
        #expect(device.cloud?.legacySubscribed == nil)
        #expect(device.cloud?.systemFields.isEmpty == true)
        #expect(device.cloud?.didImport == false)
        #expect(device.cloud?.pending == Set(device.syncRecords.keys))
        #expect(device.library(uid: 1).folderID(for: 10) == "x")
    }

    @Test func firstImportRedirectsOnlyUnambiguousPairs() {
        var device = DeviceCollectionFolders()
        device.merge([folder("local"), entry("local")])
        device.bindCloud(owner: "A")
        device.merge([folder("remote")])
        device.cloud?.systemFields["folder-remote"] = Data([1])
        device.completeFirstImport(now: time.addingTimeInterval(1))
        #expect(device.library(uid: 1).activeFolders.map(\.id) == ["remote"])
        #expect(device.library(uid: 1).folderID(for: 10) == "remote")
        #expect(device.cloud?.pending == ["folder-local", "entry-1-10"])
        device.merge([folder("another")])
        device.completeFirstImport()
        #expect(device.library(uid: 1).activeFolders.count == 2)
    }

    @Test func systemPurgeDoesNotReuploadCloudData() {
        var device = DeviceCollectionFolders()
        device.bindCloud(owner: "A")
        device.merge([folder("synced"), folder("local"), entry("synced")])
        device.cloud?.systemFields["folder-synced"] = Data([1])
        device.purgeCloudCache()
        #expect(Set(device.syncRecords.keys) == ["folder-local"])
        #expect(device.cloud?.pending == ["folder-local"])
    }

    @Test func expiredTombstoneRequiresReceiptAndPreservesConcurrentReassignment() {
        var device = DeviceCollectionFolders()
        device.bindCloud(owner: "A")
        let old = entry("x", deleted: true)
        device.merge([old])
        #expect(device.expiredTombstones().isEmpty)
        device.cloud?.systemFields[old.key] = Data([1])
        #expect(device.expiredTombstones() == [old.key])
        device.merge([entry("y", seconds: 1)])
        device.acceptHardDeletions([old.key])
        #expect(device.cloud?.pending == [old.key])
        #expect(device.syncRecords[old.key] == entry("y", seconds: 1))
    }
}
