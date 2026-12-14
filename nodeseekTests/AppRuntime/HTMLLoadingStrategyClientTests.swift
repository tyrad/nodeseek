//
//  HTMLLoadingStrategyClientTests.swift
//  nodeseekTests
//

import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
struct HTMLLoadingStrategyClientTests {
    @Test func factoryUsesConfiguredLegacyWebViewStrategy() {
        HTMLLoadingStrategyConfig.listAndDetailStrategy = .legacyWebView
        defer {
            HTMLLoadingStrategyConfig.listAndDetailStrategy = .httpWithWebViewFallback
        }

        let client = HTMLLoadingStrategyFactory.makeDefaultClient()

        #expect(client is HiddenWebViewHTMLClient)
    }

    @Test func httpWithFallbackReturnsPrimaryResponseWhenHTTPIsUsable() async throws {
        let url = URL(string: "https://www.nodeseek.com/page-1")!
        let events = StrategyEventRecorder()
        let primary = QueueHTMLClient(
            responses: [
                HTMLResponse(
                    statusCode: 200,
                    headers: [:],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "post-list-basic")
                )
            ],
            label: "primary",
            events: events
        )
        let fallback = QueueHTMLClient(
            responses: [
                HTMLResponse(statusCode: 200, headers: [:], finalURL: url, html: "")
            ],
            label: "fallback",
            events: events
        )
        let client = WebViewFallbackHTMLClient(
            primaryClient: primary,
            fallbackClient: fallback,
            cookieSession: StrategySpyCookieSession(events: events)
        )

        let response = try await client.get(url)

