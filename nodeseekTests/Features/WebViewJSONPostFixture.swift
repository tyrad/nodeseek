import Foundation
import Testing

/// 本地页面只替换 fetch，页面加载、请求脚本、WebKit 回传和业务判定都走生产代码。
enum WebViewJSONPostFixture {
    static func page(path: String, body: String, status: Int = 200) throws -> URL {
        let html = html(path: path, body: body, status: status)
        return try #require(URL(string: "data:text/html;base64," + Data(html.utf8).base64EncodedString()))
    }

    static func html(path: String, body: String, status: Int = 200) -> String {
        let encodedBody = Data(body.utf8).base64EncodedString()
        let html = """
        <!doctype html><meta charset="utf-8"><body><script>
        window.requestCount = 0;
        window.fetch = async (path, options) => {
          window.requestCount++;
          if (path !== '\(path)' || options.method !== 'POST') throw Error('unexpected request');
          const bytes = Uint8Array.from(atob('\(encodedBody)'), c => c.charCodeAt(0));
          return new Response(bytes, {status: \(status)});
        };
        </script></body>
        """
        return html
    }
}
