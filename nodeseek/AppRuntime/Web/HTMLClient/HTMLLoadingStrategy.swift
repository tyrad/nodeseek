//
//  HTMLLoadingStrategy.swift
//  nodeseek
//

import Foundation

enum HTMLLoadingStrategy: Sendable {
    case legacyWebView
    case httpWithWebViewFallback
}

@MainActor
enum HTMLLoadingStrategyConfig {
    static var listAndDetailStrategy: HTMLLoadingStrategy = .httpWithWebViewFallback
}

@MainActor
enum HTMLLoadingStrategyFactory {
    // 列表、详情和搜索各自创建客户端，共用当前会话的冷却时间。
    private static let cloudflareCooldown = CloudflareCooldown()

    static func makeDefaultClient() -> any HTMLClient {
        makeClient(strategy: HTMLLoadingStrategyConfig.listAndDetailStrategy)
    }

    static func makeClient(strategy: HTMLLoadingStrategy) -> any HTMLClient {
        switch strategy {
        case .legacyWebView:
            AppLog.info(.service, "HTML加载策略=legacyWebView")
            return HiddenWebViewHTMLClient()
        case .httpWithWebViewFallback:
            AppLog.info(.service, "HTML加载策略=httpWithWebViewFallback")
            return WebViewFallbackHTMLClient(
                primaryClient: HTTPHTMLClient(),
                fallbackClient: HiddenWebViewHTMLClient(),
                cookieSession: NodeSeekCookieSession(),
                cooldown: cloudflareCooldown
            )
        }
    }
}

@MainActor
final class CloudflareCooldown {
    private let now: () -> Date
    private var window: (host: String, sessionID: UUID, until: Date)?

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func remainingSeconds(for url: URL, sessionID: UUID?) -> Int {
        guard let window, window.host == url.host, window.sessionID == sessionID else { return 0 }
        let remaining = window.until.timeIntervalSince(now())
        guard remaining > 0 else {
            self.window = nil
            AppLog.info(.service, "Cloudflare 冷却结束，恢复 HTTP 优先 path=\(url.path)")
            return 0
        }
        return Int(ceil(remaining))
    }

    func start(for url: URL, sessionID: UUID?, reason: String) async {
        guard let host = url.host, let sessionID, sessionID == (await CurrentAccountStore.shared.sessionID),
              remainingSeconds(for: url, sessionID: sessionID) == 0 else { return }
        let duration: TimeInterval = 4 * 60
        window = (host, sessionID, now().addingTimeInterval(duration))
        AppLog.notice(.service, "Cloudflare 冷却开始 path=\(url.path) reason=\(reason) seconds=\(Int(duration))")
    }
}

@MainActor
struct WebViewFallbackHTMLClient: HTMLClient {
    private let primaryClient: any HTMLClient
    private let fallbackClient: any HTMLClient
    private let cookieSession: NodeSeekCookieSessionManaging?
    private let challengeDetector: ChallengeDetector
    private let cooldown: CloudflareCooldown

    init(
        primaryClient: any HTMLClient,
        fallbackClient: any HTMLClient,
        cookieSession: NodeSeekCookieSessionManaging?,
        challengeDetector: ChallengeDetector? = nil,
        cooldown: CloudflareCooldown? = nil
    ) {
        self.primaryClient = primaryClient
        self.fallbackClient = fallbackClient
        self.cookieSession = cookieSession
        self.challengeDetector = challengeDetector ?? ChallengeDetector()
        self.cooldown = cooldown ?? CloudflareCooldown()
    }

    @MainActor
    func get(_ url: URL) async throws -> HTMLResponse {
        let sessionID = await CurrentAccountStore.shared.sessionID
        let remaining = cooldown.remainingSeconds(for: url, sessionID: sessionID)
        if remaining > 0 {
            AppLog.info(.service, "Cloudflare 冷却中，直接加载网页 path=\(url.path) remainingSeconds=\(remaining)")
            let response: HTMLResponse
            do {
                response = try await fallbackClient.get(url)
            } catch {
                AppLog.error(.service, "Cloudflare 冷却期间网页加载失败 path=\(url.path) error=\(error.localizedDescription)")
                throw error
            }
            log(response: response, phase: "webview-cooldown", challenge: await detectChallenge(in: response))
            return response
        }

        await prepareCookiesForHTTPLoad(reason: "primary-before-get", url: url)
        AppLog.info(.service, "HTTP优先加载开始 method=GET path=\(url.path)")
        let primaryResponse = try await primaryClient.get(url)
        let primaryChallenge = await detectChallenge(in: primaryResponse)
        log(response: primaryResponse, phase: "primary", challenge: primaryChallenge)

        guard shouldFallback(challenge: primaryChallenge) else {
            return primaryResponse
        }

        return try await fallbackAndRetryGet(
            url: url, primaryResponse: primaryResponse, primaryChallenge: primaryChallenge, sessionID: sessionID
        )
    }