        #expect(response.statusCode == 200)
        #expect(response.html.contains("测试帖子"))
        #expect(await events.recordedEvents() == ["prepare-http", "primary.get"])
    }

    @Test func httpWithFallbackUsesWebViewAndRetriesHTTPOnceWhenHTTPHitsCloudflare() async throws {
        let url = URL(string: "https://www.nodeseek.com/page-1")!
        let events = StrategyEventRecorder()
        let primary = QueueHTMLClient(
            responses: [
                HTMLResponse(
                    statusCode: 403,
                    headers: ["cf-mitigated": "challenge"],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "cloudflare-challenge")
                ),
                HTMLResponse(
                    statusCode: 200,
                    headers: [:],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "post-list-basic")
                )
            ],
            label: "primary",
            events: events
        )
        let fallback = QueueHTMLClient(
            responses: [
                HTMLResponse(
                    statusCode: 200,
                    headers: [:],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "post-list-basic")
                )
            ],
            label: "fallback",
            events: events
        )
        let client = WebViewFallbackHTMLClient(
            primaryClient: primary,
            fallbackClient: fallback,
            cookieSession: StrategySpyCookieSession(events: events)
        )

        let response = try await client.get(url)

        #expect(response.statusCode == 200)
        #expect(await events.recordedEvents() == [
            "prepare-http",
            "primary.get",
            "fallback.get",
            "prepare-http",
            "primary.get"
        ])
    }

    @Test func persistentCloudflareSharesFourMinuteCooldownAcrossPages() async throws {
        let listURL = NodeSeekSite.defaultPostListURL
        let detailURL = NodeSeekSite.postURL(id: "703863", page: 1)
        let list = HTMLResponse(
            statusCode: 200, headers: [:], finalURL: listURL,
            html: try FixtureLoader.html(named: "page-1")
        )
        let detail = HTMLResponse(
            statusCode: 200, headers: [:], finalURL: detailURL,
            html: try FixtureLoader.html(named: "post-703863-1")
        )
        var now = Date(timeIntervalSince1970: 1_000)
        let cooldown = CloudflareCooldown(now: { now })
        let listClient = try makeChallengedClient(webPage: list, cooldown: cooldown)
        _ = try await listClient.get(listURL)

        let events = StrategyEventRecorder()
        let detailClient = WebViewFallbackHTMLClient(
            primaryClient: QueueHTMLClient(responses: [detail], label: "primary", events: events),
            fallbackClient: QueueHTMLClient(responses: [detail, detail], label: "fallback", events: events),
            cookieSession: StrategySpyCookieSession(events: events),
            cooldown: cooldown
        )
        _ = try await detailClient.get(detailURL)
        now.addTimeInterval(239)
        _ = try await detailClient.get(detailURL)
        #expect(await events.recordedEvents() == ["fallback.get", "fallback.get"])

        now.addTimeInterval(1)
        _ = try await detailClient.get(detailURL)
        #expect(await events.recordedEvents() == ["fallback.get", "fallback.get", "prepare-http", "primary.get"])
    }

    @Test func successfulRetryAndPlainServiceErrorsKeepHTTPFirst() async throws {
        let url = NodeSeekSite.defaultPostListURL
        let challenge = HTMLResponse(statusCode: 403, headers: ["CF-Mitigated": "challenge"], finalURL: url, html: "")
        let unavailable = HTMLResponse(statusCode: 503, headers: [:], finalURL: url, html: "Service Unavailable")
        let page = HTMLResponse(statusCode: 200, headers: [:], finalURL: url, html: try FixtureLoader.html(named: "page-1"))
        for responses in [[challenge, page], [unavailable, unavailable]] {
            let events = StrategyEventRecorder()
            let client = WebViewFallbackHTMLClient(
                primaryClient: QueueHTMLClient(responses: responses + [page], label: "primary", events: events),
                fallbackClient: QueueHTMLClient(responses: [page], label: "fallback", events: events),
                cookieSession: nil
            )
            _ = try await client.get(url)
            _ = try await client.get(url)
            #expect(await events.recordedEvents() == ["primary.get", "fallback.get", "primary.get", "primary.get"])
        }
    }

    @Test(arguments: ["post-list-basic", "page-1"])
    func loadsPostsFromWebViewWhenHTTPRetryHitsCloudflare(_ fixture: String) async throws {
        let url = NodeSeekSite.defaultPostListURL
        let webPage = HTMLResponse(
            statusCode: 200, headers: [:], finalURL: url,
            html: try FixtureLoader.html(named: fixture)
        )
        let client = try makeChallengedClient(webPage: webPage)
        let service = NodeSeekService(htmlClient: client, currentAccountStore: nil)

        guard case .value(let posts) = try await service.loadPostList() else {
            Issue.record("HTTP 重试仍需验证时应解析网页中的帖子")
            return
        }
        #expect(!posts.isEmpty)
        if fixture == "post-list-basic" {
            #expect(posts.first?.id == "123")
        }
    }

    @Test func preservesChallengeWhenWebViewHasNoUsablePage() async throws {
        let url = NodeSeekSite.defaultPostListURL
        let list = try FixtureLoader.html(named: "page-1")
        let challenge = try FixtureLoader.html(named: "cloudflare-challenge")
        for webPage in [
            HTMLResponse(statusCode: 200, headers: [:], finalURL: url, html: "<html></html>"),
            HTMLResponse(statusCode: 200, headers: [:], finalURL: url, html: challenge),
            HTMLResponse(statusCode: 500, headers: [:], finalURL: url, html: list),
            HTMLResponse(statusCode: 200, headers: [:], finalURL: NodeSeekSite.loginURL, html: list)
        ] {
            let client = try makeChallengedClient(webPage: webPage)
            let result = try await client.get(url)
            #expect(ChallengeDetector().detect(response: result) == .cloudflare(url))
            #expect(result.statusCode == 403)
        }
    }

    @Test func usesDetailPageOnlyWhenRetryIsStillBlocked() async throws {
        let url = NodeSeekSite.postURL(id: "703863", page: 1)
        let webPage = HTMLResponse(
            statusCode: 200, headers: [:], finalURL: url,
            html: try FixtureLoader.html(named: "post-703863-1")
        )
        let blocked = HTMLResponse(statusCode: 403, headers: [:], finalURL: url, html: "Forbidden")
        let blockedClient = try makeChallengedClient(webPage: webPage, retry: blocked)
        let detail = try await blockedClient.get(url)
        #expect(detail.html == webPage.html)

        let login = HTMLResponse(
            statusCode: 404, headers: [:], finalURL: url,
            html: try FixtureLoader.html(named: "post-login-required")
        )
        let client = try makeChallengedClient(webPage: webPage, retry: login)
        let result = try await client.get(url)
        #expect(ChallengeDetector().detect(response: result) == .loginRequired(url))
    }

    private func makeChallengedClient(
        webPage: HTMLResponse,
        retry: HTMLResponse? = nil,
        cooldown: CloudflareCooldown? = nil
    ) throws -> WebViewFallbackHTMLClient {
        let events = StrategyEventRecorder()
        let challenge = HTMLResponse(
            statusCode: 403, headers: ["cf-mitigated": "challenge"],
            finalURL: retry?.finalURL ?? NodeSeekSite.defaultPostListURL,
            html: try FixtureLoader.html(named: "cloudflare-challenge")
        )
        return WebViewFallbackHTMLClient(
            primaryClient: QueueHTMLClient(responses: [challenge, retry ?? challenge], label: "primary", events: events),
            fallbackClient: QueueHTMLClient(responses: [webPage], label: "fallback", events: events),
            cookieSession: StrategySpyCookieSession(events: events),
            cooldown: cooldown
        )
    }

    @Test func httpWithFallbackDoesNotUseWebViewForLoginRequired() async throws {
        let url = URL(string: "https://www.nodeseek.com/post-704286-1")!
        let events = StrategyEventRecorder()
        let primary = QueueHTMLClient(
            responses: [
                HTMLResponse(
                    statusCode: 404,
                    headers: [:],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "post-login-required")
                )
            ],
            label: "primary",
            events: events
        )
        let fallback = QueueHTMLClient(
            responses: [
                HTMLResponse(statusCode: 200, headers: [:], finalURL: url, html: "")
            ],
            label: "fallback",
            events: events
        )
        let client = WebViewFallbackHTMLClient(
            primaryClient: primary,
            fallbackClient: fallback,
            cookieSession: StrategySpyCookieSession(events: events)
        )

        let response = try await client.get(url)

        #expect(ChallengeDetector().detect(response: response) == .loginRequired(url))
        #expect(await events.recordedEvents() == ["prepare-http", "primary.get"])
    }

    @Test func httpWithFallbackReturnsOriginalChallengeWhenWebViewFallbackThrows() async throws {
        let url = URL(string: "https://www.nodeseek.com/page-1")!
        let events = StrategyEventRecorder()
        let originalChallenge = HTMLResponse(
            statusCode: 403,
            headers: ["cf-mitigated": "challenge"],
            finalURL: url,
            html: try FixtureLoader.html(named: "cloudflare-challenge")
        )
        let primary = QueueHTMLClient(
            responses: [originalChallenge],
            label: "primary",
            events: events
        )
        let fallback = ThrowingHTMLClient(label: "fallback", events: events)
        let client = WebViewFallbackHTMLClient(
            primaryClient: primary,
            fallbackClient: fallback,
            cookieSession: StrategySpyCookieSession(events: events)
        )

        let response = try await client.get(url)

        #expect(response.statusCode == 403)
        #expect(ChallengeDetector().detect(response: response) == .cloudflare(url))
        #expect(await events.recordedEvents() == ["prepare-http", "primary.get", "fallback.get"])
    }

    @Test func httpWithFallbackReturnsWebViewResponseWhenRetryThrowsAfterUsableFallback() async throws {
        let url = URL(string: "https://www.nodeseek.com/page-1")!
        let events = StrategyEventRecorder()
        let primary = ChallengeThenThrowingHTMLClient(url: url, events: events)
        let fallback = QueueHTMLClient(
            responses: [
                HTMLResponse(
                    statusCode: 200,
                    headers: [:],
                    finalURL: url,
                    html: try FixtureLoader.html(named: "page-1")
                )
            ],
            label: "fallback",
            events: events
        )
        let client = WebViewFallbackHTMLClient(
            primaryClient: primary,
            fallbackClient: fallback,
            cookieSession: StrategySpyCookieSession(events: events)
        )

        let response = try await client.get(url)

        #expect(response.statusCode == 200)
        #expect(ChallengeDetector().detect(response: response) == nil)
        #expect(await events.recordedEvents() == [
            "prepare-http",
            "primary.get",
            "fallback.get",
            "prepare-http",
            "primary.get"
        ])
    }
}

