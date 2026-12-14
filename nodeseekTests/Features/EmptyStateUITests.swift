import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class EmptyStateUITests: XCTestCase {
    private func show(_ page: UIViewController) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        window.rootViewController = UINavigationController(rootViewController: page)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        return window
    }

    func capture(_ window: UIWindow, _ name: String) async throws {
        let original = window.overrideUserInterfaceStyle
        let settings = AppTextSizeSettings.shared
        let offset = settings.pointOffset
        defer {
            window.overrideUserInterfaceStyle = original
            settings.setPointOffset(offset)
        }
        for (style, size, label) in [(UIUserInterfaceStyle.light, CGFloat.zero, "light"),
                                     (.dark, CGFloat.zero, "dark"),
                                     (.light, AppTextSizeSettings.maximumPointOffset, "large")] {
            settings.setPointOffset(size)
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(nanoseconds: 150_000_000)
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name + "-" + label
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func assertListFitsSafeArea(_ list: UIView, in page: UIViewController) {
        // 普通 iPhone 也要覆盖侧栏出现后列表重新排版的情况。
        let original = page.additionalSafeAreaInsets
        defer {
            page.additionalSafeAreaInsets = original
            page.view.layoutIfNeeded()
        }
        page.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 36)
        page.view.layoutIfNeeded()
        let frame = list.convert(list.bounds, to: page.view)
        let safe = page.view.safeAreaLayoutGuide.layoutFrame
        XCTAssertLessThan(safe.width, page.view.bounds.width)
        XCTAssertEqual(frame.minX, safe.minX, accuracy: 1)
        XCTAssertEqual(frame.maxX, safe.maxX, accuracy: 1)
    }

    func testEmptyProbeButtonOpensEditor() async throws {
        let suite = "empty-probe-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = ProbeMonitorViewController(viewModel: ProbeMonitorViewModel(store: ProbeInstanceStore(defaults: defaults)))
        let window = try show(page)
        try await capture(window, "probe")
        let table = try XCTUnwrap(page.view.notificationTestView(identifier: "probe-monitor-table"))
        assertListFitsSafeArea(table, in: page)
        let button = try XCTUnwrap(page.view.notificationTestView(identifier: "probe-empty-add") as? UIButton)
        XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil))
        XCTAssertTrue(hit === button || hit.isDescendant(of: button))
        button.sendActions(for: .touchUpInside)
        let editor = try XCTUnwrap(page.presentedViewController as? UINavigationController)
        XCTAssertTrue(editor.topViewController is ProbeInstanceEditorViewController)
        page.dismiss(animated: false)
    }

    func testMailSearchEmptyMessageClearsOnCancel() async throws {
        let transport = SeekMailRouteTransport()
        transport.mailPages.append(#"{"data":[],"pagination":{"total":0,"limit":20,"offset":0}}"#)
        transport.mailPages.append(transport.mailPages[0])
        let page = SeekMailInboxViewController(keyStore: InMemorySeekMailKeyStore(key: "sk_live_ok"),
                                              transport: transport.load, selectionStore: makeSelectionStore())
        let window = try show(page)
        await mailWaitUntil { page.model.phase == .loaded }
        page.showSearch()
        let field = try XCTUnwrap(page.view.mailTestView(id: "seek-mail-search") as? UITextField)
        field.text = "invoice"
        field.sendActions(for: .editingChanged)
        _ = field.delegate?.textFieldShouldReturn?(field)
        let table = try XCTUnwrap(page.view.mailTestView(id: "seek-mail-list") as? UITableView)
        await mailWaitUntil { table.backgroundView is EmptyStateView }
        let state = try XCTUnwrap(table.backgroundView as? EmptyStateView)
        XCTAssertEqual(state.messageLabel?.text, SeekMailL10n.text("没有找到相关邮件"))
        XCTAssertNil(state.button)
        try await capture(window, "mail")
        XCTAssertTrue(field.becomeFirstResponder())
        let coordinator = try XCTUnwrap(page.view.gestureRecognizers?.compactMap { $0.delegate as? KeyboardDismissCoordinator }.first)
        // 字号变化会替换列表背景，旧背景应已从键盘白名单移除。
        let visible = try XCTUnwrap(table.backgroundView as? EmptyStateView)
        if visible !== state { XCTAssertFalse(coordinator.acceptsBackground(state)) }
        XCTAssertTrue(coordinator.shouldDismiss(from: visible))
        window.layoutIfNeeded()
        let point = visible.convert(CGPoint(x: visible.bounds.midX, y: visible.bounds.midY), to: window)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil))
        XCTAssertTrue(coordinator.shouldDismiss(from: hit))
        XCTAssertFalse(coordinator.shouldDismiss(from: field))
        coordinator.dismissKeyboard()
        XCTAssertFalse(field.isFirstResponder)
        page.searchBar.cancel()
        await mailWaitUntil { page.model.phase == .loaded && table.backgroundView == nil }
        XCTAssertNil(table.backgroundView)
        XCTAssertFalse(page.model.isSearching)
        assertListFitsSafeArea(table, in: page)
    }

    func testNarrowFolderSwitchesBetweenHintAndImport() async throws {
        var imports = 0
        let action = UIAction(title: "Import from Uncategorized") { _ in imports += 1 }
        let state = EmptyStateView(symbol: "folder", title: "Technology", action: action, actionStyle: .secondary)
        let page = UIViewController()
        let window = try show(page)
        state.frame = CGRect(x: 0, y: 120, width: 320, height: 500)
        page.view.addSubview(state)
        let button = try XCTUnwrap(state.button)
        let settings = AppTextSizeSettings.shared
        let original = settings.pointOffset
        defer { settings.setPointOffset(original) }
        settings.setPointOffset(AppTextSizeSettings.maximumPointOffset)
        state.update(symbol: "folder", title: "Technology", message: "Move posts here from Favorites.")
        try await Task.sleep(nanoseconds: 60_000_000)
        window.layoutIfNeeded()
        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(try XCTUnwrap(state.messageLabel).isHidden)
        state.update(symbol: "folder", title: "Technology", actionTitle: action.title)
        try await Task.sleep(nanoseconds: 60_000_000)
        window.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(state.messageLabel).isHidden)
        XCTAssertFalse(button.isHidden)
        XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
        XCTAssertTrue(state.bounds.contains(button.convert(button.bounds, to: state)))
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(imports, 1)
    }

    func testEmptyConversationLeavesInputAccessible() async throws {
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let messages = StubDirectMessageLoader()
        messages.historyOverride = .init(success: true, peer: .init(id: 14496, name: "林舟"), messages: [])
        messages.canFinish = true
        let page = DirectMessageViewController(peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), isForeground: { true })
        let window = try show(page)
        let state = try XCTUnwrap(page.view.subviews.compactMap { $0 as? EmptyStateView }.first)
        for _ in 0..<100 where state.isHidden { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(state.isHidden)
        XCTAssertEqual(state.titleLabel?.text, DirectMessageL10n.text("还没有私信"))
        XCTAssertTrue(state.button?.isHidden == true)
        try await capture(window, "chat")
        let input = try XCTUnwrap(page.view.notificationTestView(identifier: "direct-message-input") as? UITextView)
        let point = input.convert(CGPoint(x: input.bounds.midX, y: input.bounds.midY), to: window)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil))
        XCTAssertTrue(hit === input || hit.isDescendant(of: input))
        XCTAssertTrue(input.becomeFirstResponder())
        let coordinator = try XCTUnwrap(page.view.gestureRecognizers?.compactMap { $0.delegate as? KeyboardDismissCoordinator }.first)
        let middle = state.convert(CGPoint(x: state.bounds.midX, y: state.bounds.midY), to: window)
        let background = try XCTUnwrap(window.hitTest(middle, with: nil))
        XCTAssertTrue(coordinator.shouldDismiss(from: background))
        coordinator.dismissKeyboard()
        XCTAssertFalse(input.isFirstResponder)
    }
}