    @MainActor
    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        await prepareCookiesForHTTPLoad(reason: "primary-before-post", url: url)
        AppLog.info(.service, "HTTP优先加载开始 method=POST url=\(url.absoluteString)")
        let response = try await primaryClient.post(url, formFields: formFields)
        log(response: response, phase: "primary-post", challenge: await detectChallenge(in: response))
        return response
    }

    private func fallbackAndRetryGet(
        url: URL,
        primaryResponse: HTMLResponse,
        primaryChallenge: ChallengeKind?,
        sessionID: UUID?
    ) async throws -> HTMLResponse {
        AppLog.warning(.service, "HTTP命中验证，准备 WebView fallback path=\(url.path)")

        let fallbackResponse: HTMLResponse
        do {
            fallbackResponse = try await fallbackClient.get(url)
        } catch {
            if case .cloudflare = primaryChallenge {
                await cooldown.start(for: url, sessionID: sessionID, reason: "webview-error")
            }
            AppLog.error(.service, "WebView fallback 失败，返回 HTTP 原始结果: \(error.localizedDescription)")
            return primaryResponse
        }
        let fallbackChallenge = await detectChallenge(in: fallbackResponse)
        log(response: fallbackResponse, phase: "webview-fallback", challenge: fallbackChallenge)
        await prepareCookiesForHTTPLoad(reason: "after-webview-fallback", url: url)

        // 等待隐藏网页和 Cookie 同步时，其他请求可能已经启动冷却。
        if cooldown.remainingSeconds(for: url, sessionID: sessionID) > 0 {
            AppLog.info(.service, "Cloudflare 冷却中，跳过 HTTP 重试 path=\(url.path)")
            return fallbackResponse
        }
        AppLog.info(.service, "WebView fallback 后重试 HTTP GET path=\(url.path)")
        let retryResponse: HTMLResponse
        do {
            retryResponse = try await primaryClient.get(url)
        } catch {
            if case .cloudflare = primaryChallenge {
                await cooldown.start(for: url, sessionID: sessionID, reason: "retry-error")
            }
            if fallbackChallenge == nil {
                AppLog.error(.service, "WebView fallback 后 HTTP 重试失败，返回 WebView 结果: \(error.localizedDescription)")
                return fallbackResponse
            }
            AppLog.error(.service, "WebView fallback 后 HTTP 重试失败，返回 HTTP 原始结果: \(error.localizedDescription)")
            return primaryResponse
        }
        let retryChallenge = await detectChallenge(in: retryResponse)
        log(response: retryResponse, phase: "retry", challenge: retryChallenge)
        guard shouldFallback(challenge: retryChallenge) else { return retryResponse }
        if case .cloudflare = retryChallenge {
            await cooldown.start(for: url, sessionID: sessionID, reason: "retry-cloudflare")
        } else if case .cloudflare = primaryChallenge {
            await cooldown.start(for: url, sessionID: sessionID, reason: "retry-blocked")
        }

        // HTTP 收到验证页不会抛错。重试仍被拦时，保留网页已经加载的正文。
        guard fallbackChallenge == nil, await hasUsableContent(fallbackResponse, for: url) else {
            AppLog.warning(.service, "HTTP 重试仍被拦截，网页不可用，返回验证结果 path=\(url.path)")
            return retryResponse
        }
        AppLog.info(.service, "HTTP 重试仍被拦截，使用 WebView 结果 path=\(url.path)")
        return fallbackResponse
    }

    private func hasUsableContent(_ response: HTMLResponse, for url: URL) async -> Bool {
        guard (200..<300).contains(response.statusCode),
              HiddenWebViewLoader.isSameAutomationPage(response.finalURL, url) else {
            return false
        }
        return await Task.detached(priority: .userInitiated) {
            ChallengeDetector.containsUsableNodeSeekHTML(response.html)
                || response.html.contains("class=\"post-item\"")
        }.value
    }

    private func shouldFallback(challenge: ChallengeKind?) -> Bool {
        guard let challenge else {
            return false
        }

        switch challenge {
        case .cloudflare, .blocked:
            return true
        case .loginRequired, .unsupported:
            AppLog.info(.service, "HTTP命中非 fallback 验证，保持原结果: \(challenge.logDescription)")
            return false
        }
    }

    private func prepareCookiesForHTTPLoad(reason: String, url: URL) async {
        guard let cookieSession else { return }
        AppLog.info(.service, "准备 HTTP Cookie reason=\(reason) path=\(url.path)")
        await cookieSession.prepareHTTPLoad()
    }

    /// 检测要在整页 HTML 上做字符串查找，耗时几十毫秒；放在主线程会让滑动中的分页掉帧。
    private func detectChallenge(in response: HTMLResponse) async -> ChallengeKind? {
        let challengeDetector = challengeDetector
        return await Task.detached(priority: .userInitiated) {
            challengeDetector.detect(response: response)
        }.value
    }

    private func log(response: HTMLResponse, phase: String, challenge: ChallengeKind?) {
        let summary = "HTML加载结果 phase=\(phase) status=\(response.statusCode) htmlLength=\(response.html.utf8.count) path=\(response.finalURL.path)"
        guard let challenge else {
            AppLog.info(.service, "\(summary) challenge=none")
            return
        }
        let signal: String
        switch challenge {
        case .cloudflare:
            let header = response.headers.first { $0.key.lowercased() == "cf-mitigated" }?.value
            signal = header?.lowercased() == "challenge" ? "cloudflare source=cf-mitigated" : "cloudflare source=html"
        case .blocked:
            signal = "blocked source=status"
        case .loginRequired:
            signal = "loginRequired"
        case .unsupported:
            signal = "unsupported"
        }
        let ray = response.headers.first { $0.key.lowercased() == "cf-ray" }?.value ?? "none"
        let hasClearance = HTTPCookieStorage.shared.cookies(for: response.finalURL)?.contains { $0.name == "cf_clearance" } ?? false
        AppLog.warning(.service, "\(summary) challenge=\(signal) cfRay=\(ray) httpStoreHasClearance=\(hasClearance)")
    }
}
