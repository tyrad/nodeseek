import Testing
import UIKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct MeAvatarRefreshTests {
    @Test func pullToRefreshKeepsCurrentAvatarUntilANewImageLoads() async throws {
        let original = image(.red)
        let identical = image(.red)
        let changed = image(.blue)
        let fixture = try await makePage(initialAvatar: original)
        defer { fixture.close() }
        try await waitUntil { fixture.avatar.image === original }

        let cases: [(current: UIImage, response: UIImage?, expected: UIImage)] = [
            (original, nil, original),
            (original, identical, identical),
            (identical, changed, changed)
        ]
        for (current, response, expected) in cases {
            fixture.refresh.beginRefreshing()
            #expect(fixture.refresh.isRefreshing)
            fixture.refresh.sendActions(for: .valueChanged)
            try await waitUntil { fixture.loader.isWaiting }
            #expect(fixture.avatar.image === current)

            fixture.loader.complete(response)
            try await waitUntil { !fixture.refresh.isRefreshing }
            #expect(fixture.avatar.image === expected)
        }
        #expect(fixture.loader.initialRequestCount == 1)
    }

    @Test func switchingAccountOrLoggingOutDiscardsPendingAvatarEvenWithTheSameURL() async throws {
        let original = image(.red)
        let secondAccountAvatar = image(.green)
        let stale = image(.blue)
        let fixture = try await makePage(initialAvatar: original)
        defer { fixture.close() }
        try await waitUntil { fixture.avatar.image === original }

        fixture.refresh.beginRefreshing()
        fixture.refresh.sendActions(for: .valueChanged)
        try await waitUntil { fixture.loader.isWaiting }
        fixture.loader.initialImage = secondAccountAvatar
        await fixture.store.save(account(named: "第二个账号"))
        await fixture.accountController.refreshNow()
        #expect(fixture.avatar.image !== original)
        try await waitUntil { fixture.avatar.image === secondAccountAvatar }

        fixture.loader.complete(stale)
        try await waitUntil { !fixture.refresh.isRefreshing }
        #expect(fixture.avatar.image === secondAccountAvatar)

        fixture.refresh.beginRefreshing()
        fixture.refresh.sendActions(for: .valueChanged)
        try await waitUntil { fixture.loader.isWaiting }
        await fixture.store.save(AccountResponse(displayName: "游客", isLoggedIn: false))
        await fixture.accountController.refreshNow()
        let guestAvatar = try #require(fixture.avatar.image)
        #expect(guestAvatar !== secondAccountAvatar)

        fixture.loader.complete(stale)
        try await waitUntil { !fixture.refresh.isRefreshing }
        #expect(fixture.avatar.image === guestAvatar)
    }

    private func image(_ color: UIColor) -> UIImage {
        let size = CGSize(width: 56, height: 56)
        return UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func account(named name: String) -> AccountResponse {
        AccountResponse(displayName: name, isLoggedIn: true, avatarURL: URL(string: "https://avatar.invalid/shared.png"))
    }

    private func makePage(initialAvatar: UIImage) async throws -> Fixture {
        let store = makeCurrentAccountStore()
        await store.save(account(named: "第一个账号"))
        let accountController = PostListSideMenuAccountController(
            currentAccountStore: store,
            accountRefresher: StoredAccountRefresher()
        )
        let loader = AvatarLoaderStub(initialImage: initialAvatar)
        let page = MeViewController(
            accountController: accountController,
            notificationClient: StubNotificationViewClient(unreadCount: .zero),
            avatarView: MeProfileAvatarView { url, refreshFromOrigin in
                await loader.load(url, refreshFromOrigin)
            }
        )
        page.loadViewIfNeeded()
        let refresh = try #require(page.view.subviews.compactMap { $0 as? UIScrollView }.first?.refreshControl)
        let avatar = try #require(descendants(of: page.view)
            .first { $0.accessibilityIdentifier == "me-profile-avatar" } as? UIImageView)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: page)
        window.makeKeyAndVisible()
        await accountController.refreshNow()
        return Fixture(
            window: window, previousWindow: previousWindow, accountController: accountController,
            store: store, avatar: avatar, refresh: refresh, loader: loader
        )
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition())
    }

    @MainActor
    private struct Fixture {
        let window: UIWindow
        let previousWindow: UIWindow?
        let accountController: PostListSideMenuAccountController
        let store: CurrentAccountStore
        let avatar: UIImageView
        let refresh: UIRefreshControl
        let loader: AvatarLoaderStub

        func close() {
            loader.complete(nil)
            window.isHidden = true
            previousWindow?.makeKey()
        }
    }

    @MainActor
    private final class AvatarLoaderStub {
        var initialImage: UIImage
        private(set) var initialRequestCount = 0
        private var pending: CheckedContinuation<UIImage?, Never>?
        var isWaiting: Bool { pending != nil }

        init(initialImage: UIImage) {
            self.initialImage = initialImage
        }

        func load(_ url: URL?, _ refreshFromOrigin: Bool) async -> UIImage? {
            guard refreshFromOrigin else {
                initialRequestCount += 1
                return initialImage
            }
            return await withCheckedContinuation { pending = $0 }
        }

        func complete(_ image: UIImage?) {
            pending?.resume(returning: image)
            pending = nil
        }
    }

    private struct StoredAccountRefresher: CurrentAccountRefreshing {
        func cachedAccount() async -> AccountResponse? { nil }
        func refreshIfNeeded(force: Bool, maxAge: TimeInterval) async -> AccountResponse? { nil }
    }
}
