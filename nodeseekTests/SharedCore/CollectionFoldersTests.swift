//
//  CollectionFoldersTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct CollectionFolderLibraryTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 2_000)

    private func post(_ id: Int) -> CollectionFolderPost {
        CollectionFolderPost(postID: id, title: "帖子 \(id)")
    }

    // MARK: 分类

    @Test func createFolderTrimsNameAndAppendsToEnd() throws {
        var library = CollectionFolderLibrary(uid: 1)
        #expect(!library.hasFolders)
        let a = try library.createFolder(name: "  服务器 ")
        let b = try library.createFolder(name: "教程")
        #expect(a.name == "服务器")
        #expect(library.activeFolders.map(\.id) == [a.id, b.id])
        #expect(library.hasFolders)
    }

    @Test func emptyOrBlankNamesAreRejected() {
        var library = CollectionFolderLibrary(uid: 1)
        #expect(throws: CollectionFolderError.emptyName) { try library.createFolder(name: "") }
        #expect(throws: CollectionFolderError.emptyName) { try library.createFolder(name: " \n ") }
    }

    @Test func duplicateNamesAreAllowed() throws {
        var library = CollectionFolderLibrary(uid: 1)
        try library.createFolder(name: "杂")
        try library.createFolder(name: "杂")
        #expect(library.activeFolders.count == 2)
    }

    @Test func renameUpdatesNameAndTimestamp() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "服务器", now: t0)
        try library.renameFolder(id: folder.id, to: " VPS ", now: t1)
        #expect(library.folder(id: folder.id)?.name == "VPS")
        #expect(library.folder(id: folder.id)?.updatedAt == t1)
        #expect(throws: CollectionFolderError.emptyName) { try library.renameFolder(id: folder.id, to: " ") }
        #expect(throws: CollectionFolderError.folderNotFound) { try library.renameFolder(id: "missing", to: "x") }
    }

    @Test func deleteFolderSendsPostsBackToUncategorizedAsTombstones() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "服务器", now: t0)
        try library.move([post(1), post(2)], to: folder.id, now: t0)
        library.deleteFolder(id: folder.id, now: t1)

        #expect(!library.hasFolders)
        #expect(library.folderID(for: 1) == nil)
        #expect(library.folderID(for: 2) == nil)
        // 软删除：记录还在，便于以后同步
        #expect(library.folders.count == 1)
        #expect(library.folders[0].isDeleted)
        #expect(library.entries.allSatisfy { $0.isDeleted && $0.updatedAt == t1 })
    }

    @Test func moveFolderReordersAndOnlyTouchesMovedFolder() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let a = try library.createFolder(name: "A", now: t0)
        let b = try library.createFolder(name: "B", now: t0)
        let c = try library.createFolder(name: "C", now: t0)
        library.moveFolder(from: 2, to: 0, now: t1)
        #expect(library.activeFolders.map(\.id) == [c.id, a.id, b.id])
        #expect(library.folder(id: c.id)?.updatedAt == t1)
        #expect(library.folder(id: a.id)?.updatedAt == t0)

        library.moveFolder(from: 0, to: 1, now: t1)
        #expect(library.activeFolders.map(\.id) == [a.id, c.id, b.id])
    }

    // MARK: 帖子归属

    @Test func movedPostsGoToTopOfFolderInGivenOrder() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "服务器")
        try library.move([post(1)], to: folder.id)
        try library.move([post(2), post(3)], to: folder.id)
        #expect(library.entries(in: folder.id).map(\.postID) == [2, 3, 1])
        #expect(library.count(in: folder.id) == 3)
    }

    @Test func movingPostAlreadyInFolderKeepsItsPosition() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "服务器")
        try library.move([post(1), post(2)], to: folder.id)
        try library.move([post(2)], to: folder.id)
        #expect(library.entries(in: folder.id).map(\.postID) == [1, 2])
    }

    @Test func movingBetweenFoldersAndBackToUncategorized() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let a = try library.createFolder(name: "A")
        let b = try library.createFolder(name: "B")
        try library.move([post(1)], to: a.id)
        try library.move([post(1)], to: b.id)
        #expect(library.folderID(for: 1) == b.id)
        #expect(library.count(in: a.id) == 0)
        try library.move([post(1)], to: nil)
        #expect(library.folderID(for: 1) == nil)
        #expect(library.entries.count == 1)
    }

    @Test func movingToUnknownFolderThrows() {
        var library = CollectionFolderLibrary(uid: 1)
        #expect(throws: CollectionFolderError.folderNotFound) { try library.move([post(1)], to: "missing") }
    }

    @Test func duplicatePostsInOneMoveAreStoredOnce() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(1)], to: folder.id)
        #expect(library.entries.count == 1)
    }

    // MARK: 帖子排序

    @Test func dragReorderOnlyChangesMovedEntry() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(2), post(3), post(4)], to: folder.id, now: t0)
        library.moveEntry(in: folder.id, from: 3, to: 1, now: t1)
        #expect(library.entries(in: folder.id).map(\.postID) == [1, 4, 2, 3])
        let changed = library.entries.filter { $0.updatedAt == t1 }.map(\.postID)
        #expect(changed == [4])

        library.moveEntry(in: folder.id, from: 0, to: 3, now: t1)
        #expect(library.entries(in: folder.id).map(\.postID) == [4, 2, 3, 1])
    }

    @Test func repeatedInsertsIntoSameGapRenumberWithoutLosingOrder() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(2), post(3)], to: folder.id)
        // 反复把最后一条拖到第 1 位和第 2 位之间，间隔会不断减半直到触发重新编号
        for _ in 0..<80 {
            library.moveEntry(in: folder.id, from: 2, to: 1)
        }
        let ordered = library.entries(in: folder.id)
        #expect(Set(ordered.map(\.postID)) == [1, 2, 3])
        #expect(ordered.first?.postID == 1)
        let indexes = ordered.map(\.sortIndex)
        #expect(zip(indexes, indexes.dropFirst()).allSatisfy { $1 - $0 > CollectionFolderLibrary.minimumSortGap })
    }

    @Test func movingEntryOutOfRangeIsIgnored() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(2)], to: folder.id)
        library.moveEntry(in: folder.id, from: 0, to: 5)
        library.moveEntry(in: folder.id, from: 1, to: 1)
        #expect(library.entries(in: folder.id).map(\.postID) == [1, 2])
    }

    // MARK: 与站点同步

    @Test func siteListUpdatesTitlesButNeverRemovesFolderPosts() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(2)], to: folder.id)
        library.updateTitles(from: [CollectionFolderPost(postID: 1, title: "新标题"), post(9)])
        library.updateTitles(from: [])
        // 站点列表里没有第 2 篇也不移出分类
        #expect(library.entries(in: folder.id).map(\.postID) == [1, 2])
        #expect(library.entries(in: folder.id).first?.title == "新标题")
        // 网页端新收藏的帖子不建记录，自然算未分类
        #expect(library.folderID(for: 9) == nil)
    }

    @Test func reconcileKeepsTitleWhenSiteReturnsEmptyTitle() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1)], to: folder.id)
        library.updateTitles(from: [CollectionFolderPost(postID: 1, title: "")])
        #expect(library.entries(in: folder.id).first?.title == "帖子 1")
    }

    @Test func removePostsClearsFolderMembership() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([post(1), post(2)], to: folder.id)
        library.removePosts([2])
        #expect(library.entries(in: folder.id).map(\.postID) == [1])
    }
}

