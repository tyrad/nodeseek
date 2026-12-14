//
//  NodeSeekService.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation

struct NodeSeekService: Sendable {
    let baseURL: URL
    private let htmlClient: any HTMLClient
    private let parser: any NodeSeekParser
    private let challengeDetector: ChallengeDetector
    private let currentAccountStore: CurrentAccountStore?

    init(
        baseURL: URL = NodeSeekSite.baseURL,
        htmlClient: any HTMLClient = HiddenWebViewHTMLClient(),
        parser: (any NodeSeekParser)? = nil,
        challengeDetector: ChallengeDetector = ChallengeDetector(),
        currentAccountStore: CurrentAccountStore? = .shared
    ) {
        self.baseURL = baseURL
        self.htmlClient = htmlClient
        self.parser = parser ?? KannaNodeSeekParser(
            baseURL: baseURL,
            debugLogger: { AppLog.debug(.account, $0) }
        )
        self.challengeDetector = challengeDetector
        self.currentAccountStore = currentAccountStore
    }

    func loadPostList(
        page: Int = 1,
        category: PostListCategoryItem = .all,
        sortMode: PostListSortMode = .replyTime
    ) async throws -> NodeSeekResult<[PostSummary]> {
        let targetURL = postListURL(page: page, category: category, sortMode: sortMode)
        AppLog.info(.service, "开始抓取 NodeSeek 列表，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page): \(targetURL.absoluteString)")
        let sessionID = await currentAccountStore?.sessionID
        let response = try await htmlClient.get(targetURL)
        AppLog.info(.service, "抓取返回 category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page), status=\(response.statusCode), htmlLength=\(response.html.utf8.count), finalURL=\(response.finalURL.absoluteString)")

        switch try await parseInBackground(response: response, parse: { [parser] in try parser.parsePostList(html: $0.html) }) {
        case .challenge(let challenge):
            AppLog.warning(.service, "检测到 challenge: \(challenge.logDescription)")
            return .challenge(challenge)
        case .parsed(let posts, let account):
            await saveOpportunisticAccount(account, for: sessionID)
            AppLog.info(.service, "列表解析完成，帖子数量: \(posts.count)")
            return .value(posts)
        }
    }

    func loadSearchResults(
        query: String,
        page: Int = 1,
        category: PostListCategory = .all
    ) async throws -> NodeSeekResult<NodeSeekSearchPage> {
        let targetURL = searchURL(query: query, page: page, category: category)
        AppLog.info(.service, "开始抓取 NodeSeek 搜索，category=\(category.rawValue), page=\(page): \(targetURL.absoluteString)")
        let sessionID = await currentAccountStore?.sessionID
        let response = try await htmlClient.get(targetURL)
        AppLog.info(.service, "搜索抓取返回 category=\(category.rawValue), page=\(page), status=\(response.statusCode), htmlLength=\(response.html.utf8.count), finalURL=\(response.finalURL.absoluteString)")

        // 登录失效时站点会跳到 Google 搜索，即使返回 200 也不是站内空结果。
        if let host = response.finalURL.host?.lowercased(),
           (host == "www.google.com" || host == "google.com"), response.finalURL.path == "/search" {
            return .challenge(.loginRequired(targetURL))
        }

        let parsePage: @Sendable (HTMLResponse) throws -> NodeSeekSearchPage = { [parser] response in
            let posts = try parser.parsePostList(html: response.html)
            // 只有没帖子时才需要站点提示（搜索词太短、未找到等）
            let notice = posts.isEmpty ? NodeSeekSearchNoticeParser.notice(in: response.html) : nil
            return NodeSeekSearchPage(posts: posts, notice: notice)
        }
        switch try await parseInBackground(response: response, parse: parsePage) {
        case .challenge(let challenge):
            AppLog.warning(.service, "检测到搜索 challenge: \(challenge.logDescription)")
            return .challenge(challenge)
        case .parsed(let searchPage, let account):
            await saveOpportunisticAccount(account, for: sessionID)
            AppLog.info(.service, "搜索解析完成，帖子数量: \(searchPage.posts.count), 提示: \(searchPage.notice ?? "无")")
            return .value(searchPage)
        }
    }

