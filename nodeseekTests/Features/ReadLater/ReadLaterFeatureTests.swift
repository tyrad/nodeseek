import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct ReadLaterFeatureTests {
    @Test func storePersistsAndNotifies() throws {
        let file = makeFile()
        let store = ReadLaterStore(file: file)
        var notifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: ReadLaterStore.didChangeNotification, object: store, queue: nil
        ) { _ in notifications += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        #expect(store.add(makeRecord("1", page: 2)))
        store.updateProgress(postID: "missing", page: 3, title: nil, avatarURL: nil)
        store.flush()

        #expect(notifications == 1)
        #expect(ReadLaterStore(file: file).records.map(\.page) == [2])
    }

    @Test func unreadableFileIsKeptAndRejectsChanges() throws {
        let file = makeFile()
        try file.write(ReadLaterList())
        try Data("oops".utf8).write(to: file.url)
        let store = ReadLaterStore(file: file)

        #expect(store.add(makeRecord("1")) == false)
        store.flush()
        #expect(try Data(contentsOf: file.url) == Data("oops".utf8))
    }

    @Test func listShowsProgressDimsOpenedAndOpensSavedPage() throws {
        let store = ReadLaterStore(file: makeFile())
        store.add(makeRecord("1", page: 5))
        store.add(makeRecord("2"))
        let list = ReadLaterViewController(store: store)
        let navigation = UINavigationController(rootViewController: list)
        list.loadViewIfNeeded()
        #expect(list.tableView.numberOfRows(inSection: 0) == 2)
        func labels(row: Int) -> [UILabel] {
            list.tableView(list.tableView, cellForRowAt: IndexPath(row: row, section: 0))
                .contentView.subviews.compactMap { $0 as? UILabel }
        }
        #expect(labels(row: 1).contains { $0.text?.contains("看到第 5 页") == true })
        #expect(labels(row: 1).first { $0.text == "帖子 1" }?.textColor == ReadingColors.text)

        list.tableView(list.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        #expect(labels(row: 1).first { $0.text == "帖子 1" }?.textColor == .secondaryLabel)

        #expect(store.records.first { $0.postID == "1" }?.openedAt != nil)
        #expect(store.records.map(\.postID) == ["2", "1"])
        let detail = try #require(navigation.viewControllers.last as? PostDetailViewController)
        #expect(detail.initialPage == 5)
        #expect(detail.tracksReadLaterPage)
    }

    @Test func removingLastRowShowsEmptyState() {
        let store = ReadLaterStore(file: makeFile())
        store.add(makeRecord("1"))
        let list = ReadLaterViewController(store: store)
        list.loadViewIfNeeded()
        #expect(list.tableView.backgroundView == nil)

        #expect(list.removeRow(at: IndexPath(row: 0, section: 0)))

        #expect(store.records.isEmpty)
        #expect(list.tableView.backgroundView != nil)
    }

    @Test func menuToggleAddsThenRemovesAndTracksPage() {
        let store = ReadLaterStore(file: makeFile())
        let detail = makeDetail(store: store, page: 3)

        detail.toggleReadLater()
        #expect(store.records.map(\.page) == [3])
        #expect(detail.tracksReadLaterPage)

        // 刚加入后继续往后看，离开时也要记住新页码。
        detail.render(detail: makePost(page: 4))
        detail.saveReadLaterPage()
        #expect(store.records.map(\.page) == [4])

        detail.toggleReadLater()
        #expect(store.records.isEmpty)
    }

    @Test func pageIsSavedOnlyWhenOpenedFromListOrJustAdded() {
        let store = ReadLaterStore(file: makeFile())
        store.add(makeRecord("9", page: 5))

        let fromHome = makeDetail(store: store, page: 1)
        fromHome.saveReadLaterPage()
        #expect(store.records.first?.page == 5)

        let fromList = makeDetail(store: store, page: 7)
        fromList.tracksReadLaterPage = true
        fromList.saveReadLaterPage()
        #expect(store.records.first?.page == 7)
    }

    @Test func fallingBackToFirstPageAlsoFixesSharedLink() {
        let detail = PostDetailViewController(presenter: SpyPostDetailPresenter(), currentPage: 9)
        detail.tracksReadLaterPage = true
        detail.loadViewIfNeeded()
        detail.render(detail: makePost(page: 1))
        #expect(detail.shouldShowInitialPageHint == false)
        #expect(detail.resolvedDetailURL() == NodeSeekSite.postURL(id: "9", page: 1))
    }

    @Test func restrictedPostKeepsKnownTitleAndSavedPage() {
        let store = ReadLaterStore(file: makeFile())
        let detail = PostDetailViewController(
            presenter: SpyPostDetailPresenter(),
            initialHeader: PostDetailHeaderContent(postID: "9", title: "原标题", authorName: "楼主", avatarURL: nil, metadataText: nil)
        )
        detail.readLaterStore = store
        detail.loadViewIfNeeded()
        detail.render(detail: makePost(page: 1, title: "受限帖子", restricted: true))
        detail.toggleReadLater()
        #expect(store.records.map(\.title) == ["原标题"])

        store.updateProgress(postID: "9", page: 6, title: nil, avatarURL: nil)
        detail.saveReadLaterPage()
        #expect(store.records.map(\.page) == [6])
    }

    @Test func swipeCommitsOnceOnlyWhenArmedAndPopped() async throws {
        #expect(try await runSwipe(endsInZone: true, cancelled: false) == 1)
        #expect(try await runSwipe(endsInZone: true, cancelled: true) == 0)
        #expect(try await runSwipe(endsInZone: false, cancelled: false) == 0)
    }

    /// 模拟一次侧滑，返回提交次数，并确认扇形最后被移除。
    private func runSwipe(endsInZone: Bool, cancelled: Bool) async throws -> Int {
        let navigation = SwipeNavigationController(rootViewController: UIViewController())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let coordinator = ReadLaterSwipeCoordinator()
        coordinator.attach(to: navigation)
        let transition = FakeTransitionCoordinator(containerView: navigation.view)
        var commits = 0
        coordinator.beginPop(with: transition, removesFromList: false) { commits += 1 }
        func zones() -> [UIView] { navigation.view.subviews.filter { $0 is ReadLaterSwipeZoneView } }
        #expect(zones().count == 1)

        navigation.fakePop.send(CGPoint(x: 200, y: 500), start: CGPoint(x: 2, y: 450))
        let end = endsInZone ? CGPoint(x: 350, y: 800) : CGPoint(x: 350, y: 300)
        navigation.fakePop.send(end, start: CGPoint(x: 2, y: 450))
        // 手指停住不动，靠计时补一次更新才会选中。
        try await Task.sleep(nanoseconds: 300_000_000)
        transition.finish(cancelled: cancelled)
        transition.finish(cancelled: cancelled)
        for _ in 0..<40 where !zones().isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(zones().isEmpty)
        return commits
    }

    @Test func swipeZoneTellsWhenReleasingTakesEffect() {
        func makeZone(removes: Bool) -> ReadLaterSwipeZoneView {
            ReadLaterSwipeZoneView(
                bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
                safeAreaInsets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
                isRightToLeft: false, removesFromList: removes
            )
        }
        let add = makeZone(removes: false)
        #expect(add.statusText == "稍后阅读")
        add.setArmed(true)
        #expect(add.statusText == "松手加入")
        add.setArmed(false)
        #expect(add.statusText == "稍后阅读")

        let remove = makeZone(removes: true)
        remove.setArmed(true)
        #expect(remove.statusText == "松手移出")
    }

    @Test func masterSwitchDefaultsOffAndGatesSwipe() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReadLaterSettings(userDefaults: defaults)
        #expect(settings.isEnabled == false)
        #expect(settings.addsOnSwipeBack)
        #expect(settings.showsSwipeZone == false)

        settings.isEnabled = true
        #expect(ReadLaterSettings(userDefaults: defaults).showsSwipeZone)
        let list = ReadLaterViewController(store: ReadLaterStore(file: makeFile()), settings: settings)
        #expect(list.emptyMessage.contains("右滑返回"))

        settings.addsOnSwipeBack = false
        #expect(ReadLaterSettings(userDefaults: defaults).showsSwipeZone == false)
        #expect(list.emptyMessage.contains("右滑返回") == false)
    }

    @Test func settingsPageShowsSwipeSwitchOnlyWhenEnabled() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReadLaterSettings(userDefaults: defaults)
        let page = SettingsPostsMessagesViewController(readLaterSettings: settings)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func toggle(row: Int) throws -> UISwitch {
            let cell = page.tableView(page.tableView, cellForRowAt: IndexPath(row: row, section: 1))
            return try #require(cell.accessoryView as? UISwitch)
        }
        #expect(page.tableView.numberOfRows(inSection: 1) == 1)

        let master = try toggle(row: 0)
        master.isOn = true
        master.sendActions(for: .valueChanged)
        #expect(settings.isEnabled)
        #expect(page.tableView.numberOfRows(inSection: 1) == 2)
        #expect(try toggle(row: 1).isOn)

        master.isOn = false
        master.sendActions(for: .valueChanged)
        #expect(page.tableView.numberOfRows(inSection: 1) == 1)
    }

    @Test func tabBarHidesEntryWhenOffAndRestoresItsPlace() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReadLaterSettings(userDefaults: defaults)
        let layout = AppNavigationLayoutSettings(userDefaults: defaults)
        settings.isEnabled = true
        layout.setTabItems([.home, .readLater, .notification, .me])
        let tabs = MainTabBarController(layoutSettings: layout)
        #expect(tabs.tabItems == [.home, .readLater, .notification, .me])

        settings.isEnabled = false
        #expect(tabs.tabItems == [.home, .notification, .me])
        #expect(layout.isAvailable(.readLater) == false)

        settings.isEnabled = true
        #expect(tabs.tabItems == [.home, .readLater, .notification, .me])
    }

    @Test func sideMenuAndMePageFollowMasterSwitch() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReadLaterSettings(userDefaults: defaults)

        let menu = PostListSideMenuViewController(
            currentAccountStore: CurrentAccountStore(userDefaults: defaults, storageKey: "account"),
            readLaterSettings: settings
        )
        menu.loadViewIfNeeded()
        menu.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        func button(_ name: String) throws -> UIButton {
            try #require(find("post-list-side-menu-\(name)-button", in: menu.view) as? UIButton)
        }
        func gap(_ upper: String, _ lower: String) throws -> CGFloat {
            menu.view.setNeedsLayout()
            menu.view.layoutIfNeeded()
            return try button(lower).frame.minY - button(upper).frame.maxY
        }
        #expect(try button("read-later").isHidden)
        #expect(abs(try gap("recent-visited", "hot-list") - 8) < 0.5)

        let me = MeViewController(readLaterSettings: settings)
        me.loadViewIfNeeded()
        func meRow() -> UIView? { find("me-read-later-row", in: me.view) }
        #expect(meRow()?.isHidden == true)

        settings.isEnabled = true
        #expect(try button("read-later").isHidden == false)
        #expect(abs(try gap("recent-visited", "read-later") - 8) < 0.5)
        #expect(abs(try gap("read-later", "hot-list") - 8) < 0.5)
        #expect(meRow()?.isHidden == false)
    }

    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for subview in view.subviews {
            if let match = find(identifier, in: subview) { return match }
        }
        return nil
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "read-later-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    private func makeDetail(store: ReadLaterStore, page: Int) -> PostDetailViewController {
        let detail = PostDetailViewController(presenter: SpyPostDetailPresenter(), currentPage: page)
        detail.readLaterStore = store
        detail.loadViewIfNeeded()
        detail.render(detail: makePost(page: page))
        return detail
    }

    private func makePost(page: Int, title: String = "测试帖子", restricted: Bool = false) -> PostDetail {
        PostDetail(
            id: "9", title: title, authorName: "楼主", avatarURL: nil, metadataText: "",
            contentHTML: "<p>正文</p>", isRestricted: restricted, comments: [], page: page
        )
    }

    private func makeRecord(_ id: String, page: Int = 1) -> ReadLaterRecord {
        ReadLaterRecord(postID: id, title: "帖子 \(id)", url: NodeSeekSite.postURL(id: id, page: 1), page: page)
    }

    private func makeFile() -> ReadLaterFile {
        ReadLaterFile(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("read-later-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("list.json"))
    }
}

/// 用可控的返回手势替换系统手势，手指位置由测试给出。
private final class SwipeNavigationController: UINavigationController {
    let fakePop = FakePopGesture()
    override var interactivePopGestureRecognizer: UIGestureRecognizer? { fakePop }
}

private final class FakePopGesture: UIPanGestureRecognizer {
    private var point = CGPoint.zero
    private var origin = CGPoint.zero
    private var targets: [(target: NSObject, action: Selector)] = []

    override var state: UIGestureRecognizer.State {
        get { .changed }
        set {}
    }
    override func location(in view: UIView?) -> CGPoint { point }
    override func translation(in view: UIView?) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
    override func addTarget(_ target: Any, action: Selector) {
        if let target = target as? NSObject { targets.append((target, action)) }
    }

    func send(_ location: CGPoint, start: CGPoint) {
        point = location
        origin = start
        targets.forEach { _ = $0.target.perform($0.action, with: self) }
    }
}

private final class FakeTransitionCoordinator: NSObject, UIViewControllerTransitionCoordinator {
    let containerView: UIView
    private(set) var isCancelled = false
    private var completions: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []
    private var changes: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []

    init(containerView: UIView) { self.containerView = containerView }

    func finish(cancelled: Bool) {
        isCancelled = cancelled
        changes.forEach { $0(self) }
        completions.forEach { $0(self) }
        completions = []
    }

    let isAnimated = true
    let presentationStyle = UIModalPresentationStyle.none
    let initiallyInteractive = true
    let isInterruptible = true
    let isInteractive = true
    let transitionDuration: TimeInterval = 0.3
    let percentComplete: CGFloat = 0
    let completionVelocity: CGFloat = 1
    let completionCurve = UIView.AnimationCurve.easeInOut
    let targetTransform = CGAffineTransform.identity
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
    func animate(
        alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil
    ) -> Bool {
        if let completion { completions.append(completion) }
        return true
    }
    func animateAlongsideTransition(
        in view: UIView?,
        animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil
    ) -> Bool { false }
    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {
        changes.append(handler)
    }
}
