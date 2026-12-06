//
//  UserCollectionFoldersTests.swift
//  nodeseekTests
//
//  收藏页本地分类：入口状态、拉完整列表后的校正、顶部标签原地筛选、排序模式和引导条。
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

        #expect(harness.control("collection-folder-tab-uncategorized") == nil)
        #expect(harness.controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "collection-folder-create")
        // 首次进入显示轻量引导条，说明存储位置
        #expect(harness.view("collection-folder-intro") != nil)
        // 不提供行侧滑，单帖操作改由长按菜单承担
        #expect(!harness.controller.responds(to: #selector(UITableViewDelegate.tableView(_:trailingSwipeActionsConfigurationForRowAt:))))
        let actions = try #require(harness.contextMenuActions(row: 0))
        #expect(actions.count == 1)
        #expect(actions.first?.attributes.contains(.destructive) == true)
    }

    @Test func othersCollectionsHaveNoFolderEntry() async throws {
        let harness = try await Harness(pages: [1: [1], 2: []], accountUID: 2)
        defer { harness.tearDown() }
        try await until { harness.table.numberOfRows(inSection: 0) == 1 }
        let row = IndexPath(row: 0, section: 0)
        let cell = harness.controller.tableView(harness.table, cellForRowAt: row)
        harness.controller.tableView(harness.table, willDisplay: cell, forRowAt: row)
        try await until { FolderURLProtocol.requestedPages.contains(2) }
        #expect(harness.controller.navigationItem.rightBarButtonItem == nil)
        #expect(harness.view("collection-folder-intro") == nil)
        #expect(harness.control("collection-folder-tab-all") == nil)
        #expect(harness.contextMenuActions(row: 0) == nil)
    }

    @Test func withFoldersLoadsEveryPageAndKeepsPostsMissingFromSite() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 99])
        let harness = try await Harness(pages: [1: [1, 2, 3], 2: [4, 5], 3: []], store: store)
        defer { harness.tearDown() }

        try await until { FolderURLProtocol.requestedPages == [1, 2, 3] }
        try await until { harness.table.numberOfRows(inSection: 0) == 5 }
        // 站点列表里没有 99 也留在分类里，分类只在本机操作时删除
        try await until { store.load(uid: 1).cachedTotalCount == 5 }
        #expect(store.load(uid: 1).entries(in: folderID).map(\.postID) == [1, 99])
        #expect(harness.control("collection-folder-tab-0") != nil)
        #expect(harness.controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "collection-folder-more")
        #expect(harness.controller.navigationItem.rightBarButtonItems?.last?.accessibilityIdentifier == "collection-folder-create")
        let actions = try #require(harness.contextMenuActions(row: 0))
        #expect(actions.count == 2)
        #expect(actions.first?.title == UserContentL10n.text("移至分类"))
        #expect(actions.last?.attributes.contains(.destructive) == true)
    }

    @Test func pagingFailureNeverPrunesLocalFolders() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 99])
        _ = try store.update(uid: 1) { $0.cachedTotalCount = 18 }
        let harness = try await Harness(pages: [1: [1, 2]], failingPages: [2], store: store)
        defer { harness.tearDown() }

        try await until { FolderURLProtocol.requestedPages == [1, 2] }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(store.load(uid: 1).entries(in: folderID).map(\.postID) == [1, 99])
        #expect(store.load(uid: 1).cachedTotalCount == 18)
        #expect(harness.control("collection-folder-tab-all")?.accessibilityValue == "18")
    }

    @Test func folderTabsSwitchInPlaceAndSupportReorderMode() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1, 2, 3])
        let harness = try await Harness(pages: [1: [1, 2, 3, 4], 2: []], store: store)
        defer { harness.tearDown() }
        try await until { FolderURLProtocol.requestedPages == [1, 2] }
        try await until { harness.table.numberOfRows(inSection: 0) == 4 }
        try await until { harness.control("collection-folder-tab-all")?.accessibilityValue == "4" }
        #expect(harness.control("collection-folder-tab-uncategorized")?.accessibilityValue == "1")
        #expect(harness.control("collection-folder-tab-0")?.accessibilityValue == "3")
        #expect(!harness.controller.tableView(harness.table, canMoveRowAt: IndexPath(row: 0, section: 0)))

        // 切到未分类：原地筛选，不发额外请求、不推新页面
        harness.control("collection-folder-tab-uncategorized")?.sendActions(for: .touchUpInside)
        #expect(harness.navigation.viewControllers.count == 1)
        #expect(harness.table.numberOfRows(inSection: 0) == 1)
        #expect(harness.cellIdentifier(row: 0) == "user-collection-post-4")
        #expect(FolderURLProtocol.requestedPages == [1, 2])

        // 切到自建分类：原地筛选，显示上下文条与排序按钮
        harness.control("collection-folder-tab-0")?.sendActions(for: .touchUpInside)
        #expect(harness.navigation.viewControllers.count == 1)
        #expect(harness.table.numberOfRows(inSection: 0) == 3)
        #expect(harness.label("collection-folder-summary") == Self.format("%ld 篇", 3))
        #expect(harness.controller.tableView(harness.table, canMoveRowAt: IndexPath(row: 0, section: 0)))

        let menu = try #require(harness.controller.navigationItem.rightBarButtonItem?.menu)
        let titles = menu.children.map(\.title)
        #expect(!titles.contains(UserContentL10n.text("调整顺序")))
        #expect(titles.contains(UserContentL10n.text("批量编辑")))

        // 点「排序」进入纯拖动排序模式（非多选）
        let sortButton = try #require(harness.view("collection-folder-sort-button") as? UIButton)
        #expect(sortButton.currentTitle == nil && sortButton.currentImage != nil)
        #expect(sortButton.accessibilityLabel == UserContentL10n.text("排序"))
        sortButton.sendActions(for: .touchUpInside)
        let toast = try #require(harness.window.subviews.first { $0.accessibilityIdentifier == BottomToast.accessibilityIdentifier })
        let messages = toast.subviews.compactMap { ($0 as? UILabel)?.text }
        #expect(messages.contains(UserContentL10n.text("拖动右侧手柄可调整顺序")))
        #expect(harness.table.isEditing)
        #expect((harness.controller.children.first as? UIPageViewController)?.dataSource == nil)
        #expect(!harness.table.allowsMultipleSelectionDuringEditing)
        #expect(harness.controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "collection-edit-done")

        harness.controller.tableView(harness.table, moveRowAt: IndexPath(row: 2, section: 0), to: IndexPath(row: 0, section: 0))
        #expect(store.load(uid: 1).entries(in: folderID).map(\.postID) == [3, 1, 2])

        // 退出排序并切回全部
        harness.controller.setReordering(false)
        #expect(!harness.table.isEditing)
        harness.control("collection-folder-tab-all")?.sendActions(for: .touchUpInside)
        #expect(harness.table.numberOfRows(inSection: 0) == 4)
        #expect(!harness.controller.tableView(harness.table, canMoveRowAt: IndexPath(row: 0, section: 0)))

        let pager = try #require(harness.controller.children.first as? UIPageViewController)
        let source = try #require(pager.dataSource)
        let all = try #require(pager.viewControllers?.first)
        #expect(source.pageViewController(pager, viewControllerBefore: all) == nil)
        let uncategorized = try #require(source.pageViewController(pager, viewControllerAfter: all))
        let folder = try #require(source.pageViewController(pager, viewControllerAfter: uncategorized))
        #expect(source.pageViewController(pager, viewControllerAfter: folder) == nil)

        // 中途回弹时仍停在原来的列表。
        let original = harness.table
        pager.delegate?.pageViewController?(pager, willTransitionTo: [uncategorized])
        pager.delegate?.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: [all], transitionCompleted: false)
        #expect(harness.table === original && harness.table.numberOfRows(inSection: 0) == 4)
        harness.controller.selectFilter(.folder(folderID))
        #expect(harness.control("collection-folder-select-button") == nil)
        harness.controller.openBatchEditor()
        let editor = try #require(harness.navigation.topViewController as? CollectionBatchEditViewController)
        editor.loadViewIfNeeded()
        #expect(!harness.table.isEditing)
        #expect(editor.tableView.numberOfRows(inSection: 0) == 3)
        #expect(editor.navigationItem.title == "A")
        let first = IndexPath(row: 0, section: 0)
        editor.tableView(editor.tableView, didSelectRowAt: first)
        #expect(editor.navigationItem.title == "A")
        editor.tableView(editor.tableView, didDeselectRowAt: first)
        #expect(editor.navigationItem.title == "A")
        try await until { harness.navigation.transitionCoordinator == nil }
        harness.navigation.popViewController(animated: false)
        harness.controller.selectFilter(.uncategorized)
        #expect(harness.table.numberOfRows(inSection: 0) == 1)
    }

    @Test func batchEditorShowsUncategorizedScope() async throws {
        let (store, _) = try Self.seededStore(postIDs: [1])
        let harness = try await Harness(pages: [1: [1, 2], 2: []], store: store)
        defer { harness.tearDown() }
        try await until { harness.control("collection-folder-tab-all")?.accessibilityValue == "2" }
        harness.controller.selectFilter(.uncategorized)
        harness.controller.openBatchEditor()
        let editor = try #require(harness.navigation.topViewController as? CollectionBatchEditViewController)
        editor.loadViewIfNeeded()
        #expect(editor.tableView.numberOfRows(inSection: 0) == 1)
        #expect(editor.navigationItem.title == UserContentL10n.text("未分类"))
    }

    @Test func deletedActiveFolderFallsBackToAll() async throws {
        let (store, folderID) = try Self.seededStore(postIDs: [1])
        let harness = try await Harness(pages: [1: [1, 2], 2: []], store: store)
        defer { harness.tearDown() }
        try await until { FolderURLProtocol.requestedPages == [1, 2] && harness.table.numberOfRows(inSection: 0) == 2 }
        harness.control("collection-folder-tab-0")?.sendActions(for: .touchUpInside)
        #expect(harness.table.numberOfRows(inSection: 0) == 1)

        _ = try store.update(uid: 1) { $0.deleteFolder(id: folderID) }
        harness.controller.viewWillAppear(false)
        #expect(harness.table.numberOfRows(inSection: 0) == 2)
        #expect(harness.control("collection-folder-tab-0") == nil)
    }

    @Test func introBannerDismissalIsRememberedPerAccount() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let harness = try await Harness(pages: [1: [1, 2], 2: []], introDefaults: defaults)
        defer { harness.tearDown() }
        try await until { harness.view("collection-folder-intro") != nil }
        let close = try #require(harness.view("collection-folder-intro-close") as? UIButton)
        close.sendActions(for: .touchUpInside)
        #expect(harness.view("collection-folder-intro") == nil)
        #expect(defaults.bool(forKey: "collectionFolders.introDismissed.1"))
        #expect(!defaults.bool(forKey: "collectionFolders.introDismissed.2"))

        let again = try await Harness(pages: [1: [1, 2], 2: []], introDefaults: defaults)
        defer { again.tearDown() }
        try await until { again.table.numberOfRows(inSection: 0) == 2 }
        #expect(again.view("collection-folder-intro") == nil)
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

    private static func format(_ key: String, _ values: CVarArg...) -> String {
        String(format: UserContentL10n.text(key), arguments: values)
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
    let navigation: UINavigationController
    let session: URLSession
    let directory: URL?

    init(
        pages: [Int: [Int]],
        failingPages: Set<Int> = [],
        accountUID: Int = 1,
        store: CollectionFolderStore? = nil,
        introDefaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!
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
            folderStore: folderStore,
            introDefaults: introDefaults
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        navigation = UINavigationController(rootViewController: controller)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
    }

    var table: UITableView {
        controller.tableView
    }

    func view(_ identifier: String) -> UIView? {
        allViews(controller.view).first { $0.accessibilityIdentifier == identifier }
    }

    func control(_ identifier: String) -> UIControl? {
        view(identifier) as? UIControl
    }

    func label(_ identifier: String) -> String? {
        (view(identifier) as? UILabel)?.text
    }

    func contextMenuActions(row: Int) -> [UIAction]? {
        let indexPath = IndexPath(row: row, section: 0)
        guard controller.tableView(table, contextMenuConfigurationForRowAt: indexPath, point: .zero) != nil,
              let menu = controller.contextMenuForRow(at: indexPath) else { return nil }
        return menu.children.compactMap { $0 as? UIAction }
    }

    func cellIdentifier(row: Int) -> String? {
        controller.tableView(table, cellForRowAt: IndexPath(row: row, section: 0)).accessibilityIdentifier
    }

    func tearDown() {
        navigation.setViewControllers([], animated: false)
        window.isHidden = true
        window.rootViewController = nil
        // 不使会话失效：列表滚动到底部触发的分页可能晚于收尾才发出，失效的会话会直接抛异常
        session.getAllTasks { $0.forEach { $0.cancel() } }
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
        // 只模拟收藏列表，个人资料等其他请求按失败处理，不计入页码
        guard request.url?.path.contains("list-collection") == true else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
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