@Suite(.serialized)
struct CollectionFolderStoreTests {
    private func makeStore() throws -> (CollectionFolderStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-folders-\(UUID().uuidString)", isDirectory: true)
        return (CollectionFolderStore(directory: directory), directory)
    }

    @Test func missingFileLoadsEmptyLibrary() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = store.load(uid: 7)
        #expect(library.uid == 7)
        #expect(!library.hasFolders)
    }

    @Test func saveThenLoadRoundTrips() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var library = CollectionFolderLibrary(uid: 7)
        let folder = try library.createFolder(name: "服务器", now: Date(timeIntervalSince1970: 1_000))
        try library.move([CollectionFolderPost(postID: 3, title: "标题")], to: folder.id, now: Date(timeIntervalSince1970: 1_000))
        _ = try store.update(uid: library.uid) { $0 = library }

        let reloaded = CollectionFolderStore(directory: directory).load(uid: 7)
        #expect(reloaded == library)
    }

    @Test func accountsShareFoldersButKeepMembershipOrderAndCountsSeparate() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let posts = [1, 2].map { CollectionFolderPost(postID: $0, title: "A-\($0)") }
        let first = try store.update(uid: 1) { library in
            let folder = try library.createFolder(name: "服务器")
            try library.createFolder(name: "其他")
            try library.move(posts, to: folder.id)
            library.cachedTotalCount = 32
        }
        let id = try #require(first.activeFolders.first?.id)
        let other = CollectionFolderStore(directory: directory)
        let second = other.load(uid: 2)
        #expect(second.activeFolders.map(\.id) == first.activeFolders.map(\.id))
        #expect(second.activeFolders.map(\.name) == ["服务器", "其他"])
        #expect(second.entries.isEmpty && second.cachedTotalCount == nil)
        _ = try other.update(uid: 2) { library in
            try library.renameFolder(id: id, to: "主机")
            library.moveFolder(from: 0, to: 1)
            try library.move([CollectionFolderPost(postID: 2, title: "B-2")], to: id)
            library.cachedTotalCount = 7
        }
        let refreshed = store.load(uid: 1)
        #expect(refreshed.activeFolders.map(\.name) == ["其他", "主机"])
        #expect(refreshed.entries(in: id).map(\.title) == ["A-1", "A-2"])
        #expect(refreshed.cachedTotalCount == 32)
        _ = try store.update(uid: 1) { $0.deleteFolder(id: id) }
        for uid in [1, 2] {
            let result = other.load(uid: uid)
            #expect(result.folder(id: id) == nil && result.count(in: id) == 0)
            let allDeleted = result.entries.allSatisfy(\.isDeleted)
            #expect(allDeleted)
            #expect(result.cachedTotalCount == (uid == 1 ? 32 : 7))
        }
    }

    @Test(arguments: ["{ broken", #"{"version":99,"folders":[],"accounts":{}}"#])
    func unreadableOrUnsupportedDeviceFileIsPreserved(_ contents: String) throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("device.json")
        let original = Data(contents.utf8)
        try original.write(to: url)
        #expect(!store.load(uid: 1).hasFolders)
        #expect(throws: (any Error).self) { try store.update(uid: 1) { _ = try $0.createFolder(name: "新分类") } }
        #expect(try Data(contentsOf: url) == original)
    }
}

struct CollectionFolderPaletteTests {
    @Test func indexIsStableAcrossLaunches() {
        // 固定值：算法一旦改动，已有分类的颜色会整体变掉，这里提前拦住
        #expect(CollectionFolderPalette.index(for: "服务器") == 6)
        #expect(CollectionFolderPalette.index(for: "羊毛") == 2)
        #expect(CollectionFolderPalette.index(for: "教程") == 1)
        #expect(CollectionFolderPalette.index(for: "Server") == 2)
    }

    @Test func surroundingWhitespaceDoesNotChangeColor() {
        #expect(CollectionFolderPalette.index(for: "  服务器\n") == CollectionFolderPalette.index(for: "服务器"))
    }

    @Test func everyIndexStaysInsidePalette() {
        let names = (0..<200).map { "分类 \($0)" } + ["", "🌟", String(repeating: "长", count: 300)]
        let indexes = Set(names.map(CollectionFolderPalette.index(for:)))
        #expect(indexes.allSatisfy { (0..<CollectionFolderPalette.count).contains($0) })
        #expect(indexes.count == CollectionFolderPalette.count)
    }
}
