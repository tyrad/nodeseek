import Foundation
import Testing
import UIKit

@testable import nodeseek

/// 模拟站点：按页返回收藏，可在某一页抛错或在拉取途中改变收藏。
private actor CleanupServer {
    var posts: [Int]
    let size: Int
    var totals: [Int?] = []
    var failingPage: Int?
    var removeAfterFirstPage: Int?
    private(set) var pages: [Int] = []

    init(posts: [Int], size: Int) {
        self.posts = posts
        self.size = size
    }

    func setTotals(_ values: [Int?]) { totals = values }
    func setFailingPage(_ page: Int?) { failingPage = page }
    func setRemoveAfterFirstPage(_ id: Int?) { removeAfterFirstPage = id }

    func page(_ page: Int) throws -> [UserCollectionRecord] {
        pages.append(page)
        if failingPage == page { throw URLError(.notConnectedToInternet) }
        let ids = Array(posts.dropFirst((page - 1) * size).prefix(size))
        if page == 1, let id = removeAfterFirstPage {
            // 读完第 1 页后在网页端取消一篇，后面的帖子前移
            removeAfterFirstPage = nil
            posts.removeAll { $0 == id }
        }
        return ids.map { UserCollectionRecord(title: "post \($0)", postID: $0, rank: $0) }
    }

    func total() -> Int? {
        totals.isEmpty ? posts.count : totals.removeFirst()
    }
}

@MainActor
struct CollectionFolderCleanupTests {
    private func cleanup(_ server: CleanupServer) -> CollectionFolderCleanup {
        CollectionFolderCleanup(
            loadPage: { try await server.page($0) },
            loadTotal: { await server.total() }
        )
    }

    private func library(categorized: [Int]) throws -> (CollectionFolderLibrary, String) {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A").id
        try library.move(categorized.map { CollectionFolderPost(postID: $0, title: "post \($0)") }, to: folder)
        return (library, folder)
    }

    @Test func findsFolderPostsNoLongerFavorited() async throws {
        let server = CleanupServer(posts: Array(1...30), size: 25)
        let (library, _) = try library(categorized: [3, 99, 28])
        var progress: [Int] = []
        let result = try await cleanup(server).scan(library: library) { progress.append($0) }
        #expect(result.stale.map(\.postID) == [99])
        #expect(result.total == 30)
        #expect(progress == [1, 2])
        #expect(await server.pages == [1, 2, 3])
    }

    @Test func reportsNothingWhenFoldersAreInSync() async throws {
        let server = CleanupServer(posts: [1, 2, 3], size: 25)
        let (library, _) = try library(categorized: [1, 3])
        let result = try await cleanup(server).scan(library: library)
        #expect(result.stale.isEmpty)
    }

    @Test func pageErrorStopsWithoutResult() async throws {
        let server = CleanupServer(posts: Array(1...60), size: 25)
        await server.setFailingPage(2)
        let (library, _) = try library(categorized: [99])
        await #expect(throws: URLError.self) {
            _ = try await cleanup(server).scan(library: library)
        }
        #expect(await server.pages == [1, 2])
    }

    @Test func refetchesWhenFavoritesChangeDuringScan() async throws {
        // 第 1 轮读完第 1 页后网页端取消第 10 篇，第 26 篇前移到第 1 页被漏掉；前后总数不同，自动重拉
        let server = CleanupServer(posts: Array(1...60), size: 25)
        await server.setRemoveAfterFirstPage(10)
        let (library, _) = try library(categorized: [26])
        let result = try await cleanup(server).scan(library: library)
        #expect(result.stale.isEmpty)
        #expect(result.total == 59)
        #expect(await server.pages == [1, 2, 3, 4, 1, 2, 3, 4])
    }

    @Test func givesUpWhenCountsNeverMatch() async throws {
        let server = CleanupServer(posts: [1, 2, 3], size: 25)
        await server.setTotals([4, 4, 4, 4])
        let (library, _) = try library(categorized: [9])
        await #expect(throws: CollectionFolderCleanupError.listChanged) {
            _ = try await cleanup(server).scan(library: library)
        }
        #expect(await server.pages == [1, 2, 1, 2])
    }

    @Test func managerShowsCleanupRowAndScansOnTap() async throws {
        let server = CleanupServer(posts: [1, 2], size: 25)
        let (library, _) = try library(categorized: [1, 9])
        let plain = CollectionFolderManagerViewController(library: library) { _ in nil }
        plain.loadViewIfNeeded()
        #expect(plain.tableView.numberOfRows(inSection: 2) == 0)

        let manager = CollectionFolderManagerViewController(library: library, cleanup: cleanup(server)) { _ in nil }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.rootViewController = UINavigationController(rootViewController: manager)
        window.makeKeyAndVisible()
        #expect(manager.tableView.numberOfRows(inSection: 2) == 1)
        let row = IndexPath(row: 0, section: 2)
        #expect(manager.tableView(manager.tableView, cellForRowAt: row).accessibilityIdentifier == "collection-folder-manager-cleanup")
        manager.tableView(manager.tableView, didSelectRowAt: row)
        // 先显示核对进度，拉完后弹出待移出的帖子
        let limit = Date().addingTimeInterval(10)
        while (manager.presentedViewController as? UIAlertController)?.title
            != String(format: UserContentL10n.text("移出 %ld 篇已取消的收藏？"), 1) {
            if Date() > limit { Issue.record("没有弹出确认"); return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let confirm = try #require(manager.presentedViewController as? UIAlertController)
        #expect(confirm.message == "· post 9")
        #expect(await server.pages == [1, 2])
        manager.dismiss(animated: false)
    }

    @Test func draggingFolderIntoCleanupSectionKeepsItLast() throws {
        var library = CollectionFolderLibrary(uid: 1)
        _ = try library.createFolder(name: "A")
        _ = try library.createFolder(name: "B")
        let manager = CollectionFolderManagerViewController(library: library, cleanup: cleanup(CleanupServer(posts: [], size: 25))) { _ in nil }
        manager.loadViewIfNeeded()
        let source = IndexPath(row: 0, section: 1)
        let below = manager.tableView(manager.tableView, targetIndexPathForMoveFromRowAt: source, toProposedIndexPath: IndexPath(row: 0, section: 2))
        let above = manager.tableView(manager.tableView, targetIndexPathForMoveFromRowAt: source, toProposedIndexPath: IndexPath(row: 0, section: 0))
        #expect(below == IndexPath(row: 1, section: 1))
        #expect(above == IndexPath(row: 0, section: 1))
    }
}
