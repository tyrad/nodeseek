import Foundation
import Testing
import UIKit

@testable import nodeseek

@MainActor
private final class CollectionServer {
    var posts: [Int]
    let size: Int
    var pages: [Int] = []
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
        let page = Int(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first {
                $0.name == "page"
            }!.value!)!
        Task { @MainActor in
            let ids = await Self.server.list(page)
            let rows = ids.map { ["post_id": $0, "title": "post \($0)", "rank": $0] as [String: Any] }
            let data = try! JSONSerialization.data(withJSONObject: ["success": true, "collections": rows])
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
    func table(_ page: UserCollectionsViewController) throws -> UITableView {
        try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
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
    @Test func stalePageReordersWithoutOverwritingNewAssignments() async throws {
        let fixture = try await Fixture(posts: [1, 2, 3], size: 3, categorized: [1, 2])
        defer { fixture.close() }
        let page = fixture.page()
        let secondPage = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.pages.last == 2 }
        try fixture.show(secondPage)
        let secondTable = try fixture.table(secondPage)
        try await waitFor { secondTable.numberOfRows(inSection: 0) == 3 }
        secondPage.move([UserCollectionRecord(title: "post 3", postID: 3, rank: 3)], to: fixture.folder)
        let afterMove = fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID)
        page.selectFilter(.folder(fixture.folder))
        page.tableView(
            try fixture.table(page), moveRowAt: IndexPath(row: 1, section: 0), to: IndexPath(row: 0, section: 0))
        let afterReorder = fixture.store.load(uid: 1).entries(in: fixture.folder).map(\.postID)
        #expect(afterMove == [3, 1, 2] && afterReorder == [3, 2, 1])
    }

    @Test func accountSwitchStopsTheRestOfABatch() async throws {
        let fixture = try await Fixture(posts: [11, 22], size: 2, categorized: [11, 22])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        try await waitFor { fixture.server.pages.last == 2 }
        fixture.writer.pauseFirst = true
        page.removeRecords(
            [11, 22].map { UserCollectionRecord(title: "post \($0)", postID: $0, rank: $0) })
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
        page.removeRecords([UserCollectionRecord(title: "post 1", postID: 1, rank: 1)])
        try await waitFor { fixture.server.pages.filter { $0 == 1 }.count == 2 }
        fixture.server.releasePage()
        let table = try fixture.table(page)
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
        page.setCollectionEditing(true)
        let outer = tabs.navigationItem.rightBarButtonItem?.accessibilityIdentifier
        #expect(first == "collection-folder-more" && outer == "collection-edit-done")
        if #available(iOS 27.1, *), page.traitCollection.verticalBarEdge != .unspecified {
            #expect(tabs.navigationItem.rightBarButtonItems?.last?.accessibilityIdentifier == "collection-edit-actions")
        } else {
            #expect(
                tabs.navigationController?.toolbar.items?.first?.accessibilityIdentifier
                    == "collection-edit-move")
        }
    }

    @Test func canContinuePastTheAutomaticPaginationLimit() async throws {
        let fixture = try await Fixture(posts: Array(1...2525), size: 25, categorized: [1])
        defer { fixture.close() }
        let page = fixture.page()
        try fixture.show(page)
        let table = try fixture.table(page)
        try await waitFor {
            table.tableFooterView is UIButton && table.numberOfRows(inSection: 0) == 2500
        }
        table.scrollToRow(at: IndexPath(row: 2499, section: 0), at: .bottom, animated: false)
        table.layoutIfNeeded()
        let more = try #require(table.tableFooterView as? UIButton)
        more.sendActions(for: .touchUpInside)
        try await waitFor { fixture.server.pages.contains(101) && table.numberOfRows(inSection: 0) == 2525 }
    }
}
