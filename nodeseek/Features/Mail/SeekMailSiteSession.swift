import WebKit

/// 使用 App 内 seek.li 自己的登录会话。令牌和 CSRF cookie 始终留在同源页面内。
@MainActor
final class SeekMailSiteSession {
    static let shared = SeekMailSiteSession()
    typealias Record = [String: Any]
    private var browser: WKWebView?
    private let origin = URL(string: "https://seek.li/")!

    func reset() {
        browser?.stopLoading()
        browser = nil
    }

    func request(_ path: String, method: String = "GET", query: [String: String] = [:],
                 body: Record = [:], attachment: Bool = false, upload: Bool = false) async throws -> Any {
        let web: WKWebView
        if let browser { web = browser }
        else {
            web = WKWebView()
            browser = web
            web.load(URLRequest(url: origin, timeoutInterval: 20))
        }
        let deadline = Date().addingTimeInterval(22)
        while web.isLoading && Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        try Task.checkCancellation()
        guard web.url?.host == origin.host, web.url?.scheme == "https", !web.isLoading else {
            reset()
            throw Failure(message: SeekMailL10n.text("请登录 SeekMail 后重试"), needsLogin: true)
        }
        let script = """
        if (location.origin !== 'https://seek.li' || document.querySelector('#slg-box'))
            return {status:468};
        const url = new URL('/api/' + path, location.origin);
        for (const [key,value] of Object.entries(query)) url.searchParams.set(key,value);
        const headers = {'Accept':'application/json'};
        const token = localStorage.getItem('token');
        if (token) headers.Authorization = 'Bearer ' + token;
        function applyCSRF() {
            const csrf = document.cookie.match(/(?:^|;\\s*)csrf_token=([^;]+)/);
            if (csrf) headers['X-CSRF-Token'] = decodeURIComponent(csrf[1]);
        }
        const timeout = new AbortController(), timer = setTimeout(() => timeout.abort(), 30000);
        const options = {method, headers, credentials:'same-origin', redirect:'error', signal: timeout.signal};
        if (method !== 'GET') {
            applyCSRF();
            if (upload) {
                const bytes = Uint8Array.from(atob(body.data), c=>c.charCodeAt(0));
                options.body = new FormData();
                options.body.append('file',new Blob([bytes]),body.filename);
            } else {
                headers['Content-Type']='application/json';
                options.body=JSON.stringify(body);
            }
        }
        try {
            let response=await fetch(url,options);
            // 网站在明确拒绝 CSRF 的情况下取新 cookie。其他写失败交给用户核对。
            if (method !== 'GET' && response.status===403) {
                const problem=await response.clone().json().catch(()=>({}));
                if (['缺少 CSRF cookie，请重新登录','缺少 CSRF 请求头','CSRF token 不匹配'].includes(problem.error)) {
                    const refresh=await fetch('/api/auth/csrf',{credentials:'same-origin',redirect:'error',signal:timeout.signal});
                    if (refresh.ok) { applyCSRF(); response=await fetch(url,options); }
                }
            }
            if (attachment && response.ok) {
                const blob=await response.blob();
                const encoded=await new Promise((resolve,reject)=>{
                    const reader=new FileReader();
                    reader.onload=()=>resolve(reader.result.split(',')[1]);
                    reader.onerror=()=>reject(reader.error);
                    reader.readAsDataURL(blob);
                });
                return {status:response.status,value:encoded};
            }
            if (path==='auth/logout' && response.ok) {
                localStorage.removeItem('token');
                return {status:response.status,value:{}};
            }
            if (response.status===204) return {status:204,value:{}};
            if (!response.headers.get('content-type')?.includes('json')) return {status:response.status};
            return {status:response.status, value:await response.json()};
        } finally { clearTimeout(timer); }
        """
        let result = try await web.callAsyncJavaScript(script, arguments: [
            "path": path, "method": method, "query": query, "body": body, "attachment": attachment, "upload": upload
        ], in: nil, contentWorld: .defaultClient) as? Record
        guard let status = result?["status"] as? Int else { throw URLError(.badServerResponse) }
        let value = result?["value"]
        guard (200..<300).contains(status), let value else {
            let record = value as? Record
            let detail = record?["error"] as? String ?? record?["message"] as? String
            if status == 401 || status == 468 { reset() }
            let fallback = status == 401 || status == 468 ? SeekMailL10n.text("请登录 SeekMail 后重试") :
                HTTPURLResponse.localizedString(forStatusCode: status)
            if record?["code"] as? String == "mailbox_cooldown", let days = record?["daysLeft"] as? Int {
                throw Failure(message: SeekMailL10n.format("已达到创建上限，约 %@ 天后可再试。", String(days)))
            }
            throw Failure(message: detail ?? fallback, needsLogin: status == 401 || status == 468)
        }
        return value
    }

    struct Failure: LocalizedError {
        let message: String
        /// 会话缺失或过期，界面应引导登录而不是重试。
        var needsLogin = false
        var errorDescription: String? { message }
    }

    static func records(_ value: Any, key: String? = nil) throws -> [Record] {
        if value is NSNull { return [] }
        if let rows = value as? [Record] { return rows }
        if let key, (value as? Record)?[key] is NSNull { return [] }
        if let key, let rows = (value as? Record)?[key] as? [Record] { return rows }
        throw URLError(.cannotParseResponse)
    }
}

extension Dictionary where Key == String, Value == Any {
    var mailID: Int64? { (self["id"] as? NSNumber)?.int64Value }
    func mailText(_ key: String) -> String { self[key] as? String ?? "" }
}
