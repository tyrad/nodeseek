//
//  NotificationMarkViewedAutomationScript.swift
//  nodeseek
//
//  Created by Codex on 2026/6/8.
//

import Foundation

enum NotificationMarkViewedAutomationScript {
    nonisolated static func decodeResult(_ result: Any?) -> [String: Any]? {
        guard let text = result as? String else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    static let source = """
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
        // 非 2xx 优先保留状态码，交给 Swift 区分登录失效、限流等明确失败。
        if (response.status >= 200 && response.status < 300 && typeof json.success !== "boolean") {
          finish({ ok: false, statusCode: response.status, reason: "invalid_response", message: detail || format || "missing boolean success", bodyLength: body.length });
          return;
        }
        const ok = response.status >= 200 && response.status < 300 && json && json.success === true;
        finish({
          ok,
          statusCode: response.status,
          response: {
            success: typeof json.success === "boolean" ? json.success : null,
            message: detail || null
          },
          reason: ok ? "submitted" : "server_error",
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