extension EmptyStateUITests {
    private func retry(_ table: UITableView, in window: UIWindow) throws {
        window.layoutIfNeeded()
        let state = try XCTUnwrap(table.backgroundView as? EmptyStateView)
        let button = try XCTUnwrap(state.button)
        XCTAssertEqual(button.configuration?.title, UserContentL10n.text("重试"))
        XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil))
        XCTAssertTrue(hit === button || hit.isDescendant(of: button))
        button.sendActions(for: .touchUpInside)
    }

    func testHotListEmptyAndFailure() async throws {
        let settings = HotListSourceSettings(userDefaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        let repository = HotListRepository(settings: settings, loader: { url in
            if url == HotListKind.realtime.defaultURL { throw URLError(.notConnectedToInternet) }
            return Data(#"{"posts":[]}"#.utf8)
        })
        let page = HotListViewController(repository: repository, settings: settings)
        let window = try show(page)
        let table = try XCTUnwrap(page.page(for: .realtime)?.tableView)
        await mailWaitUntil { table.backgroundView?.accessibilityIdentifier == "hot-list-error" }
        let error = try XCTUnwrap(table.backgroundView as? EmptyStateView)
        XCTAssertEqual(error.button?.accessibilityIdentifier, "hot-list-retry-button")
        XCTAssertEqual(error.verticalOffset, -40)
        try await capture(window, "hot-error")
        page.select(.daily, animated: false)
        let daily = try XCTUnwrap(page.page(for: .daily)?.tableView)
        await mailWaitUntil { daily.backgroundView?.accessibilityIdentifier == "hot-list-empty" }
        let empty = try XCTUnwrap(daily.backgroundView as? EmptyStateView)
        XCTAssertNil(empty.button)
        XCTAssertEqual(empty.verticalOffset, -40)
        try await capture(window, "hot-empty")
    }

    func testBalanceRetryShowsEmptyList() async throws {
        let client = CreditScreenClient()
        let page = UserCreditViewController(uid: 31037, client: client)
        let window = try show(page)
        await mailWaitUntil { client.pending != nil }
        try XCTUnwrap(client.pending).resume(throwing: URLError(.timedOut))
        client.pending = nil
        await mailWaitUntil { page.tableView.backgroundView != nil }
        try await capture(window, "credit-error")
        try retry(page.tableView, in: window)
        await mailWaitUntil { client.pending != nil }
        try XCTUnwrap(client.pending).resume(returning: UserCreditPage(records: [], total: 0))
        client.pending = nil
        await mailWaitUntil { page.model.hasLoaded }
        let empty = try XCTUnwrap(page.tableView.backgroundView as? EmptyStateView)
        XCTAssertEqual(empty.messageLabel?.text, "暂无鸡腿记录")
        XCTAssertEqual(empty.verticalOffset, 60)
        XCTAssertNil(empty.button)
        try await capture(window, "credit-empty")
        XCTAssertEqual(client.pages, [1, 1])
    }

    func testStardustEmptyList() async throws {
        let client = LedgerScreenClient()
        let page = UserStardustViewController(uid: 31037, client: client)
        let window = try show(page)
        await mailWaitUntil { client.pending != nil }
        try XCTUnwrap(client.pending).resume(returning: UserStardustPage(records: [], hasMore: false, cursor: nil))
        client.pending = nil
        await mailWaitUntil { page.model.hasLoaded }
        let empty = try XCTUnwrap(page.tableView.backgroundView as? EmptyStateView)
        XCTAssertEqual(empty.messageLabel?.text, "暂无星辰记录")
        XCTAssertEqual(empty.verticalOffset, 60)
        XCTAssertNil(empty.button)
        try await capture(window, "stardust-empty")
    }

    func testFollowersRetryKeepsSelectedList() async throws {
        let client = ConnectionsScreenClient()
        let page = UserConnectionsViewController(initialKind: .followers, client: client)
        let window = try show(page)
        let table = try XCTUnwrap(page.view.notificationTestView(identifier: "connections-list-followers") as? UITableView)
        await mailWaitUntil { client.pending[.followers] != nil }
        try XCTUnwrap(client.pending.removeValue(forKey: .followers)).resume(throwing: URLError(.timedOut))
        await mailWaitUntil { table.backgroundView != nil }
        try await capture(window, "fans-error")
        try retry(table, in: window)
        await mailWaitUntil { client.pending[.followers] != nil }
        try XCTUnwrap(client.pending.removeValue(forKey: .followers)).resume(returning: [])
        await mailWaitUntil { (table.backgroundView as? EmptyStateView)?.messageLabel?.text == UserConnectionKind.followers.emptyText }
        let empty = try XCTUnwrap(table.backgroundView as? EmptyStateView)
        XCTAssertEqual(empty.messageLabel?.text, UserConnectionKind.followers.emptyText)
        XCTAssertEqual(empty.verticalOffset, 0)
        XCTAssertNil(empty.button)
        try await capture(window, "fans-empty")
        assertListFitsSafeArea(table, in: page)
        XCTAssertEqual(client.calls, [.followers, .followers])
    }
}
