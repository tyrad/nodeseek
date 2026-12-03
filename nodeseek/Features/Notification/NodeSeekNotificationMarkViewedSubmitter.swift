//
//  NodeSeekNotificationMarkViewedSubmitter.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import Foundation

nonisolated protocol NodeSeekNotificationMarkViewedSubmitting {
    func submit(_ request: NodeSeekNotificationMarkViewedRequest, referer: URL) async throws
}

@MainActor
struct WebViewNodeSeekNotificationMarkViewedSubmitter: NodeSeekNotificationMarkViewedSubmitting {
    private let timeoutInterval: TimeInterval

    init(timeoutInterval: TimeInterval = 20) {
        self.timeoutInterval = timeoutInterval
    }

    @MainActor
    func submit(_ request: NodeSeekNotificationMarkViewedRequest, referer: URL) async throws {
        let startedAt = Date()
        AppLog.info(.webView, "\(NotificationReadTrace.label) WebView 请求开始: path=\(request.apiPath), hasBody=\(request.bodyJSON != nil), referer=\(referer.absoluteString)")
        let object = try await withHiddenWebViewPageActionLoader(
            logMessage: "准备通过隐藏 WebView 标记通知已读: path=\(request.apiPath), referer=\(referer.absoluteString)"
        ) { loader in
            try await loader.runPageAutomationScript(
                pageURL: referer,
                source: NotificationMarkViewedAutomationScript.source,
                arguments: [
                    "apiPath": request.apiPath,
                    "bodyJSON": request.bodyJSON ?? ""
                ],
                timeoutInterval: timeoutInterval,
                actionName: "通知标记已读"
            )
        }

        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)
        AppLog.info(
            .webView,
            "\(NotificationReadTrace.label) WebView 请求结束: path=\(request.apiPath), ok=\(result.ok), status=\(result.statusCode.map(String.init) ?? "nil"), reason=\(result.reason), message=\(result.message ?? "nil"), bodyLength=\(result.body?.count ?? 0), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))"
        )
        guard result.ok else {
            throw NodeSeekNotificationClientError.unsuccessfulResponse(
                NotificationMarkViewedFailureMessage.make(
                    statusCode: result.statusCode,
                    reason: result.reason,
                    serverMessage: result.message
                )
            )
        }
    }
}

/// 已读失败的提示文案。服务端原因直接写进提示，方便用户截图反馈时带上失败原因。
nonisolated enum NotificationMarkViewedFailureMessage {
    static func make(statusCode: Int?, reason: String, serverMessage: String?) -> String {
        let message = serverMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // 未登录时服务端返回 500 + USER NOT FOUND，不能当作结果未确认。
        if message.localizedCaseInsensitiveContains("USER NOT FOUND") {
            return NSLocalizedString("登录状态已失效，请重新登录。", comment: "")
        }
        if let statusCode,
           !(200..<300).contains(statusCode),
           let statusMessage = UserFacingError.submissionHTTPStatusMessage(statusCode) {
            return statusMessage
        }
        switch reason {
        case "submit_timeout": return NSLocalizedString("提交超时，请刷新确认是否成功。", comment: "")
        case "invalid_response", "network_error": return NSLocalizedString("操作结果未确认，请刷新查看。", comment: "")
        case "challenge": return NSLocalizedString("需要网页验证，请打开通知网页后重试", comment: "")
        default:
            guard !message.isEmpty else { return NSLocalizedString("标记已读失败，请稍后重试", comment: "") }
            return String.localizedStringWithFormat(NSLocalizedString("标记已读失败：%@", comment: "服务端返回的失败原因"), message)
        }
    }
}

private struct NodeSeekNotificationMarkViewedAutomationResponse {
    let ok: Bool
    let statusCode: Int?
    let reason: String
    let message: String?
    let body: String?

    init(object: [String: Any]) {
        ok = object["ok"] as? Bool ?? false
        statusCode = (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int
        reason = object["reason"] as? String ?? "unknown"
        body = object["body"] as? String
        let responseObject = object["response"] as? [String: Any]
        message = responseObject?["message"] as? String ?? object["message"] as? String
    }
}
