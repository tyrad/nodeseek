#if targetEnvironment(simulator)
import Foundation
import Testing
import WebKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct NotificationReadProcessTerminationTests {
    @Test(arguments: [1, 2, 3])
    func markAllAfterLosingThePageProcess(attempt: Int) async throws {
        let channel = HiddenWebViewChannel.isolated(UUID())
        let loader = HiddenWebViewLoader.loader(for: channel)
        defer { HiddenWebViewLoader.releaseLoader(for: channel) }
        let path = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe).apiPath
        let page = try WebViewJSONPostFixture.page(path: path, body: #"{"success":true}"#)

        func markAll() async throws -> NodeSeekNotificationMarkViewedAutomationResponse {
            let object = try await WebViewJSONPost.submit(
                using: loader, pageURL: page, apiPath: path, bodyJSON: "",
                timeoutInterval: 5, actionName: "通知标记已读"
            )
            return NodeSeekNotificationMarkViewedAutomationResponse(object: object)
        }
        let initial = try await markAll()
        try #require(initial.ok)

        let webView = try #require(Mirror(reflecting: loader).descendant("webView") as? WKWebView,
                                   "无法取得加载器持有的测试网页")
        let killProcess = NSSelectorFromString("_killWebContentProcess")
        try #require(webView.responds(to: killProcess), "此模拟器不支持终止测试网页的内容进程")

        // 在两次请求之间观察真实的终止回调，让生产代理照常处理它。
        do {
            let observer = ProcessTerminationObserver()
            observer.delegate = loader
            webView.navigationDelegate = observer
            defer { webView.navigationDelegate = loader }
            _ = webView.perform(killProcess)
            for _ in 0..<200 where !observer.terminated {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            try #require(observer.terminated)
        }

        let result = try await markAll()
        try #require(result.ok, "第 \(attempt) 次，进程终止后=\(result.reason)")
        let count = try await loader.runPageAutomationScript(
            pageURL: page, source: "return {count: window.requestCount};", arguments: [:],
            timeoutInterval: 5, actionName: "检查重载后的提交次数"
        )
        #expect(count["count"] as? Int == 1)
    }
}

@MainActor
private final class ProcessTerminationObserver: NSObject, WKNavigationDelegate {
    weak var delegate: HiddenWebViewLoader?
    var terminated = false

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        delegate?.webViewWebContentProcessDidTerminate(webView)
        terminated = true
    }
}
#endif