    func loadAccount() async throws -> NodeSeekResult<AccountResponse> {
        let targetURL = baseURL
        AppLog.info(.service, "开始抓取 NodeSeek 账号信息: \(targetURL.absoluteString)")
        AppLog.debug(.account, "service: request \(targetURL.absoluteString)")
        let sessionID = await currentAccountStore?.sessionID
        let response = try await htmlClient.get(targetURL)
        AppLog.info(.service, "账号信息抓取返回 status=\(response.statusCode), htmlLength=\(response.html.count), finalURL=\(response.finalURL.absoluteString)")
        AppLog.debug(
            .account,
            "service: response status=\(response.statusCode) len=\(response.html.count) final=\(response.finalURL.path) userCard=\(response.html.contains("user-card")) usercardMe=\(response.html.contains("usercard-me")) tempScript=\(response.html.contains("temp-script")) capturedConfig=\(response.html.contains("nodeseek-captured-config")) memberID=\(response.html.contains("member_id"))"
        )

        if let challenge = challengeDetector.detect(response: response) {
            AppLog.warning(.service, "检测到账号信息 challenge: \(challenge.logDescription)")
            AppLog.debug(.account, "service: challenge \(challenge.logDescription)")
            return .challenge(challenge)
        }

        let account = try parser.parseAccount(html: response.html)
        if let currentAccountStore {
            if await !currentAccountStore.save(account, for: sessionID) {
                throw CancellationError()
            }
            if currentAccountStore === CurrentAccountStore.shared {
                if account.isLoggedIn {
                    await MainActor.run {
                        Task { @MainActor in
                            await AccountsModule.adoptCurrentSessionIfNeeded(account: account, requestSessionID: sessionID)
                        }
                    }
                } else if response.statusCode == 200,
                          Self.htmlIndicatesConfirmedGuestPage(response.html) {
                    await MainActor.run {
                        Task { @MainActor in
                            await AccountsModule.handleConfirmedLoggedOut(requestSessionID: sessionID)
                        }
                    }
                }
            }
        }
        AppLog.info(.service, "账号信息解析完成，loggedIn=\(account.isLoggedIn), displayName=\(account.displayName)")
        AppLog.debug(.account, "service: parsed loggedIn=\(account.isLoggedIn) name=\(account.displayName) avatar=\(account.avatarURL?.path ?? "nil") profile=\(account.profileURL?.path ?? "nil") stats=\(account.stats.joined(separator: "|"))")
        return .value(account)
    }

    func loadPostDetail(postID: String, page: Int = 1) async throws -> NodeSeekResult<PostDetail> {
        let targetURL = postDetailURL(postID: postID, page: page)
        AppLog.info(.service, "开始抓取 NodeSeek 详情，postID=\(postID), page=\(page): \(targetURL.absoluteString)")
        let sessionID = await currentAccountStore?.sessionID
        let response = try await htmlClient.get(targetURL)
        AppLog.info(.service, "详情抓取返回 postID=\(postID), page=\(page), status=\(response.statusCode), htmlLength=\(response.html.utf8.count), finalURL=\(response.finalURL.absoluteString)")

        switch try await parseInBackground(response: response, parse: { [parser] response in
            let detail = try parser.parsePostDetail(html: response.html, url: targetURL)
            // 站点对游客隐藏部分帖子时只回 404 错误页，与已删除的帖子无法区分；游客先提示登录，登录后仍 404 再显示不存在。
            let hiddenFromGuest = response.statusCode == 404 && detail.isRestricted
                && (try? parser.parseAccount(html: response.html))?.isLoggedIn != true
            return (detail: detail, hiddenFromGuest: hiddenFromGuest)
        }) {
        case .challenge(let challenge):
            AppLog.warning(.service, "检测到详情 challenge: \(challenge.logDescription)")
            return .challenge(challenge)
        case .parsed(let parsed, _) where parsed.hiddenFromGuest:
            AppLog.warning(.service, "详情对游客返回 404，按需要登录处理，postID=\(postID)")
            return .challenge(.loginRequired(response.finalURL))
        case .parsed(let parsed, let account):
            let detail = parsed.detail
            await saveOpportunisticAccount(account, for: sessionID)
            AppLog.info(.service, "详情解析完成，postID=\(detail.id), 评论数量: \(detail.comments.count)")
            return .value(detail)
        }
    }

    func postListURL(page: Int, category: PostListCategoryItem, sortMode: PostListSortMode) -> URL {
        let url = category.pathComponents(page: page).reduce(baseURL) { partialURL, pathComponent in
            partialURL.appendingPathComponent(pathComponent)
        }
        return url.appendingSortQuery(sortMode)
    }

