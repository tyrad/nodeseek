//
//  NodeSeekNotificationMarkViewedSubmitter.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import Foundation
import WebKit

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
            scheduler: .notificationRead,
            logMessage: "准备通过隐藏 WebView 标记通知已读: path=\(request.apiPath), referer=\(referer.absoluteString)"
        ) { loader in
            try await WebViewJSONPost.submit(
                using: loader, pageURL: referer, apiPath: request.apiPath,
                bodyJSON: request.bodyJSON ?? "",
                timeoutInterval: timeoutInterval,
                actionName: "通知标记已读"
            )
        }

        let result = NodeSeekNotificationMarkViewedAutomationResponse(object: object)
        AppLog.info(
            .webView,
            "\(NotificationReadTrace.label) WebView 请求结束: path=\(request.apiPath), ok=\(result.ok), status=\(result.statusCode.map(String.init) ?? "nil"), reason=\(result.reason), bodyLength=\(result.bodyLength.map(String.init) ?? "nil"), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))"
        )
        guard result.ok else {
            if NodeSeekNotificationClientError.requiresLogin(status: result.statusCode, message: result.message) {
                throw NodeSeekNotificationClientError.sessionExpired
            }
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
    static func describe(_ error: Error) -> String {
        if let failure = error as? NodeSeekNotificationClientError { return failure.localizedDescription }
        let failure = error as NSError
        if (error as? URLError)?.code == .cancelled {
            let summary = NSLocalizedString("通知页加载中断，自动重试后仍未能标记已读。请稍后再试。", comment: "")
            return summary + "\nGET /notification · \(failure.domain) \(failure.code)"
        }
        let stage = UserFacingError.isCancellation(error) ? "cancelled" : "page_load"
        return make(statusCode: nil, reason: "\(stage) · \(failure.domain) \(failure.code)", serverMessage: failure.localizedDescription)
    }

    static func toast(for error: Error) -> String {
        let message = describe(error)
        guard let trace = NotificationReadTrace.id else { return message }
        return message + " [#\(trace.prefix(8))]"
    }

    static func make(statusCode: Int?, reason: String, serverMessage: String?) -> String {
        let message = NotificationErrorLogSummary.redact(serverMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let summary: String
        if message.localizedCaseInsensitiveContains("USER NOT FOUND") {
            summary = NSLocalizedString("登录状态已失效，请重新登录。", comment: "")
        } else if reason == "challenge" {
            summary = NSLocalizedString("需要网页验证，请打开通知网页后重试", comment: "")
        } else if reason == "submit_timeout" {
            summary = NSLocalizedString("提交超时，请刷新确认是否成功。", comment: "")
        } else if let statusCode, (500..<600).contains(statusCode) {
            summary = NSLocalizedString("服务器出错，请刷新确认是否已读。", comment: "")
        } else if let statusCode, let hint = UserFacingError.submissionHTTPStatusMessage(statusCode) {
            summary = NSLocalizedString(hint, comment: "")
        } else if reason == "server_error" || reason.hasPrefix("page_load") {
            // 页面没加载完时脚本还没执行，请求一定没发出，属于明确失败。
            summary = NSLocalizedString("标记已读失败，请稍后重试", comment: "")
        } else {
            summary = NSLocalizedString("操作结果未确认，请刷新查看。", comment: "")
        }
        let details = [statusCode.map { "HTTP \($0)" }, reason, message.isEmpty ? nil : message]
        return summary + "\n" + details.compactMap { $0 }.joined(separator: " · ")
    }
}

struct NodeSeekNotificationMarkViewedAutomationResponse {
    let ok: Bool
    let statusCode: Int?
    let reason: String
    let message: String?
    let bodyLength: Int?

    init(object: [String: Any]) {
        ok = object["ok"] as? Bool ?? false
        statusCode = (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int
        let rawReason = object["reason"] as? String ?? "unknown"
        bodyLength = object["bodyLength"] as? Int
        if let domain = object["errorDomain"] as? String, let code = object["errorCode"] as? Int {
            let unsupportedResult = domain == WKError.errorDomain && code == WKError.Code.javaScriptResultTypeIsUnsupported.rawValue
            let stage = unsupportedResult ? "unsupported_script_result" : rawReason
            reason = "\(stage) · \(domain) \(code)"
            message = object["errorDetail"] as? String
            return
        }
        reason = rawReason
        let responseObject = object["response"] as? [String: Any]
        message = object["message"] as? String ?? responseObject?["message"] as? String
    }
}
