//
//  WebViewJSONPost.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import Foundation

enum WebViewJSONPost {
    @MainActor
    static func submit(
        using loader: HiddenWebViewLoader, pageURL: URL, apiPath: String,
        bodyJSON: String, timeoutInterval: TimeInterval, actionName: String
    ) async throws -> [String: Any] {
        try await loader.runPageAutomationScript(
            pageURL: pageURL, source: source,
            arguments: ["apiPath": apiPath, "bodyJSON": bodyJSON],
            timeoutInterval: timeoutInterval, actionName: actionName, decodeResult: decodeResult
        )
    }

    nonisolated static func decodeResult(_ result: Any?) -> [String: Any]? {
        guard let text = result as? String else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static let source = """
    return await new Promise(async (resolve) => {
      let resolved = false;
      let timer = null;

      const finish = (payload) => {
        if (resolved) return;
        resolved = true;
        if (timer) window.clearTimeout(timer);
        // WebKit 只需传回字符串，嵌套字段由 Swift 的 JSON 解析器读取。
        resolve(JSON.stringify(payload));
      };

      const parseJSON = (body) => {
        try {
          const value = JSON.parse(body);
          return value && typeof value === "object" && !Array.isArray(value) ? value : {};
        } catch (_) {
          return {};
        }
      };

      try {
        timer = window.setTimeout(() => {
          finish({ ok: false, reason: "submit_timeout" });
        }, timeoutMs);

        const options = {
          method: "POST",
          credentials: "include",
          headers: {
            "Accept": "application/json",
            "Content-Type": "application/json"
          }
        };
        if (typeof bodyJSON === "string" && bodyJSON.length > 0) {
          options.body = bodyJSON;
        }

        const response = await window.fetch(apiPath, options);
        const body = await response.text();
        const json = parseJSON(body);
        const isErrorField = value => (typeof value === "string" && value.trim()) || typeof value === "number";
        const code = [json.errorCode, json.code].find(isErrorField);
        const message = [json.message, json.msg, json.error].find(isErrorField);
        const detail = [code, message].filter(isErrorField).join(" · ").slice(0, 1024);
        const mediaType = response.headers?.get("Content-Type")?.split(";")[0];
        const format = body.trim() === "" ? "empty body" : mediaType;
        const httpOK = response.status >= 200 && response.status < 300;
        const hasBooleanSuccess = typeof json.success === "boolean";
        const invalid = httpOK && !hasBooleanSuccess;
        const ok = httpOK && json.success === true;
        // 部分接口只返回动作名。保留原始消息给调用方核对，错误详情只用于展示。
        const serverMessage = [json.message, json.msg].find(value => typeof value === "string" && value.trim());
        finish({
          ok,
          statusCode: response.status,
          response: {
            success: json.success === undefined ? null : json.success === true,
            message: serverMessage?.slice(0, 1024) || null,
            error: isErrorField(json.error) ? String(json.error).slice(0, 1024) : null
          },
          message: detail || (invalid ? format || "missing boolean success" : null),
          reason: ok ? "submitted" : invalid ? "invalid_response" : "server_error",
          bodyLength: body.length
        });
      } catch (error) {
        finish({
          ok: false,
          reason: "network_error",
          message: String(error)
        });
      }
    });
    """
}
