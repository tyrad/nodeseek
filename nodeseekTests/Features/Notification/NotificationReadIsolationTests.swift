#if targetEnvironment(simulator)
import Testing
import UIKit
import WebKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct NotificationReadIsolationTests {
    @Test func memoryWarningKeepsBusyPageAndReleasesItWhenIdle() async throws {
        defer { HiddenWebViewPageActionScheduler.invalidatePreparedPage() }
        func notificationLoader() async throws -> HiddenWebViewLoader {
            try await withHiddenWebViewPageActionLoader(scheduler: .notificationRead, logMessage: "检查通知页") { $0 }
        }
        let busy = try await withHiddenWebViewPageActionLoader(scheduler: .notificationRead, logMessage: "通知操作中") { loader in
            UIApplication.shared.delegate?.applicationDidReceiveMemoryWarning?(.shared)
            return loader
        }
        let reused = try await notificationLoader()
        #expect(busy === reused)
        UIApplication.shared.delegate?.applicationDidReceiveMemoryWarning?(.shared)
        let recreated = try await notificationLoader()
        #expect(recreated !== busy)
    }

    @Test func accountSwitchCancelsQueuedRead() async throws {
        defer { HiddenWebViewPageActionScheduler.invalidatePreparedPage() }
        let queued = try await withHiddenWebViewPageActionLoader(scheduler: .notificationRead, logMessage: "旧账号操作") { _ in
            var started = false
            let task = Task { @MainActor in
                started = true
                _ = try await withHiddenWebViewPageActionLoader(scheduler: .notificationRead, logMessage: "旧账号排队") { _ in
                    Issue.record("切换账号后仍执行了旧账号的操作")
                }
            }
            while !started { await Task.yield() }
            HiddenWebViewPageActionScheduler.invalidatePreparedPage()
            return task
        }
        await #expect(throws: CancellationError.self) { try await queued.value }
    }

    @Test func singleAndBulkReadsShareOnlyTheirOwnPage() async throws {
        // 每次重新加载页面，计数会归零。单条和全部已读必须依次在同一页执行。
        let single = try NodeSeekNotificationMarkViewedRequest.single(ids: [7], tab: .atMe)
        let all = NodeSeekNotificationMarkViewedRequest.all(tab: .atMe)
        let html = """
        <!doctype html><body><script>
        let calls = 0;
        window.fetch = async path => {
          const expected = path === '\(single.apiPath)' ? 1 : 2;
          return new Response(JSON.stringify({success: ++calls === expected}));
        };
        </script></body>
        """
        let page = try #require(URL(string: "data:text/html;base64," + Data(html.utf8).base64EncodedString()))
        let submitter = WebViewNodeSeekNotificationMarkViewedSubmitter(timeoutInterval: 5)
        defer { HiddenWebViewPageActionScheduler.invalidatePreparedPage() }
        try await submitter.submit(single, referer: page)
        let other = try WebViewJSONPostFixture.page(path: "/other", body: #"{"success":true}"#)
        try await withHiddenWebViewPageActionLoader(logMessage: "加载其他功能页面") { loader in
            _ = try await loader.load(request: URLRequest(url: other), timeoutInterval: 5)
        }
        try await submitter.submit(all, referer: page)

        HiddenWebViewPageActionScheduler.invalidatePreparedPage()
        try await submitter.submit(single, referer: page)
    }
}
#endif
