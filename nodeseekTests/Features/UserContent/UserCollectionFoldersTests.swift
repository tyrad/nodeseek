//
//  UserCollectionFoldersTests.swift
//  nodeseekTests
//
//  收藏页本地分类：入口状态、拉完整列表后的校正、按分类筛选和拖动排序。
//

import UIKit
import Testing
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct UserCollectionFoldersTests {
    // MARK: 纯逻辑

    @Test func presentationFiltersBySelectedFolder() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move([CollectionFolderPost(postID: 2, title: "本地标题")], to: folder.id)
        let site = [1, 2, 3].map { UserCollectionRecord(title: "\($0)", postID: $0, rank: $0) }

        #expect(CollectionFolderPresentation.records(for: .all, siteRecords: site, library: library).map(\.postID) == [1, 2, 3])
        #expect(CollectionFolderPresentation.records(for: .uncategorized, siteRecords: site, library: library).map(\.postID) == [1, 3])
        let inFolder = CollectionFolderPresentation.records(for: .folder(folder.id), siteRecords: site, library: library)
        #expect(inFolder.map(\.postID) == [2])
        #expect(inFolder.first?.title == "本地标题")
        #expect(CollectionFolderPresentation.folderName(for: 2, filter: .all, library: library) == "A")
        #expect(CollectionFolderPresentation.folderName(for: 2, filter: .folder(folder.id), library: library) == nil)
        #expect(CollectionFolderPresentation.folderName(for: 1, filter: .all, library: library) == nil)
    }

    @Test func presentationFallsBackToAllWhenFolderIsGone() throws {
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.createFolder(name: "B")
        #expect(CollectionFolderPresentation.validated(.folder(folder.id), library: library) == .folder(folder.id))
        library.deleteFolder(id: folder.id)
        #expect(CollectionFolderPresentation.validated(.folder(folder.id), library: library) == .all)
        #expect(CollectionFolderPresentation.validated(.uncategorized, library: CollectionFolderLibrary(uid: 1)) == .all)
        #expect(CollectionFolderFilter.folder("x").allowsReorder)
        #expect(!CollectionFolderFilter.all.allowsReorder)
        #expect(!CollectionFolderFilter.uncategorized.allowsReorder)
    }

    // MARK: 控制器

    @Test func withoutFoldersPageMatchesPreviousLayout() async throws {
        let harness = try await Harness(pages: [1: [1, 2, 3], 2: []])
        defer { harness.tearDown() }
        try await until { harness.table.numberOfRows(inSection: 0) == 3 }

        #expect(harness.chipBar.isHidden)
        #expect(harness.controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "collection-folder-manage")
        let swipe = try #require(harness.swipe(row: 0))
        #expect(swipe.actions.count == 1)
    }

    @Test func othersCollectionsHaveNoFolderEntry() async throws {
        let harness = try await Harness(pages: [1: [1]], accountUID: 2)
        defer { harness.tearDown() }
        try await until { harness.table.numberOfRows(inSection: 0) == 1 }
        #expect(harness.controller.navigationItem.rightBarButtonItem == nil)
        #expect(harness.chipBar.isHidden)
    }

    @Test func withFoldersLoadsEveryPageAndDropsPostsRemovedOnWeb() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 99])
        let harness = try await Harness(pages: [1: [1, 2, 3], 2: [4, 5], 3: []], store: store)
        defer { harness.tearDown() }

        try await until { FolderURLProtocol.requestedPages == [1, 2, 3] }
        try await until { harness.table.numberOfRows(inSection: 0) == 5 }
        try await until { store.load(uid: 1).entries(in: folderID).map(\.postID) == [1] }
        #expect(!harness.chipBar.isHidden)
        #expect(harness.controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "collection-folder-more")
        let swipe = try #require(harness.swipe(row: 0))
        #expect(swipe.actions.count == 2)
        #expect(swipe.actions.first?.style == .destructive)
    }

    @Test func pagingFailureNeverPrunesLocalFolders() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 99])
        let harness = try await Harness(pages: [1: [1, 2]], failingPages: [2], store: store)
        defer { harness.tearDown() }

        try await until { FolderURLProtocol.requestedPages == [1, 2] }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(store.load(uid: 1).entries(in: folderID).map(\.postID) == [1, 99])
    }

    @Test func folderChipShowsLocalRecordsAndSupportsDragReorder() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 2, 3])
        let harness = try await Harness(pages: [1: [1, 2, 3, 4], 2: []], store: store)
        defer { harness.tearDown() }
        try await until { FolderURLProtocol.requestedPages == [1, 2] }
        try await until { harness.table.numberOfRows(inSection: 0) == 4 }

        // 分类栏：全部、未分类、A
        harness.tapChip(1)
        try await until { harness.table.numberOfRows(inSection: 0) == 1 }
        #expect(harness.cellIdentifier(row: 0) == "user-collection-post-4")

        harness.tapChip(2)
        try await until { harness.table.numberOfRows(inSection: 0) == 3 }
        #expect(harness.controller.tableView(harness.table, canMoveRowAt: IndexPath(row: 0, section: 0)))
        harness.controller.tableView(harness.table, moveRowAt: IndexPath(row: 2, section: 0), to: IndexPath(row: 0, section: 0))
        #expect(store.load(uid: 1).entries(in: folderID).map(\.postID) == [3, 1, 2])

        harness.tapChip(0)
        try await until { harness.table.numberOfRows(inSection: 0) == 4 }
        #expect(!harness.controller.tableView(harness.table, canMoveRowAt: IndexPath(row: 0, section: 0)))
    }

    // MARK: 辅助

    private static func seededStore(postIDs: [Int]) throws -> (CollectionFolderStore, String) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-folders-vc-\(UUID().uuidString)", isDirectory: true)
        let store = CollectionFolderStore(directory: directory)
        var library = CollectionFolderLibrary(uid: 1)
        let folder = try library.createFolder(name: "A")
        try library.move(postIDs.map { CollectionFolderPost(postID: $0, title: "post \($0)") }, to: folder.id)
        _ = try store.update(uid: library.uid) { $0 = library }
        return (store, folder.id)
    }

    private func until(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("等待条件超时")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

@MainActor
private final class Harness {
    let controller: UserCollectionsViewController
    let window: UIWindow
    let session: URLSession
    let directory: URL?

    init(
        pages: [Int: [Int]],
        failingPages: Set<Int> = [],
        accountUID: Int = 1,
        store: CollectionFolderStore? = nil
    ) async throws {
        FolderURLProtocol.configure(pages: pages, failingPages: failingPages)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FolderURLProtocol.self]
        session = URLSession(configuration: config)
        let accounts = CurrentAccountStore(userDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        await accounts.save(AccountResponse(
            displayName: "Test",
            isLoggedIn: true,
            profileURL: URL(string: "https://www.nodeseek.com/space/\(accountUID)")
        ))
        var ownedDirectory: URL?
        let folderStore = store ?? {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("collection-folders-vc-\(UUID().uuidString)")
            ownedDirectory = url
            return CollectionFolderStore(directory: url)
        }()
        directory = ownedDirectory
        controller = UserCollectionsViewController(
            uid: 1,
            client: NodeSeekUserContentClient(session: session),
            currentAccountStore: accounts,
            folderStore: folderStore
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
    }

    var table: UITableView {
        controller.view.subviews.compactMap { $0 as? UITableView }.first!
    }

    var chipBar: CollectionFolderChipBar {
        controller.view.subviews.compactMap { $0 as? CollectionFolderChipBar }.first!
    }

    func swipe(row: Int) -> UISwipeActionsConfiguration? {
        controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: row, section: 0))
    }

    func tapChip(_ index: Int) {
        let button = allViews(chipBar).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "collection-folder-chip-\(index)" }
        button?.sendActions(for: .touchUpInside)
    }

    func cellIdentifier(row: Int) -> String? {
        controller.tableView(table, cellForRowAt: IndexPath(row: row, section: 0)).accessibilityIdentifier
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
        session.invalidateAndCancel()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func allViews(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap(allViews)
    }
}

/// 按页码立即返回预设的收藏列表，记录请求过的页码。
private final class FolderURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pages: [Int: [Int]] = [:]
    nonisolated(unsafe) private static var failingPages: Set<Int> = []
    nonisolated(unsafe) private static var requested: [Int] = []

    static var requestedPages: [Int] { lock.withLock { requested } }

    static func configure(pages: [Int: [Int]], failingPages: Set<Int>) {
        lock.withLock {
            self.pages = pages
            self.failingPages = failingPages
            requested = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
        let (ids, fails) = Self.lock.withLock { () -> ([Int], Bool) in
            Self.requested.append(page)
            return (Self.pages[page] ?? [], Self.failingPages.contains(page))
        }
        if fails {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let rows = ids.map { ["post_id": $0, "title": "post \($0)", "rank": $0] as [String: Any] }
        let data = try! JSONSerialization.data(withJSONObject: ["success": true, "collections": rows])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
