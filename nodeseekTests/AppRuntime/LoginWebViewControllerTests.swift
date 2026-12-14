//
//  LoginWebViewControllerTests.swift
//  nodeseekTests
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
struct LoginWebViewControllerTests {
    @Test func showsHintAndCloseButton() throws {
        let cookieSession = SpyLoginCookieSession()
        let viewController = LoginWebViewController(
            cookieSession: cookieSession,
            automaticallyLoadsPage: false
        )

        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let hintContainer = try #require(viewController.view.firstView(accessibilityIdentifier: "login-hint-container"))
        let hintLabel = try #require(viewController.view.firstLabel(text: "登录成功后将自动关闭"))
        #expect(hintContainer.layer.cornerRadius == 12)
        #expect(hintContainer.frame.minX > 0)
        #expect(hintLabel.numberOfLines == 0)
        #expect(hintLabel.textAlignment == .natural)
        let closeButton = try #require(viewController.navigationItem.rightBarButtonItem)
        #expect(closeButton.accessibilityLabel == "关闭登录页")
        #expect(closeButton.title == nil)
        #expect(closeButton.image != nil)
        #expect(closeButton.tintColor == .label)
    }

    @Test(.serialized, arguments: [false, true])
    func closeRestoresSourceBeforeResumingAction(pushed: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let source = UIViewController()
        let navigation = UINavigationController(rootViewController: source)
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        var sourceWasReady: Bool?
        let login = LoginWebViewController(
            cookieSession: SpyLoginCookieSession(), automaticallyLoadsPage: false, readsAccountOnClose: false
        ) {
            sourceWasReady = navigation.visibleViewController === source && navigation.presentedViewController == nil
        }
        if pushed {
            navigation.pushViewController(login, animated: false)
        } else {
            await withCheckedContinuation { continuation in
                navigation.present(UINavigationController(rootViewController: login), animated: false) {
                    continuation.resume()
                }
            }
        }
        // 等非动画入栈真正显示后再点关闭，避免在首次布局前发起反向转场。
        window.layoutIfNeeded()
        for _ in 0..<100 where login.viewIfLoaded?.window == nil || navigation.transitionCoordinator != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(login.viewIfLoaded?.window === window)
        try #require(navigation.transitionCoordinator == nil)
        let close = try #require(login.navigationItem.rightBarButtonItem)
        _ = (close.target as AnyObject).perform(try #require(close.action))
        for _ in 0..<150 where sourceWasReady == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(sourceWasReady == true)
    }

    @Test(arguments: [false, true])
    func successfulLoginClosesOnlyOnce(onlyAfterLogin: Bool) async throws {
        let cookieSession = SpyLoginCookieSession()
        var closeCount = 0
        let controller = LoginWebViewController(
            cookieSession: cookieSession, automaticallyLoadsPage: false, readsAccountOnClose: false,
            onlyAfterLogin: onlyAfterLogin
        ) { closeCount += 1 }
        controller.loadViewIfNeeded()
        let html = """
        <div id="nsk-right-panel-container"><div class="user-card">
        <a href="/space/31037" class="Username">缭雾</a>
        </div></div>
        """
        await controller.closeIfLoggedIn(html: html)
        await controller.closeIfLoggedIn(html: html)
        let button = try #require(controller.navigationItem.rightBarButtonItem)
        _ = (button.target as AnyObject).perform(try #require(button.action))
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(closeCount == 1)
        #expect(cookieSession.captureWebViewSessionCount == 1)
        #expect(button.isEnabled == false)
    }

    @Test func loggedOutOrChallengePageStaysOpen() async {
        let cookieSession = SpyLoginCookieSession()
        var closeCount = 0
        let controller = LoginWebViewController(
            cookieSession: cookieSession, automaticallyLoadsPage: false
        ) { closeCount += 1 }
        controller.loadViewIfNeeded()
        for html in ["", "<form>登录失败</form>", "<html>Just a moment...</html>"] {
            await controller.closeIfLoggedIn(html: html)
        }
        #expect(closeCount == 0)
        #expect(cookieSession.captureWebViewSessionCount == 0)
        #expect(controller.navigationItem.rightBarButtonItem?.isEnabled == true)
    }

    @Test(arguments: [false, true])
    func cancelSyncsCookiesAndRespectsLoginRequirement(onlyAfterLogin: Bool) async throws {
        let cookieSession = SpyLoginCookieSession()
        var closeCount = 0
        let viewController = LoginWebViewController(
            cookieSession: cookieSession, automaticallyLoadsPage: false, readsAccountOnClose: false,
            onlyAfterLogin: onlyAfterLogin
        ) {
            closeCount += 1
        }
        viewController.loadViewIfNeeded()

        let closeButton = try #require(viewController.navigationItem.rightBarButtonItem)
        let action = try #require(closeButton.action)
        _ = (closeButton.target as AnyObject).perform(action)
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(cookieSession.captureWebViewSessionCount == 1)
        #expect(closeCount == (onlyAfterLogin ? 0 : 1))
    }

    @Test func closeStillCompletesWhenPageAccountCannotBeRead() async throws {
        let cookieSession = SpyLoginCookieSession()
        var closeCount = 0
        // 没加载页面时读取页面账号拿不到结果，关闭流程靠超时继续
        let viewController = LoginWebViewController(cookieSession: cookieSession, automaticallyLoadsPage: false) {
            closeCount += 1
        }
        viewController.loadViewIfNeeded()

        let closeButton = try #require(viewController.navigationItem.rightBarButtonItem)
        let action = try #require(closeButton.action)
        _ = (closeButton.target as AnyObject).perform(action)
        try await Task.sleep(nanoseconds: 1_500_000_000)

        #expect(cookieSession.captureWebViewSessionCount == 1)
        #expect(closeCount == 1)
    }

    @Test(arguments: [false, true])
    func closingBeforeAccountDetectionKeepsCleanupUntilRefreshConfirmsLogin(member: Bool) async throws {
        let suite = "login-close-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CurrentAccountStore(userDefaults: defaults)
        let session = SpyLoginCookieSession()
        let manager = DefaultSettingsSessionManager(
            cookieSession: session, currentAccountStore: store,
            nodeImageAPIKeyStore: FakeNodeImageAPIKeyStore(), defaults: defaults
        )
        await manager.logout()
        var closed = false
        let controller = LoginWebViewController(
            cookieSession: session, automaticallyLoadsPage: false, readsAccountOnClose: false
        ) { closed = true }
        controller.loadViewIfNeeded()
        let button = try #require(controller.navigationItem.rightBarButtonItem)
        _ = (button.target as AnyObject).perform(try #require(button.action))
        for _ in 0..<100 where !closed { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(closed)
        #expect(defaults.bool(forKey: CurrentAccountStore.pendingLogoutCleanupKey))

        let html = member
            ? #"<div id="nsk-right-panel-container"><div class="user-card"><a class="Username" href="/space/123">回归账号</a></div></div>"#
            : #"<a href="/signIn.html">登录</a>"#
        let response = HTMLResponse(statusCode: 200, headers: [:], finalURL: NodeSeekSite.baseURL, html: html)
        let refresher = CurrentAccountRefresher(htmlClient: StaticHTMLClient(response: response), store: store)
        let account = await refresher.refreshIfNeeded(force: true, maxAge: 0)
        #expect(account?.isLoggedIn == member)
        if member {
            #expect(manager.startPendingCleanup() == nil)
            let reloaded = CurrentAccountStore(userDefaults: defaults)
            #expect(await reloaded.snapshot()?.account.displayName == "回归账号")
        } else {
            let cleanup = try #require(manager.startPendingCleanup())
            await cleanup.value
            #expect(await store.snapshot() == nil)
        }
    }

    @Test func closeCancelsPendingInitialCookieSync() async throws {
        let cookieSession = SpyLoginCookieSession()
        cookieSession.suspendWebViewPreparation = true
        var closeCount = 0
        let viewController = LoginWebViewController(cookieSession: cookieSession, readsAccountOnClose: false) {
            closeCount += 1
        }
        viewController.loadViewIfNeeded()
        await cookieSession.waitForWebViewPreparationStart()

        let closeButton = try #require(viewController.navigationItem.rightBarButtonItem)
        let action = try #require(closeButton.action)
        _ = (closeButton.target as AnyObject).perform(action)
        try await Task.sleep(nanoseconds: 30_000_000)

        cookieSession.resumeWebViewPreparation()
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(cookieSession.prepareWebViewLoadObservedCancellation)
        #expect(cookieSession.captureWebViewSessionCount == 1)
        #expect(closeCount == 1)
    }
}

@MainActor
private final class SpyLoginCookieSession: NodeSeekCookieSessionManaging {
    private(set) var prepareWebViewLoadCount = 0
    private(set) var captureWebViewSessionCount = 0
    var suspendWebViewPreparation = false
    private(set) var prepareWebViewLoadObservedCancellation = false
    private var webViewPreparationStartContinuation: CheckedContinuation<Void, Never>?
    private var webViewPreparationResumeContinuation: CheckedContinuation<Void, Never>?

    func prepareWebViewLoad(userInterfaceStyle: UIUserInterfaceStyle?) async {
        prepareWebViewLoadCount += 1
        webViewPreparationStartContinuation?.resume()
        webViewPreparationStartContinuation = nil

        guard suspendWebViewPreparation else { return }

        await withCheckedContinuation { continuation in
            webViewPreparationResumeContinuation = continuation
        }
        prepareWebViewLoadObservedCancellation = Task.isCancelled
    }

    func captureWebViewSession() async {
        captureWebViewSessionCount += 1
    }

    func prepareHTTPLoad() async {}

    func prepareMediaRequest() async {}

    func clearLoginSession() async {}

    func waitForWebViewPreparationStart() async {
        guard prepareWebViewLoadCount == 0 else { return }

        await withCheckedContinuation { continuation in
            webViewPreparationStartContinuation = continuation
        }
    }

    func resumeWebViewPreparation() {
        webViewPreparationResumeContinuation?.resume()
        webViewPreparationResumeContinuation = nil
    }
}

private extension UIView {
    func firstView(accessibilityIdentifier: String) -> UIView? {
        if self.accessibilityIdentifier == accessibilityIdentifier {
            return self
        }

        for subview in subviews {
            if let matched = subview.firstView(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }

        return nil
    }

    func firstLabel(text: String) -> UILabel? {
        if let label = self as? UILabel, label.text == text {
            return label
        }

        for subview in subviews {
            if let matched = subview.firstLabel(text: text) {
                return matched
            }
        }

        return nil
    }
}
