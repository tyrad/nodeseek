import Foundation
import Testing
import UIKit
import XCTest

@testable import nodeseek

@MainActor
private final class CollectionServer {
    var posts: [Int]
    let size: Int
    var pages: [Int] = []
    var returnedPages: [Int] = []
    var failOnce: Int?
    var paused: Int?
    var resume: CheckedContinuation<Void, Never>?
    init(_ posts: [Int], size: Int) {
        self.posts = posts
        self.size = size
    }
    func list(_ page: Int) async -> [Int] {
        pages.append(page)
        if paused == page {
            paused = nil
            await withCheckedContinuation { resume = $0 }
        }
        returnedPages.append(page)
        return Array(posts.dropFirst((page - 1) * size).prefix(size))
    }
    func releasePage() {
        paused = nil
        resume?.resume()
        resume = nil
    }
}

private final class PagedCollectionURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var server: CollectionServer!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Task { @MainActor in
            let server = Self.server!
            let payload: [String: Any]
            if url.path.hasPrefix("/api/account/getInfo/") {
                payload = ["success": true, "detail": ["member_id": 1, "member_name": "A", "collectionCount": server.posts.count]]
            } else {
                let page = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first {
                    $0.name == "page"
                }!.value!)!
                let ids = await server.list(page)
                if server.failOnce == page {
                    server.failOnce = nil
                    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                    return
                }
                let rows = ids.map { ["post_id": $0, "title": "post \($0)", "rank": $0] as [String: Any] }
                payload = ["success": true, "collections": rows]
            }
            let data = try! JSONSerialization.data(withJSONObject: payload)
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
private final class CollectionRemovalStub: PostCollectionSubmitting {
    let accounts: CurrentAccountStore
    let server: CollectionServer
    var favorites = [1: Set([11, 22]), 2: Set([22])]
    var writes: [String] = []
    var pauseFirst = false
    var resume: CheckedContinuation<Void, Never>?
    init(_ accounts: CurrentAccountStore, _ server: CollectionServer) {
        self.accounts = accounts
        self.server = server
    }
    func addFavorite(postID: String, referer: URL) async throws -> PostCollectionResponse {
        fatalError()
    }
    func removeFavorite(postID: String, referer: URL, expectedSession: UUID?) async throws
        -> PostCollectionResponse
    {
        let uid = await accounts.snapshot()!.account.nodeSeekUID!
        writes.append("\(uid):\(postID)")
        favorites[uid]?.remove(Int(postID)!)
        server.posts.removeAll { $0 == Int(postID)! }
        if pauseFirst && writes.count == 1 { await withCheckedContinuation { resume = $0 } }
        return PostCollectionResponse(success: true)
    }
}