private actor StrategyEventRecorder {
    private var events: [String] = []

    func record(_ event: String) {
        events.append(event)
    }

    func recordedEvents() -> [String] {
        events
    }
}

@MainActor
private final class StrategySpyCookieSession: NodeSeekCookieSessionManaging {
    private let events: StrategyEventRecorder

    init(events: StrategyEventRecorder) {
        self.events = events
    }

    func prepareWebViewLoad(userInterfaceStyle: UIUserInterfaceStyle?) async {}

    func captureWebViewSession() async {}

    func prepareHTTPLoad() async {
        await events.record("prepare-http")
    }

    func prepareMediaRequest() async {}

    func clearLoginSession() async {}
}

private actor QueueHTMLClient: HTMLClient {
    private var responses: [HTMLResponse]
    private let label: String
    private let events: StrategyEventRecorder

    init(responses: [HTMLResponse], label: String, events: StrategyEventRecorder) {
        self.responses = responses
        self.label = label
        self.events = events
    }

    func get(_ url: URL) async throws -> HTMLResponse {
        await events.record("\(label).get")
        return responses.isEmpty
            ? HTMLResponse(statusCode: 500, headers: [:], finalURL: url, html: "")
            : responses.removeFirst()
    }

    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        await events.record("\(label).post")
        return responses.isEmpty
            ? HTMLResponse(statusCode: 500, headers: [:], finalURL: url, html: "")
            : responses.removeFirst()
    }
}

private enum StrategyTestError: Error {
    case failed
}

private actor ThrowingHTMLClient: HTMLClient {
    private let label: String
    private let events: StrategyEventRecorder

    init(label: String, events: StrategyEventRecorder) {
        self.label = label
        self.events = events
    }

    func get(_ url: URL) async throws -> HTMLResponse {
        await events.record("\(label).get")
        throw StrategyTestError.failed
    }

    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        await events.record("\(label).post")
        throw StrategyTestError.failed
    }
}

private actor ChallengeThenThrowingHTMLClient: HTMLClient {
    private let url: URL
    private let events: StrategyEventRecorder
    private var callCount = 0

    init(url: URL, events: StrategyEventRecorder) {
        self.url = url
        self.events = events
    }

    func get(_ url: URL) async throws -> HTMLResponse {
        await events.record("primary.get")
        callCount += 1
        if callCount == 1 {
            return HTMLResponse(
                statusCode: 403,
                headers: ["cf-mitigated": "challenge"],
                finalURL: self.url,
                html: try FixtureLoader.html(named: "cloudflare-challenge")
            )
        }
        throw StrategyTestError.failed
    }

    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        await events.record("primary.post")
        throw StrategyTestError.failed
    }
}