    private func postDetailURL(postID: String, page: Int) -> URL {
        if baseURL == NodeSeekSite.baseURL {
            return NodeSeekSite.postURL(id: postID, page: page)
        }
        return baseURL.appendingPathComponent("post-\(postID)-\(max(1, page))")
    }

    private func searchURL(query: String, page: Int, category: PostListCategory) -> URL {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent("search"),
            resolvingAgainstBaseURL: true
        ) else {
            return baseURL.appendingPathComponent("search")
        }

        var queryItems = [URLQueryItem(name: "q", value: query)]
        let normalizedPage = max(1, page)
        if normalizedPage > 1 {
            queryItems.append(URLQueryItem(name: "page", value: "\(normalizedPage)"))
        }
        if let categoryValue = category.searchQueryValue {
            queryItems.append(URLQueryItem(name: "category", value: categoryValue))
        }
        components.queryItems = queryItems
        return components.url ?? baseURL.appendingPathComponent("search")
    }

    private func saveOpportunisticAccount(_ account: AccountResponse?, for sessionID: UUID?) async {
        guard let currentAccountStore, let account,
              await currentAccountStore.save(account, for: sessionID) else { return }
        AppLog.debug(.account, "service: opportunistic account save -> loggedIn=\(account.isLoggedIn) name=\(account.displayName)")
        if currentAccountStore === CurrentAccountStore.shared, account.isLoggedIn {
            await MainActor.run {
                Task { @MainActor in
                    await AccountsModule.adoptCurrentSessionIfNeeded(account: account, requestSessionID: sessionID)
                }
            }
        }
    }

    private nonisolated static func htmlIndicatesConfirmedGuestPage(_ html: String) -> Bool {
        // 仅当正常站点框架包含明确登录入口且无用户卡片时才判定为游客态，避免把维护页/异常页误判为过期。
        let hasLoginEntry = html.contains("signIn.html") || html.contains("signIn")
        let hasUserCard = html.contains("usercard-me")
        return hasLoginEntry && !hasUserCard
    }

    /// 整页 HTML 解析要十几到几十毫秒，留在主线程会让滑动中的分页加载掉帧，
    /// 所以 challenge 检测、账号解析和页面解析一起放到后台执行。
    /// 后台任务不继承调用方的取消状态，前后各检查一次，避免已取消的请求写回账号。
    private func parseInBackground<Value: Sendable>(
        response: HTMLResponse,
        parse: @escaping @Sendable (HTMLResponse) throws -> Value
    ) async throws -> BackgroundParseOutcome<Value> {
        try Task.checkCancellation()
        let parser = parser
        let challengeDetector = challengeDetector
        let parsesAccount = currentAccountStore != nil
        let outcome = try await Task.detached(priority: .userInitiated) { () throws -> BackgroundParseOutcome<Value> in
            if let challenge = challengeDetector.detect(response: response) {
                return .challenge(challenge)
            }
            let account = parsesAccount ? Self.opportunisticAccount(in: response.html, parser: parser) : nil
            return .parsed(try parse(response), account: account)
        }.value
        try Task.checkCancellation()
        return outcome
    }

    private nonisolated static func opportunisticAccount(in html: String, parser: any NodeSeekParser) -> AccountResponse? {
        guard htmlContainsCurrentAccountSignal(html) else { return nil }

        do {
            let account = try parser.parseAccount(html: html)
            return account.isLoggedIn ? account : nil
        } catch {
            AppLog.debug(.account, "service: opportunistic account parse failed \(error.localizedDescription)")
            return nil
        }
    }

    private nonisolated static func htmlContainsCurrentAccountSignal(_ html: String) -> Bool {
        html.contains("user-card")
            || html.contains(#"id="temp-script""#)
            || html.contains(#"id='temp-script'"#)
            || html.contains("nodeseek-captured-config")
    }
}

private enum BackgroundParseOutcome<Value: Sendable>: Sendable {
    case challenge(ChallengeKind)
    case parsed(Value, account: AccountResponse?)
}

private extension URL {
    func appendingSortQuery(_ sortMode: PostListSortMode) -> URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: true) else {
            return self
        }

        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "sortBy" }
        queryItems.append(URLQueryItem(name: "sortBy", value: sortMode.rawValue))
        components.queryItems = queryItems
        return components.url ?? self
    }
}