@MainActor
private func waitFor(_ predicate: () -> Bool) async throws {
    let limit = Date().addingTimeInterval(20)
    while !predicate() {
        if Date() > limit { throw NSError(domain: "CollectionFolderTests.timeout", code: 1) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

@MainActor
private final class Fixture {
    let store: CollectionFolderStore
    let folder: String
    let accounts = CurrentAccountStore(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
    let server: CollectionServer
    let writer: CollectionRemovalStub
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var windows: [UIWindow] = []
    init(posts: [Int], size: Int, categorized: [Int]) async throws {
        store = CollectionFolderStore(directory: dir)
        var lib = CollectionFolderLibrary(uid: 1)
        folder = try lib.createFolder(name: "A").id
        try lib.move(
            categorized.map { CollectionFolderPost(postID: $0, title: "post \($0)") }, to: folder)
        _ = try store.update(uid: 1) { $0 = lib }
        server = CollectionServer(posts, size: size)
        writer = CollectionRemovalStub(accounts, server)
        PagedCollectionURLProtocol.server = server
        await accounts.save(
            AccountResponse(
                displayName: "A", isLoggedIn: true,
                profileURL: URL(string: "https://www.nodeseek.com/space/1")))
    }
    func page() -> UserCollectionsViewController {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagedCollectionURLProtocol.self]
        return UserCollectionsViewController(
            uid: 1, client: NodeSeekUserContentClient(session: URLSession(configuration: config)),
            currentAccountStore: accounts, collectionSubmitter: writer,
            folderStore: CollectionFolderStore(directory: dir))
    }
    func show(_ root: UIViewController) throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: root)
        windows.append(window)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        root.loadViewIfNeeded()
    }
    func close() {
        for window in windows {
            window.isHidden = true
            window.rootViewController = nil
        }
        try? FileManager.default.removeItem(at: dir)
    }
}

@MainActor @Suite(.serialized)
struct CollectionFolderRegressionTests {
    @Test func deletingFolderUsedOnlyByAnotherAccountDoesNotPrompt() async throws {
        let fixture = try await Fixture(posts: [], size: 3, categorized: [])
        defer { fixture.close() }
        _ = try fixture.store.update(uid: 2) { library in
            try library.move([CollectionFolderPost(postID: 42, title: "B")], to: fixture.folder)
            library.cachedTotalCount = 1
        }
        let manager = CollectionFolderManagerViewController(library: fixture.store.load(uid: 1)) { change in
            try? fixture.store.update(uid: 1, change)
        }
        try fixture.show(manager)
        manager.tableView(manager.tableView, commit: .delete, forRowAt: IndexPath(row: 0, section: 1))
        #expect(manager.presentedViewController == nil)
        #expect(!fixture.store.load(uid: 1).hasFolders)
        let other = fixture.store.load(uid: 2)
        #expect(!other.hasFolders && other.folderID(for: 42) == nil)
        #expect(other.cachedTotalCount == 1)
        #expect(fixture.writer.writes.isEmpty)
    }

    @Test func stalePageReordersWithoutOverwritingNewAssignments() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3], size: 3, categorized: [1, 2])
        defer { fixture.close() }
        let page = fixture.page()
        let secondPage = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.pages.last == 2 }
        try fixture.show(secondPage)
        let secondTable = secondPage.tableView
        try await waitFor { secondTable.numberOfRows(inSection: 0) == 3 }
        secondPage.move([UserCollectionRecord(title: "post 3", postID: 3, rank: 3)], to: fixture.folder)
        let afterMove = fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID)
        page.selectFilter(.folder(fixture.folder))
        page.tableView(
            page.tableView, moveRowAt: IndexPath(row: 1, section: 0), to: IndexPath(row: 0, section: 0))
        let afterReorder = fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID)
        #expect(afterMove == [3, 1, 2] && afterReorder == [3, 2, 1])
    }

    @Test func accountSwitchAppliesSingleRemovalOnlyToOriginalAccount() async throws {
        let fixture = try await Fixture(posts: [11, 22], size: 2, categorized: [11, 22])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.pages.last == 2 }
        fixture.writer.pauseFirst = true
        page.removeRecord(UserCollectionRecord(title: "post 11", postID: 11, rank: 11))
        try await waitFor { fixture.writer.resume != nil }
        _ = await fixture.accounts.replaceSnapshot(
            AccountResponse(
                displayName: "B", isLoggedIn: true,
                profileURL: URL(string: "https://www.nodeseek.com/space/2")))
        fixture.windows.first?.rootViewController = UIViewController()
        fixture.writer.resume?.resume()
        try await waitFor { fixture.store.load(uid: 1).folderID(for: 11) == nil }
        #expect(fixture.writer.writes == ["1:11"] && fixture.writer.favorites[2] == [22])
    }

    @Test func removalDuringPaginationPreservesSkippedAssignments() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3, 4], size: 2, categorized: [3])
        defer { fixture.close() }
        fixture.server.paused = 2
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        page.removeRecord(UserCollectionRecord(title: "post 1", postID: 1, rank: 1))
        try await waitFor { fixture.server.pages.filter { $0 == 1 }.count == 2 }
        fixture.server.releasePage()
        let table = page.tableView
        try await waitFor { fixture.server.pages.last == 3 && table.numberOfRows(inSection: 0) == 3 }
        let local = fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID)
        #expect(fixture.server.posts.contains(3) && local == [3])
    }

    @Test func favoritesTabReflectsEditingControlsAfterLoading() async throws {
        let fixture = try await Fixture(posts: [1], size: 2, categorized: [1])
        defer { fixture.close() }
        fixture.server.paused = 1
        let page = fixture.page()
        let tabs = MainTabBarController()
        tabs.setViewControllers([UIViewController(), page], animated: false)
        tabs.selectedIndex = 1
        try fixture.show(tabs)
        tabs.tabBarController(tabs, didSelect: page)
        try await waitFor { fixture.server.resume != nil }
        fixture.server.releasePage()
        try await waitFor { page.navigationItem.rightBarButtonItem != nil }
        let first = tabs.navigationItem.rightBarButtonItem?.accessibilityIdentifier
        tabs.tabBarController(tabs, didSelect: page)
        page.openBatchEditor()
        let editor = try #require(tabs.navigationController?.topViewController as? CollectionBatchEditViewController)
        editor.loadViewIfNeeded()
        #expect(first == "collection-folder-more")
        #expect(tabs.navigationItem.rightBarButtonItem?.accessibilityIdentifier == first)
        #expect(editor.tableView.isEditing)
        if #available(iOS 27.1, *), editor.traitCollection.verticalBarEdge != .unspecified {
            #expect(editor.navigationItem.rightBarButtonItems?.first?.accessibilityIdentifier == "collection-edit-move")
        } else {
            #expect(editor.toolbarItems?.first?.accessibilityIdentifier == "collection-edit-move")
        }
    }

    @Test func importKeepsSelectionAcrossPagesAndOnlyMovesUncategorizedPosts() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3, 4], size: 2, categorized: [1])
        defer { fixture.close() }
        fixture.server.paused = 2
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        page.selectFilter(.folder(fixture.folder))
        page.openImportPicker()
        let sheet = try #require(page.presentedViewController as? UINavigationController)
        let picker = try #require(sheet.topViewController as? CollectionBatchEditViewController)
        picker.loadViewIfNeeded()
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)
        #expect(picker.navigationItem.rightBarButtonItem?.isEnabled == false)
        func select(_ index: Int) {
            let row = IndexPath(row: index, section: 0)
            picker.tableView.selectRow(at: row, animated: false, scrollPosition: .none)
            picker.tableView(picker.tableView, didSelectRowAt: row)
        }
        select(0)
        fixture.server.releasePage()
        try await waitFor { picker.tableView.numberOfRows(inSection: 0) == 3 }
        #expect(picker.tableView.indexPathsForSelectedRows?.map(\.row) == [0])
        select(1)
        select(2)
        #expect(fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID) == [1])
        var otherID = ""
        _ = try fixture.store.update(uid: 1) { library in
            otherID = try library.createFolder(name: "B").id
            try library.move([CollectionFolderPost(postID: 3, title: "post 3")], to: otherID)
        }
        try await waitFor { sheet.transitionCoordinator == nil }
        let confirm = try #require(picker.navigationItem.rightBarButtonItem?.primaryAction)
        UIButton(primaryAction: confirm).sendActions(for: .touchUpInside)
        try await waitFor { page.presentedViewController == nil }
        let library = fixture.store.load(uid: 1)
        #expect(library.entries(in: fixture.folder).map(\.postID) == [2, 4, 1])
        #expect(library.folderID(for: 3) == otherID)
        #expect(page.tableView.numberOfRows(inSection: 0) == 3)
        #expect(fixture.writer.writes.isEmpty)
    }

    @Test func batchSelectionSurvivesPaginationAndBackPreservesReadingPosition() async throws {
        let fixture = try await Fixture(posts: Array(1...85), size: 45, categorized: [1])
        defer { fixture.close() }
        fixture.server.paused = 2
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { fixture.server.resume != nil }
        table.scrollToRow(at: IndexPath(row: 20, section: 0), at: .top, animated: false)
        table.layoutIfNeeded()
        let anchor = table.indexPathsForVisibleRows?.first
        page.openBatchEditor()
        let editor = try #require(page.navigationController?.topViewController as? CollectionBatchEditViewController)
        editor.loadViewIfNeeded()
        func select(_ row: Int) {
            let path = IndexPath(row: row, section: 0)
            editor.tableView.selectRow(at: path, animated: false, scrollPosition: .none)
            editor.tableView(editor.tableView, didSelectRowAt: path)
        }
        select(3)
        fixture.server.releasePage()
        try await waitFor { editor.tableView.numberOfRows(inSection: 0) == 85 }
        select(46)
        let actions = (editor.toolbarItems ?? []) + (editor.navigationItem.rightBarButtonItems ?? [])
        #expect(actions.contains { $0.accessibilityIdentifier == "collection-edit-move" && $0.isEnabled })
        #expect(!actions.contains { $0.title == UserContentL10n.text("取消收藏") || $0.menu != nil })
        #expect(editor.tableView.indexPathsForSelectedRows?.map(\.row).sorted() == [3, 46])
        #expect(editor.title == UserContentL10n.text("全部收藏"))
        let status: String?
        if #available(iOS 26.0, *) {
            status = editor.navigationItem.subtitle
        } else {
            status = editor.navigationItem.prompt
        }
        #expect(status == String(format: UserContentL10n.text("已选择 %ld 项"), 2))
        try await waitFor { page.navigationController?.transitionCoordinator == nil && fixture.server.pages.contains(3) }
        page.navigationController?.popViewController(animated: false)
        #expect(!table.isEditing)
        #expect(table.indexPathsForVisibleRows?.first == anchor)
        #expect(fixture.writer.writes.isEmpty)
    }

    @Test func canContinuePastTheAutomaticPaginationLimit() async throws {
        let fixture = try await Fixture(posts: Array(1...2525), size: 25, categorized: [1])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { table.tableFooterView is UIButton && fixture.store.load(uid: 1).cachedTotalCount == 2525 }
        #expect(fixture.server.pages == [1, 2, 3, 4])
        table.refreshControl?.sendActions(for: .valueChanged)
        try await waitFor {
            table.tableFooterView is UIButton && table.numberOfRows(inSection: 0) == 2500
        }
        table.scrollToRow(at: IndexPath(row: 2499, section: 0), at: .bottom, animated: false)
        table.layoutIfNeeded()
        let more = try #require(table.tableFooterView as? UIButton)
        more.sendActions(for: .touchUpInside)
        try await waitFor { fixture.server.pages.contains(101) && table.numberOfRows(inSection: 0) == 2525 }
    }

    @Test func prefetchReturningDuringRemovalPreservesPageBoundaryAndFolder() async throws {
        let fixture = try await Fixture(posts: Array(1...110), size: 25, categorized: [26])
        defer { fixture.close() }
        fixture.server.paused = 2
        fixture.writer.pauseFirst = true
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        page.removeRecord(UserCollectionRecord(title: "post 1", postID: 1, rank: 1))
        try await waitFor { fixture.writer.resume != nil }
        // 站点已删除第 1 篇，但写请求尚未返回。此时旧的第 2 页从第 27 篇开始。
        fixture.server.releasePage()
        try await waitFor { fixture.server.returnedPages.contains(2) }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(page.tableView.numberOfRows(inSection: 0) == 25)
        #expect(fixture.server.pages == [1, 2])
        fixture.writer.resume?.resume()
        try await waitFor { page.tableView.tableFooterView is UIButton && fixture.server.pages.last == 4 }
        let more = try #require(page.tableView.tableFooterView as? UIButton)
        more.sendActions(for: .touchUpInside)
        let table = page.tableView
        let remaining = 109
        try await waitFor {
            let lastRow = table.numberOfRows(inSection: 0) - 1
            table.scrollToRow(at: IndexPath(row: lastRow, section: 0), at: .bottom, animated: false)
            return fixture.server.pages.last == 6 && table.numberOfRows(inSection: 0) == remaining
        }
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == remaining }
        #expect(fixture.store.load(uid: 1).folderID(for: 26) == fixture.folder)
        #expect(fixture.server.posts.count == remaining)
    }

    @Test func failedRewindAfterRemovalRetriesWithoutLosingAssignments() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3, 4], size: 2, categorized: [3])
        defer { fixture.close() }
        let page = fixture.page()
        fixture.server.paused = 2
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        fixture.server.failOnce = 1
        page.removeRecord(UserCollectionRecord(title: "post 1", postID: 1, rank: 1))
        // 删除前发出的第 2 页作废，回退重取第 1 页失败
        try await waitFor { page.tableView.tableFooterView is UIButton && fixture.server.pages == [1, 2, 1] }
        fixture.server.releasePage()
        #expect(fixture.store.load(uid: 1).folderID(for: 3) == fixture.folder)
        let retry = try #require(page.tableView.tableFooterView as? UIButton)
        retry.sendActions(for: .touchUpInside)
        let table = page.tableView
        try await waitFor { fixture.server.pages.last == 3 && table.numberOfRows(inSection: 0) == 3 }
        #expect(fixture.server.pages == [1, 2, 1, 1, 2, 3])
        #expect(fixture.store.load(uid: 1).folderID(for: 3) == fixture.folder)
    }

    @Test func unfavoritingOnLaterPageKeepsLoadedRowsAndMissesNoPosts() async throws {
        let fixture = try await Fixture(posts: Array(1...60), size: 25, categorized: [1])
        defer { fixture.close() }
        // 缓存总数大时进页只取首页，靠滚动按需加载
        _ = try fixture.store.update(uid: 1) { $0.cachedTotalCount = 500 }
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { table.numberOfRows(inSection: 0) == 25 }
        table.scrollToRow(at: IndexPath(row: 24, section: 0), at: .bottom, animated: false)
        try await waitFor { table.numberOfRows(inSection: 0) == 50 }
        let pagesBefore = fixture.server.pages
        page.removeRecord(UserCollectionRecord(title: "post 40", postID: 40, rank: 40))
        try await waitFor { table.numberOfRows(inSection: 0) == 49 }
        // 已加载的列表保留，不回到首页重拉
        #expect(fixture.server.pages == pagesBefore)
        // 回退重取第 2 页补上前移的 51 号帖，之后翻到底一篇不漏
        try await waitFor {
            let rows = table.numberOfRows(inSection: 0)
            table.scrollToRow(at: IndexPath(row: rows - 1, section: 0), at: .bottom, animated: false)
            return fixture.server.pages.last == 4 && rows == 59
        }
        #expect(Array(fixture.server.pages.dropFirst(pagesBefore.count)) == [2, 3, 4])
    }

    @Test func postShiftedPastPageBoundaryKeepsItsFolder() async throws {
        let fixture = try await Fixture(posts: Array(1...60), size: 25, categorized: [51])
        defer { fixture.close() }
        _ = try fixture.store.update(uid: 1) { $0.cachedTotalCount = 500 }
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { table.numberOfRows(inSection: 0) == 25 }
        table.scrollToRow(at: IndexPath(row: 24, section: 0), at: .bottom, animated: false)
        try await waitFor { table.numberOfRows(inSection: 0) == 50 }
        // 在帖子详情页或网页端取消第 10 篇，列表不知情，第 51 篇前移到已取过的第 2 页
        fixture.server.posts.removeAll { $0 == 10 }
        try await waitFor {
            let rows = table.numberOfRows(inSection: 0)
            table.scrollToRow(at: IndexPath(row: rows - 1, section: 0), at: .bottom, animated: false)
            return fixture.server.pages.last == 4
        }
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 59 }
        // 列表漏了第 51 篇，但分类不按站点列表删帖
        #expect(fixture.store.load(uid: 1).folderID(for: 51) == fixture.folder)
    }

    @Test func postUnfavoritedOnWebStaysInFolderUntilRemovedLocally() async throws {
        let fixture = try await Fixture(posts: Array(1...30), size: 25, categorized: [1, 5])
        defer { fixture.close() }
        fixture.server.posts.removeAll { $0 == 5 }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 29 }
        page.tableView.refreshControl?.sendActions(for: .valueChanged)
        try await waitFor { fixture.server.pages == [1, 2, 3, 1, 2, 3] && page.tableView.refreshControl?.isRefreshing == false }
        #expect(fixture.store.load(uid: 1).folderID(for: 5) == fixture.folder)
        #expect(fixture.store.load(uid: 1).folderID(for: 1) == fixture.folder)
        // 未分类篇数不会因分类里有已取消的帖子而算错
        let uncategorized = try #require(findView("collection-folder-tab-uncategorized", in: page.view))
        #expect(uncategorized.accessibilityValue == "28")
    }

    @Test func staleCachedTotalIsCorrectedFromProfile() async throws {
        let fixture = try await Fixture(posts: Array(1...60), size: 25, categorized: [1])
        defer { fixture.close() }
        _ = try fixture.store.update(uid: 1) { $0.cachedTotalCount = 500 }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { page.tableView.numberOfRows(inSection: 0) == 25 }
        // 列表未拉完时，用个人资料里的收藏数校正过期总数
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 60 }
        #expect(fixture.server.pages == [1])
    }

    @Test func largeCachedListLoadsOnDemandAndBatchRetryPreservesSelection() async throws {
        let fixture = try await Fixture(posts: Array(1...120), size: 30, categorized: [1])
        defer { fixture.close() }
        _ = try fixture.store.update(uid: 1) { $0.cachedTotalCount = 120 }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { page.tableView.numberOfRows(inSection: 0) == 30 }
        page.openBatchEditor()
        let editor = try #require(page.navigationController?.topViewController as? CollectionBatchEditViewController)
        editor.loadViewIfNeeded()
        #expect(fixture.server.pages == [1])
        let selected = IndexPath(row: 3, section: 0)
        editor.tableView.selectRow(at: selected, animated: false, scrollPosition: .none)
        editor.tableView(editor.tableView, didSelectRowAt: selected)
        fixture.server.failOnce = 2
        func loadMore() throws {
            let more = try #require(editor.tableView.tableFooterView as? UIButton)
            more.sendActions(for: .touchUpInside)
        }
        try loadMore()
        try await waitFor { fixture.server.pages == [1, 2] && editor.tableView.tableFooterView is UIButton }
        for count in [60, 90, 120] {
            try loadMore()
            try await waitFor { editor.tableView.numberOfRows(inSection: 0) == count && editor.tableView.tableFooterView is UIButton }
            #expect(editor.tableView.indexPathsForSelectedRows == [selected])
        }
        try loadMore()
        try await waitFor { fixture.server.pages.last == 5 && editor.tableView.tableFooterView == nil }
        #expect(fixture.server.pages == [1, 2, 2, 3, 4, 5])
    }

    private func findView(_ id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for child in root.subviews {
            if let match = findView(id, in: child) { return match }
        }
        return nil
    }

    @Test func reopeningShowsCachedCountsBeforeFirstPageAndKeepsTabPositions() async throws {
        let fixture = try await Fixture(posts: Array(1...12), size: 5, categorized: [1, 2])
        defer { fixture.close() }
        // 标签超过一屏时，不能靠 UIScrollView 自动回弹补出首项的左留白。
        _ = try fixture.store.update(uid: 1) { library in
            for index in 1...8 { try library.createFolder(name: "分类 \(index)") }
        }
        fixture.server.paused = 2
        let firstPage = fixture.page()
        try fixture.show(firstPage)
        try await waitFor { fixture.server.resume != nil }
        let firstTab = try #require(findView("collection-folder-tab-all", in: firstPage.view))
        #expect(firstTab.accessibilityValue == nil)
        firstPage.view.layoutIfNeeded()
        let initialWidth = firstTab.bounds.width
        fixture.server.releasePage()
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 12 }
        firstPage.view.layoutIfNeeded()
        let countedTab = try #require(findView("collection-folder-tab-all", in: firstPage.view))
        #expect(countedTab.bounds.width == initialWidth)

        fixture.server.posts.append(13)
        fixture.server.paused = 1
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }

        func tab(_ suffix: String) throws -> UIView {
            try #require(findView("collection-folder-tab-" + suffix, in: page.view))
        }
        func position() throws -> CGRect {
            page.view.layoutIfNeeded()
            let folder = try tab("0")
            return folder.convert(folder.bounds, to: page.view)
        }
        #expect(try tab("all").accessibilityValue == "12")
        #expect(try tab("uncategorized").accessibilityValue == "10")
        #expect(try tab("0").accessibilityValue == "2")
        let frame = try position()
        let all = try tab("all")
        let table = page.tableView
        let listMinX = table.convert(table.bounds, to: page.view).minX
        #expect(abs(all.convert(all.bounds, to: page.view).minX - listMinX - 16) < 0.5)

        fixture.server.releasePage()
        fixture.server.paused = 2
        try await waitFor { fixture.server.resume != nil }
        #expect(try tab("all").accessibilityValue == "12")
        #expect(try position() == frame)
        fixture.server.releasePage()
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 13 }
        #expect(try tab("uncategorized").accessibilityValue == "11")
        #expect(try position() == frame)

        let strip = try #require(tab("all").superview?.superview as? UIScrollView)
        strip.setContentOffset(CGPoint(x: 80, y: 0), animated: false)
        let scrolledFrame = try position()
        #expect(scrolledFrame.minX < frame.minX)
        page.move([UserCollectionRecord(title: "post 3", postID: 3, rank: 3)], to: fixture.folder)
        #expect(try position() == scrolledFrame)
    }

    @Test func tappingCachedFolderBeforeFirstPageKeepsSelection() async throws {
        let fixture = try await Fixture(posts: [1, 2], size: 5, categorized: [1])
        defer { fixture.close() }
        fixture.server.paused = 1
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        let button = try #require(findView("collection-folder-tab-0", in: page.view) as? UIControl)
        button.sendActions(for: .touchUpInside)
        fixture.server.releasePage()
        try await waitFor { fixture.server.pages.contains(2) && page.tableView.numberOfRows(inSection: 0) == 1 }
        #expect(findView("collection-folder-tab-0", in: page.view)?.accessibilityTraits.contains(.selected) == true)
    }

    @Test func returningToAllRestoresScrolledPosition() async throws {
        let fixture = try await Fixture(posts: Array(1...80), size: 80, categorized: [1])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 80 }
        page.tableView.scrollToRow(at: IndexPath(row: 32, section: 0), at: .top, animated: false)
        page.tableView.layoutIfNeeded()
        let y = page.tableView.contentOffset.y
        #expect(y > 0)
        page.selectFilter(.folder(fixture.folder))
        page.view.layoutIfNeeded()
        #expect(page.tableView.numberOfRows(inSection: 0) == 1)
        page.selectFilter(.all)
        page.view.layoutIfNeeded()
        #expect(abs(page.tableView.contentOffset.y - y) < 1)
    }

    @Test func emptyFolderOffersImportUntilFirstPostArrives() async throws {
        let fixture = try await Fixture(posts: [1], size: 5, categorized: [])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 1 }
        page.selectFilter(.folder(fixture.folder))
        page.view.layoutIfNeeded()
        let root = try #require(page.tableView.superview)
        let button = try #require(findView("collection-empty-import-button", in: root) as? UIButton)
        let menu = try #require(page.navigationItem.rightBarButtonItem?.menu)
        #expect(!menu.children.map(\.title).contains(UserContentL10n.text("批量编辑")))
        #expect(!button.isHidden)
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root)
        let hit = try #require(root.hitTest(center, with: nil))
        #expect(hit === button || hit.isDescendant(of: button))
        let placeholder = try #require(findView("collection-folder-empty-view", in: root) as? EmptyStateView)
        let stack = try #require(button.superview as? UIStackView)
        for item in stack.arrangedSubviews where !item.isHidden && item !== button {
            let point = item.convert(CGPoint(x: item.bounds.midX, y: item.bounds.midY), to: root)
            let hit = try #require(root.hitTest(point, with: nil))
            #expect(hit === page.tableView || hit.isDescendant(of: page.tableView))
        }

        button.sendActions(for: .touchUpInside)
        let sheet = try #require(page.presentedViewController as? UINavigationController)
        let picker = try #require(sheet.topViewController as? CollectionBatchEditViewController)
        picker.loadViewIfNeeded()
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)
        let row = IndexPath(row: 0, section: 0)
        picker.tableView(picker.tableView, didSelectRowAt: row)
        try await waitFor { sheet.transitionCoordinator == nil }
        let confirm = try #require(picker.navigationItem.rightBarButtonItem?.primaryAction)
        UIButton(primaryAction: confirm).sendActions(for: .touchUpInside)
        try await waitFor { page.presentedViewController == nil }
        #expect(placeholder.isHidden)
        let updated = try #require(page.navigationItem.rightBarButtonItem?.menu)
        #expect(updated.children.map(\.title).contains(UserContentL10n.text("批量编辑")))
    }

    @Test func emptyPlaceholderPassesTouchesToCollectionList() async throws {
        let fixture = try await Fixture(posts: [], size: 5, categorized: [])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 0 }
        let filters: [CollectionFolderFilter] = [.all, .uncategorized, .folder(fixture.folder)]
        for filter in filters {
            page.selectFilter(filter)
            let menu = try #require(page.navigationItem.rightBarButtonItem?.menu)
            #expect(!menu.children.map(\.title).contains(UserContentL10n.text("批量编辑")))
            let table = page.tableView
            page.view.layoutIfNeeded()
            let id = filter == .all ? "user-collections-empty-view" : "collection-folder-empty-view"
            let container = try #require(table.superview)
            let placeholder = try #require(findView(id, in: container) as? EmptyStateView)
            #expect(!placeholder.isHidden)
            let stack = try #require(placeholder.titleLabel?.superview as? UIStackView)
            for item in stack.arrangedSubviews where !item.isHidden {
                let center = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
                let point = item.convert(center, to: page.view)
                let hit = try #require(page.view.hitTest(point, with: nil))
                #expect(hit === table || hit.isDescendant(of: table))
            }
        }
    }

    @Test func emptyTotalIsPersistedAndShownWhileReloading() async throws {
        let fixture = try await Fixture(posts: [], size: 5, categorized: [])
        defer { fixture.close() }
        try fixture.show(fixture.page())
        try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == 0 }
        fixture.server.paused = 1
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.resume != nil }
        #expect(findView("collection-folder-tab-all", in: page.view)?.accessibilityValue == "0")
        fixture.server.releasePage()
        try await waitFor { page.navigationItem.rightBarButtonItem != nil }
    }

    @Test func pullToRefreshKeepsTabsAndContentVisible() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3], size: 5, categorized: [1])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { fixture.server.pages == [1, 2] && table.numberOfRows(inSection: 0) == 3 }

        fixture.server.paused = 1
        table.refreshControl?.sendActions(for: .valueChanged)
        try await waitFor { fixture.server.resume != nil }
        // 下拉刷新进行中，分类标签栏与已有列表必须保持显示，不闪骨架屏
        let tab = try #require(findView("collection-folder-tab-0", in: page.view))
        #expect(!tab.isHidden)
        #expect(table.numberOfRows(inSection: 0) == 3)
        fixture.server.releasePage()
        try await waitFor { fixture.server.pages == [1, 2, 1, 2] && table.numberOfRows(inSection: 0) == 3 }
    }

    @Test func unfavoritingAfterPaginationCompleteDoesNotReloadPage() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3], size: 5, categorized: [1])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        let table = page.tableView
        try await waitFor { fixture.server.pages == [1, 2] && table.numberOfRows(inSection: 0) == 3 }

        page.removeRecord(UserCollectionRecord(title: "post 1", postID: 1, rank: 1))
        try await waitFor { table.numberOfRows(inSection: 0) == 2 }
        try await Task.sleep(nanoseconds: 150_000_000)
        // 分页已拉完后取消收藏，原地删行更新计数即可，不再触发整页重拉
        #expect(fixture.server.pages == [1, 2])
        #expect(fixture.store.load(uid: 1).folderID(for: 1) == nil)
        #expect(fixture.store.load(uid: 1).cachedTotalCount == 2)
    }
}

extension EmptyStateUITests {
    func testEmptyCollectionPages() async throws {
        for posts in [[], [1]] {
            let fixture = try await Fixture(posts: posts, size: 5, categorized: [])
            defer { fixture.close() }
            _ = try fixture.store.update(uid: 1) { try $0.renameFolder(id: fixture.folder, to: "技术") }
            let page = fixture.page()
            try fixture.show(page)
            try await waitFor { fixture.store.load(uid: 1).cachedTotalCount == posts.count }
            if !posts.isEmpty { page.selectFilter(.folder(fixture.folder)) }
            let window = try XCTUnwrap(fixture.windows.first)
            try await capture(window, posts.isEmpty ? "favorites" : "folder")
            let id = posts.isEmpty ? "user-collections-empty-view" : "collection-folder-empty-view"
            let container = try XCTUnwrap(page.tableView.superview)
            let state = try XCTUnwrap(container.notificationTestView(identifier: id) as? EmptyStateView)
            XCTAssertFalse(state.isHidden)
            XCTAssertEqual(state.button?.isHidden == false, !posts.isEmpty)
        }
    }
}
