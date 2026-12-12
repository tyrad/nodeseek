#if targetEnvironment(simulator)
import Foundation
import Testing
import WebKit
@testable import nodeseek

/// 回归 #44：加载通知页时收到 -999（导航被替换），已读请求没发出就被判失败。
@MainActor
@Suite(.serialized)
struct NotificationReadNavigationCancelTests {
    /// 首次加载被取消后，只重试页面加载，已读请求只提交一次。
    @Test(arguments: [1, 2, 3])
    func markAllRetriesCancelledPageOnce(attempt: Int) async throws {
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let page = try WebViewJSONPostFixture.page(path: path, body: #"{"success":true}"#)

        let webView = try #require(Mirror(reflecting: loader).descendant("webView") as? WKWebView,
                                   "无法取得加载器持有的测试网页")
        let injector = CancelledNavigationInjector(loader: loader)
        webView.navigationDelegate = injector
        defer { webView.navigationDelegate = loader }

        let object = try await WebViewJSONPost.submit(
            using: loader, pageURL: page, apiPath: path, bodyJSON: "",
            timeoutInterval: 5, actionName: "通知标记已读"
        )
        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)

        try #require(injector.injectedCount == 1, "第 \(attempt) 次，未能在加载中注入 -999")
        #expect(injector.navigationCount == 2)
        try #require(result.ok, "第 \(attempt) 次，收到 -999 后=\(result.reason)")
        let count = try await loader.runPageAutomationScript(
            pageURL: page, source: "return {count: window.requestCount};", arguments: [:],
            timeoutInterval: 5, actionName: "检查提交次数"
        )
        #expect(count["count"] as? Int == 1)
    }

    @Test
    func repeatedCancellationStopsAfterOneRetry() async throws {
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }
        let page = try WebViewJSONPostFixture.page(path: "/read", body: #"{"success":true}"#)
        let webView = try #require(Mirror(reflecting: loader).descendant("webView") as? WKWebView)
        let injector = CancelledNavigationInjector(loader: loader, limit: 3)
        webView.navigationDelegate = injector
        defer { webView.navigationDelegate = loader }

        await #expect(throws: URLError(.cancelled)) {
            _ = try await WebViewJSONPost.submit(
                using: loader, pageURL: page, apiPath: "/read", bodyJSON: "",
                timeoutInterval: 5, actionName: "通知标记已读"
            )
        }
        #expect(injector.navigationCount == 2)
    }

    /// 页面还没加载完就自己跳到别的地址（如登录跳转），跳转后的页面应照常完成提交。
    @Test(arguments: [1, 2, 3])
    func markAllFollowsRedirectBeforePageFinishes(attempt: Int) async throws {
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let server = try await LocalHTTPFixtureServer.start(routes: [
            "/notification": .init(body: Self.redirectingPage),
            "/ready": .init(body: WebViewJSONPostFixture.html(path: path, body: #"{"success":true}"#)),
            "/hang": .init(hangs: true)
        ])
        defer { server.stop() }
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }

        let object = try await WebViewJSONPost.submit(
            using: loader, pageURL: server.url("/notification"), apiPath: path, bodyJSON: "",
            timeoutInterval: 5, actionName: "通知标记已读"
        )
        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)

        try #require(result.ok, "第 \(attempt) 次，页面跳转后=\(result.reason)")
    }

    /// Cloudflare 验证页加载中自动放行并跳回目标页时，照常完成提交。
    @Test(arguments: [1, 2, 3])
    func markAllFollowsChallengePageThatPassesMidLoad(attempt: Int) async throws {
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let server = try await LocalHTTPFixtureServer.start(routes: [
            "/notification": .init(status: 403, headers: ["cf-mitigated": "challenge"], body: Self.redirectingPage),
            "/ready": .init(body: WebViewJSONPostFixture.html(path: path, body: #"{"success":true}"#)),
            "/hang": .init(hangs: true)
        ])
        defer { server.stop() }
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }

        let object = try await WebViewJSONPost.submit(
            using: loader, pageURL: server.url("/notification"), apiPath: path, bodyJSON: "",
            timeoutInterval: 5, actionName: "通知标记已读"
        )
        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)

        try #require(result.ok, "第 \(attempt) 次，验证页放行后=\(result.reason)")
    }

    /// Cloudflare 验证没通过时，明确报需要网页验证，提示文案带上原因。
    @Test
    func markAllReportsChallengeWhenChallengeStays() async throws {
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let server = try await LocalHTTPFixtureServer.start(routes: [
            "/notification": .init(
                status: 403,
                headers: ["cf-mitigated": "challenge"],
                body: "<!doctype html><title>Just a moment...</title><p>checking</p>"
            )
        ])
        defer { server.stop() }
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }

        let object = try await WebViewJSONPost.submit(
            using: loader, pageURL: server.url("/notification"), apiPath: path, bodyJSON: "",
            timeoutInterval: 20, actionName: "通知标记已读"
        )
        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)

        #expect(!result.ok)
        #expect(result.reason == "challenge")
        let message = NotificationMarkViewedFailureMessage.make(
            statusCode: result.statusCode, reason: result.reason, serverMessage: result.message
        )
        #expect(message.hasPrefix(NSLocalizedString("需要网页验证，请打开通知网页后重试", comment: "")))
    }

    /// 上一个页面留在网页里，新页面还在等响应时，旧页面脚本发起跳转。
    @Test(arguments: [1, 2, 3])
    func markAllSurvivesPreviousPageNavigatingDuringLoad(attempt: Int) async throws {
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let server = try await LocalHTTPFixtureServer.start(routes: [
            "/previous": .init(body: "<!doctype html><script>setTimeout(() => location.href = '/elsewhere', 500);</script>"),
            "/elsewhere": .init(body: "<!doctype html><p>elsewhere</p>"),
            "/notification": .init(
                body: WebViewJSONPostFixture.html(path: path, body: #"{"success":true}"#),
                delay: 1.5
            )
        ])
        defer { server.stop() }
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }
        _ = try await loader.load(request: URLRequest(url: server.url("/previous")), timeoutInterval: 5)

        let object = try await WebViewJSONPost.submit(
            using: loader, pageURL: server.url("/notification"), apiPath: path, bodyJSON: "",
            timeoutInterval: 5, actionName: "通知标记已读"
        )
        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)

        try #require(result.ok, "第 \(attempt) 次，旧页面跳转后=\(result.reason)")
    }

    /// 挂起的 iframe 让主页面一直算作加载中，随后脚本跳转，复现「加载到一半被替换」。
    private static let redirectingPage = """
    <!doctype html><meta charset="utf-8"><title>Just a moment...</title><body>
    <iframe src="/hang"></iframe>
    <script>setTimeout(() => location.replace('/ready'), 300);</script>
    </body>
    """
}

/// 用取消替换完成回调，避免在导航仍运行时注入失败，导致同一次导航回报两次终态。
@MainActor
private final class CancelledNavigationInjector: NSObject, WKNavigationDelegate {
    private let loader: HiddenWebViewLoader
    private let limit: Int
    private(set) var navigationCount = 0
    private(set) var injectedCount = 0

    init(loader: HiddenWebViewLoader, limit: Int = 1) {
        self.loader = loader
        self.limit = limit
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationCount += 1
        loader.webView(webView, didStartProvisionalNavigation: navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loader.webView(webView, didCommit: navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if injectedCount < limit {
            injectedCount += 1
            loader.webView(webView, didFail: navigation, withError: URLError(.cancelled))
        } else {
            loader.webView(webView, didFinish: navigation)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        loader.webView(webView, decidePolicyFor: navigationResponse, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loader.webView(webView, didFail: navigation, withError: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        loader.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loader.webViewWebContentProcessDidTerminate(webView)
    }
}
#endif
