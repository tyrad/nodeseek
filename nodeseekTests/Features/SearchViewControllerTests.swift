//
//  SearchViewControllerTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/3.
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
struct SearchViewControllerTests {
    @Test func largestTextSizeRefreshesExistingSearchControls() throws {
        let settings = AppTextSizeSettings.shared
        let original = settings.pointOffset
        defer { settings.setPointOffset(original) }
        settings.setPointOffset(0)
        let controller = SearchViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 740)
        controller.view.layoutIfNeeded()
        let field = try #require(controller.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        #expect(field.font?.pointSize == 16)
        settings.setPointOffset(AppTextSizeSettings.maximumPointOffset)
        controller.view.layoutIfNeeded()
        #expect(field.font?.pointSize == 24)
        #expect(field.bounds.height >= field.font!.lineHeight)
        let button = try #require(controller.view.firstButton(accessibilityIdentifier: "search-submit-button"))
        #expect(button.bounds.width >= 64)
        #expect(field.bounds.width > 40)
        let category = try #require(controller.view.firstButton(accessibilityIdentifier: "search-category-selector-button"))
        var categoryConfiguration = category.configuration
        categoryConfiguration?.title = "Promotions"
        category.configuration = categoryConfiguration
        var searchConfiguration = button.configuration
        searchConfiguration?.title = "Search"
        button.configuration = searchConfiguration
        controller.view.layoutIfNeeded()
        #expect(field.bounds.width >= 44)
        #expect(button.bounds.width >= button.intrinsicContentSize.width - 1)
        #expect(category.configuration?.titleLineBreakMode == .byTruncatingTail)
    }

    @Test func defaultServiceUsesHTTPFirstLoadingStrategy() throws {
        let service = SearchViewController.makeDefaultService()
        let htmlClient = try #require(Mirror(reflecting: service).descendant("htmlClient"))

        #expect(String(describing: type(of: htmlClient)).contains("WebViewFallbackHTMLClient"))
    }

    @Test func searchControlsEmbedCategoryMenuInSearchField() throws {
        let viewController = SearchViewController()
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let categoryButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-category-selector-button"))
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let searchButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-submit-button"))
        let categoryFrame = categoryButton.convert(categoryButton.bounds, to: viewController.view)
        let keywordFrame = keywordTextField.convert(keywordTextField.bounds, to: viewController.view)
        let searchFrame = searchButton.convert(searchButton.bounds, to: viewController.view)

        #expect(categoryButton.configuration?.title == NSLocalizedString("全部", tableName: "Search", comment: ""))
        #expect(categoryButton.configuration?.image != nil)
        #expect(categoryButton.menu != nil)
        #expect(categoryButton.showsMenuAsPrimaryAction == true)
        #expect(viewController.view.firstButton(title: NSLocalizedString("日常", tableName: "Search", comment: "")) == nil)
        let menuTitles = categoryButton.menu?.children.compactMap { ($0 as? UIAction)?.title } ?? []
        #expect(menuTitles.contains("DF") == false)
        #expect(menuTitles.contains(NSLocalizedString("推荐阅读", tableName: "Search", comment: "")) == false)
        #expect(abs(categoryFrame.midY - keywordFrame.midY) < 1)
        #expect(abs(searchFrame.midY - keywordFrame.midY) < 1)
        #expect(categoryFrame.maxX < keywordFrame.minX)
        #expect(keywordFrame.maxX < searchFrame.minX)
        #expect(try inputRowTop(in: viewController.view) < 160)
        #expect(abs(searchButton.bounds.width - 64) < 0.5)
        #expect(searchButton.configuration?.title == NSLocalizedString("搜索", tableName: "Search", comment: ""))
        #expect(searchButton.configuration?.image == nil)
        #expect(keywordTextField.borderStyle == .none)
    }

    @Test func recentSearchesRenderStoredTopTenAndClearButton() throws {
        let store = makeSearchHistoryStore()
        for index in 1...12 {
            store.record(query: "keyword-\(index)", category: .all)
        }
        let viewController = SearchViewController(searchHistoryStore: store)
        viewController.loadViewIfNeeded()

        _ = try #require(viewController.view.firstLabel(text: NSLocalizedString("最近搜索", tableName: "Search", comment: "")))
        _ = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-history-clear-button"))
        let historyButtons = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")

        #expect(historyButtons.count == 10)
        #expect(historyButtons.first?.configuration?.title == "keyword-12")
        #expect(historyButtons.last?.configuration?.title == "keyword-3")
    }

    @Test func recentSearchesUseWrappingTagLayout() throws {
        let store = makeSearchHistoryStore()
        ["iOS", "Swift", "美西", "美国", "Kanna"].forEach { query in
            store.record(query: query, category: .all)
        }
        let viewController = SearchViewController(searchHistoryStore: store)
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let historyButtons = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")

        #expect(historyButtons.count == 5)
        #expect(abs(historyButtons[0].frame.midY - historyButtons[1].frame.midY) < 1)
        #expect(historyButtons[0].frame.maxX < historyButtons[1].frame.minX)
    }

    @Test func searchPageUsesRememberedCategoryAsDefault() throws {
        let preferenceStore = makeSearchPreferenceStore()
        preferenceStore.rememberCategory(.tech)

        let viewController = SearchViewController(searchPreferenceStore: preferenceStore)
        viewController.loadViewIfNeeded()

        let categoryButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-category-selector-button"))
        #expect(categoryButton.configuration?.title == PostListCategory.tech.title)
    }

    @Test func searchPageFallsBackToAllForUnsupportedRememberedCategory() throws {
        let preferenceStore = makeSearchPreferenceStore()
        preferenceStore.rememberCategory(.df)

        let viewController = SearchViewController(searchPreferenceStore: preferenceStore)
        viewController.loadViewIfNeeded()

        let categoryButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-category-selector-button"))
        #expect(categoryButton.configuration?.title == PostListCategory.all.title)
    }

    @Test func clearingRecentSearchesRemovesStoredRecordsAndSection() throws {
        let store = makeSearchHistoryStore()
        store.record(query: "美西", category: .all)
        let viewController = SearchViewController(searchHistoryStore: store)
        viewController.loadViewIfNeeded()

        let clearButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-history-clear-button"))
        clearButton.sendActions(for: .touchUpInside)

        #expect(store.records().isEmpty)
        #expect(viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-").isEmpty)
    }

    @Test func submittingSearchStoresRecentSearchRecord() throws {
        let store = makeSearchHistoryStore()
        let preferenceStore = makeSearchPreferenceStore()
        let htmlClient = StaticSearchHTMLClient(html: """
        <html><body><div class="post-list"></div></body></html>
        """)
        let service = NodeSeekService(
            htmlClient: htmlClient,
            parser: EmptyPostListParser()
        )
        let viewController = SearchViewController(
            service: service,
            searchHistoryStore: store,
            searchPreferenceStore: preferenceStore
        )
        viewController.loadViewIfNeeded()
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let searchButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-submit-button"))

        keywordTextField.text = "美西"
        searchButton.sendActions(for: .touchUpInside)

        #expect(store.records().map(\.query) == ["美西"])
        #expect(store.records().first?.category == .all)
        #expect(preferenceStore.category() == .all)
    }

    @Test func submittingSearchKeepsFormPositionAndIgnoresEmptyQuery() throws {
        let store = makeSearchHistoryStore()
        let service = NodeSeekService(
            htmlClient: StaticSearchHTMLClient(html: "<html><body></body></html>"),
            parser: EmptyPostListParser()
        )
        let viewController = SearchViewController(
            service: service,
            searchHistoryStore: store,
            searchPreferenceStore: makeSearchPreferenceStore()
        )
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let searchButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-submit-button"))
        let initialTop = try inputRowTop(in: viewController.view)

        keywordTextField.text = "   "
        searchButton.sendActions(for: .touchUpInside)
        #expect(store.records().isEmpty)
        #expect(viewController.presentedViewController == nil)

        keywordTextField.text = "美西"
        searchButton.sendActions(for: .touchUpInside)
        viewController.view.layoutIfNeeded()
        #expect(abs(try inputRowTop(in: viewController.view) - initialTop) < 0.5)
    }

    @Test(arguments: [false, true])
    func postSearchOffersLoginForGuestOrExpiredSession(cachedLogin: Bool) async throws {
        let redirect = try #require(URL(string: "https://www.google.com/search?q=site%3Awww.nodeseek.com&q=surge"))
        let client = StaticSearchHTMLClient(html: "<html></html>", finalURL: redirect, expectsRequest: cachedLogin)
        let controller = SearchViewController(
            service: NodeSeekService(htmlClient: client, parser: EmptyPostListParser()),
            searchHistoryStore: makeSearchHistoryStore(),
            searchPreferenceStore: makeSearchPreferenceStore(),
            isLoggedIn: { cachedLogin }
        )
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        let field = try #require(controller.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        field.text = "surge"
        let submit = try #require(controller.view.firstButton(accessibilityIdentifier: "search-submit-button"))
        submit.sendActions(for: .touchUpInside)

        let message = try #require(controller.view.firstView(accessibilityIdentifier: "post-list-first-page-error"))
        try await waitUntil { !message.isHidden }
        #expect(controller.view.firstLabel(text: NSLocalizedString("登录后才能搜索帖子", tableName: "Search", comment: "")) != nil)
        #expect(controller.view.firstButton(accessibilityIdentifier: "post-list-first-page-retry-button")?.isHidden == true)
        let login = try #require(controller.view.firstButton(accessibilityIdentifier: "post-list-first-page-web-button"))
        #expect(!login.isHidden)
        #expect(login.configuration?.title == NSLocalizedString("去登录", tableName: "Search", comment: ""))
        login.sendActions(for: .touchUpInside)
        #expect(navigation.topViewController is LoginWebViewController)
        #expect(field.text == "surge")
    }

    @Test func emptySearchShowsSiteNoticeWithoutRetry() async throws {
        let html = """
        <html><body><div id="nsk-body-left"><div style="min-height:300px;"><div> 搜索词太短😭 </div></div><div id="nsk-body-left-block"></div></div></body></html>
        """
        let service = NodeSeekService(
            htmlClient: StaticSearchHTMLClient(html: html),
            parser: EmptyPostListParser()
        )
        let viewController = SearchViewController(
            service: service,
            searchHistoryStore: makeSearchHistoryStore(),
            searchPreferenceStore: makeSearchPreferenceStore(),
            isLoggedIn: { true }
        )
        viewController.loadViewIfNeeded()
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let messageView = try #require(viewController.view.firstView(accessibilityIdentifier: "post-list-first-page-error"))

        keywordTextField.text = "图"
        _ = viewController.textFieldShouldReturn(keywordTextField)

        try await waitUntil { !messageView.isHidden }
        #expect(viewController.view.firstLabel(text: "搜索词太短😭") != nil)
        #expect(viewController.view.firstButton(accessibilityIdentifier: "post-list-first-page-web-button")?.isHidden == true)
        #expect(viewController.view.firstButton(accessibilityIdentifier: "post-list-first-page-retry-button")?.isHidden == true)
        #expect(viewController.view.firstLabel(text: NSLocalizedString("加载失败", tableName: "Search", comment: ""))?.isHidden == true)
        #expect(viewController.presentedViewController == nil)
    }

    @Test func scopeControlSwitchesBetweenPostUserAndGoogle() throws {
        let viewController = SearchViewController(searchHistoryStore: makeSearchHistoryStore())
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()

        let scopeControl = try #require(viewController.view.firstView(accessibilityIdentifier: "search-scope-control") as? SearchScopeTabsView)
        let categoryButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-category-selector-button"))
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))

        #expect((0..<scopeControl.numberOfSegments).map { scopeControl.titleForSegment(at: $0) } == [NSLocalizedString("帖子", tableName: "Search", comment: ""), NSLocalizedString("用户", tableName: "Search", comment: ""), NSLocalizedString("谷歌", tableName: "Search", comment: "")])
        #expect(scopeControl.selectedSegmentIndex == 0)
        #expect(categoryButton.isHidden == false)

        scopeControl.selectedSegmentIndex = 1
        scopeControl.sendActions(for: .valueChanged)
        #expect(categoryButton.isHidden)
        #expect(keywordTextField.placeholder == NSLocalizedString("输入用户名", tableName: "Search", comment: ""))

        scopeControl.selectedSegmentIndex = 2
        scopeControl.sendActions(for: .valueChanged)
        #expect(categoryButton.isHidden)
        #expect(keywordTextField.placeholder == NSLocalizedString("用谷歌搜索本站", tableName: "Search", comment: ""))
    }

    @Test func userScopeSearchShowsMembersAndRecordsHistory() async throws {
        let store = makeSearchHistoryStore()
        let searcher = StubUserSearcher(result: .success([
            UserConnectionRecord(uid: 9, name: "酒神", rank: 6, coin: 18010, stardust: 1387, bio: "人生得意须尽欢", postCount: 374, commentCount: 4790, fans: 365, followed: false)
        ]))
        let viewController = SearchViewController(
            searchHistoryStore: store,
            searchPreferenceStore: makeSearchPreferenceStore(),
            userSearcher: searcher
        )
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()
        let scopeControl = try #require(viewController.view.firstView(accessibilityIdentifier: "search-scope-control") as? SearchScopeTabsView)
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let searchButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-submit-button"))
        let resultsView = try #require(viewController.view.firstView(accessibilityIdentifier: "search-user-results") as? SearchUserResultsView)

        scopeControl.selectedSegmentIndex = 1
        scopeControl.sendActions(for: .valueChanged)
        keywordTextField.text = "酒神"
        searchButton.sendActions(for: .touchUpInside)

        #expect(resultsView.isHidden == false)
        #expect(store.records() == [SearchHistoryRecord(query: "酒神", category: .all, scope: .user)])
        try await waitUntil { resultsView.state != .loading }
        #expect(searcher.keywords == ["酒神"])
        if case .loaded(let records) = resultsView.state {
            #expect(records.map(\.uid) == [9])
        } else {
            Issue.record("用户搜索结果未加载: \(resultsView.state)")
        }

        // 切回帖子 Tab 时没有帖子结果，显示历史，用户结果被隐藏但保留
        scopeControl.selectedSegmentIndex = 0
        scopeControl.sendActions(for: .valueChanged)
        #expect(resultsView.isHidden)
        #expect(viewController.view.firstView(accessibilityIdentifier: "search-history-container")?.isHidden == false)
    }

    @Test func userScopeSearchShowsRateLimitMessage() async throws {
        let searcher = StubUserSearcher(result: .failure(UserContentClientError.rejected("每隔2秒可以操作一次")))
        let viewController = SearchViewController(
            searchHistoryStore: makeSearchHistoryStore(),
            searchPreferenceStore: makeSearchPreferenceStore(),
            userSearcher: searcher,
            isLoggedIn: { true }
        )
        viewController.loadViewIfNeeded()
        let scopeControl = try #require(viewController.view.firstView(accessibilityIdentifier: "search-scope-control") as? SearchScopeTabsView)
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let resultsView = try #require(viewController.view.firstView(accessibilityIdentifier: "search-user-results") as? SearchUserResultsView)

        scopeControl.selectedSegmentIndex = 1
        scopeControl.sendActions(for: .valueChanged)
        keywordTextField.text = "tyrad"
        _ = viewController.textFieldShouldReturn(keywordTextField)

        try await waitUntil { resultsView.state != .loading }
        #expect(resultsView.state == .failed("每隔2秒可以操作一次"))
        #expect(viewController.presentedViewController == nil)
    }

    @Test func userScopeSearchAsGuestAsksToLogIn() async throws {
        let searcher = StubUserSearcher(result: .failure(UserContentClientError.httpStatus(500)))
        let viewController = SearchViewController(
            searchHistoryStore: makeSearchHistoryStore(),
            searchPreferenceStore: makeSearchPreferenceStore(),
            userSearcher: searcher,
            isLoggedIn: { false }
        )
        viewController.loadViewIfNeeded()
        let scopeControl = try #require(viewController.view.firstView(accessibilityIdentifier: "search-scope-control") as? SearchScopeTabsView)
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let resultsView = try #require(viewController.view.firstView(accessibilityIdentifier: "search-user-results") as? SearchUserResultsView)

        scopeControl.selectedSegmentIndex = 1
        scopeControl.sendActions(for: .valueChanged)
        keywordTextField.text = "Lloyd"
        _ = viewController.textFieldShouldReturn(keywordTextField)

        try await waitUntil { resultsView.state != .loading }
        #expect(resultsView.state == .failed(NSLocalizedString("登录后才能搜索用户", tableName: "Search", comment: "")))
    }

    @Test func searchPageHidesNavigationBarAndShowsBackOnlyWhenPushed() throws {
        let rootSearch = SearchViewController(searchHistoryStore: makeSearchHistoryStore())
        let tabNavigation = UINavigationController(rootViewController: rootSearch)
        let tabWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        tabWindow.rootViewController = tabNavigation
        tabWindow.makeKeyAndVisible()
        tabWindow.layoutIfNeeded()

        #expect(tabNavigation.isNavigationBarHidden)
        let rootBack = try #require(rootSearch.view.firstButton(accessibilityIdentifier: "search-back-button"))
        #expect(rootBack.isHidden)

        let home = UIViewController()
        let navigation = UINavigationController(rootViewController: home)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        let pushedSearch = SearchViewController(searchHistoryStore: makeSearchHistoryStore())
        navigation.pushViewController(pushedSearch, animated: false)
        window.layoutIfNeeded()

        #expect(navigation.isNavigationBarHidden)
        let pushedBack = try #require(pushedSearch.view.firstButton(accessibilityIdentifier: "search-back-button"))
        #expect(pushedBack.isHidden == false)
        let scopeControl = try #require(pushedSearch.view.firstView(accessibilityIdentifier: "search-scope-control"))
        // 类型选择在最上面一行，分类和输入框在第二行
        let keywordTextField = try #require(pushedSearch.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let scopeFrame = scopeControl.convert(scopeControl.bounds, to: pushedSearch.view)
        let keywordFrame = keywordTextField.convert(keywordTextField.bounds, to: pushedSearch.view)
        #expect(scopeFrame.maxY <= keywordFrame.minY)
        #expect(pushedBack.convert(pushedBack.bounds, to: pushedSearch.view).minX < scopeFrame.minX)
    }

    @Test func pushedSearchKeepsSwipeBackWithHiddenNavigationBar() throws {
        let home = UIViewController()
        let navigation = UINavigationController(rootViewController: home)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        let search = SearchViewController(searchHistoryStore: makeSearchHistoryStore())
        navigation.pushViewController(search, animated: false)
        window.layoutIfNeeded()
        search.viewDidAppear(false)

        let popGesture = try #require(navigation.interactivePopGestureRecognizer)
        let delegate = try #require(popGesture.delegate)
        #expect(navigation.isNavigationBarHidden)
        #expect(delegate === search)
        #expect(delegate.gestureRecognizerShouldBegin?(popGesture) == true)

        // 离开搜索页后交还系统原来的代理
        search.viewWillDisappear(false)
        #expect(popGesture.delegate !== search)
    }

    @Test func rootSearchDoesNotAllowSwipeBack() throws {
        let search = SearchViewController(searchHistoryStore: makeSearchHistoryStore())
        let navigation = UINavigationController(rootViewController: search)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        search.viewDidAppear(false)

        let popGesture = try #require(navigation.interactivePopGestureRecognizer)
        #expect(popGesture.delegate?.gestureRecognizerShouldBegin?(popGesture) == false)
    }

    @Test func historyStaysVisibleAsCollapsibleRowWhenResultsShown() throws {
        let store = makeSearchHistoryStore()
        ["iOS 开发", "Swift 并发", "美西 CN2", "美国原生 IP", "Kanna 解析", "甲骨文"].forEach { query in
            store.record(query: query, category: .all)
        }
        let service = NodeSeekService(
            htmlClient: StaticSearchHTMLClient(html: "<html><body></body></html>"),
            parser: EmptyPostListParser()
        )
        let viewController = SearchViewController(
            service: service,
            searchHistoryStore: store,
            searchPreferenceStore: makeSearchPreferenceStore()
        )
        viewController.loadViewIfNeeded()
        viewController.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        viewController.view.layoutIfNeeded()
        let container = try #require(viewController.view.firstView(accessibilityIdentifier: "search-history-container"))
        let expandButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-history-expand-button"))
        let collapseButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-history-collapse-button"))
        let keywordTextField = try #require(viewController.view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
        let searchButton = try #require(viewController.view.firstButton(accessibilityIdentifier: "search-submit-button"))

        keywordTextField.text = "美西"
        searchButton.sendActions(for: .touchUpInside)
        viewController.view.layoutIfNeeded()

        // 有结果时历史仍然展示，只占一行，放不下时出现展开
        #expect(container.isHidden == false)
        #expect(viewController.view.firstLabel(text: NSLocalizedString("最近搜索", tableName: "Search", comment: ""))?.superview?.isHidden == true)
        let visibleChips = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")
            .filter { !$0.isHidden }
        #expect(visibleChips.count < 7)
        #expect(Set(visibleChips.map { Int($0.frame.midY) }).count == 1)
        #expect(expandButton.isHidden == false)
        #expect(collapseButton.isHidden)
        // 正在搜的「美西」不再出现在历史里，最近一条是「甲骨文」
        let allChipTitles = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")
            .map { $0.configuration?.title }
        #expect(allChipTitles.contains("美西") == false)
        #expect(visibleChips.first?.configuration?.title == "甲骨文")
        #expect(visibleChips.first?.accessibilityLabel == "甲骨文")

        expandButton.sendActions(for: .touchUpInside)
        viewController.view.layoutIfNeeded()
        let expandedChips = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")
        #expect(expandedChips.allSatisfy { !$0.isHidden })
        #expect(Set(expandedChips.map { Int($0.frame.midY) }).count > 1)
        #expect(collapseButton.isHidden == false)
        #expect(expandButton.isHidden)

        // 新的搜索恢复为收起
        keywordTextField.text = "甲骨文"
        searchButton.sendActions(for: .touchUpInside)
        viewController.view.layoutIfNeeded()
        #expect(collapseButton.isHidden)

        // 清空输入框后回到初始状态，刚搜过的词重新出现在完整历史里
        keywordTextField.text = ""
        keywordTextField.sendActions(for: .editingChanged)
        viewController.view.layoutIfNeeded()
        let resetChips = viewController.view.allButtons(accessibilityIdentifierPrefix: "search-history-record-button-")
        #expect(resetChips.first?.configuration?.title == "甲骨文")
        #expect(resetChips.allSatisfy { !$0.isHidden })
        #expect(viewController.view.firstLabel(text: NSLocalizedString("最近搜索", tableName: "Search", comment: ""))?.superview?.isHidden == false)
        #expect(expandButton.isHidden)
    }

    @Test func googleSearchURLLimitsToNodeSeekSite() throws {
        let url = try #require(SearchViewController.googleSearchURL(query: "ns connect"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "www.google.com")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == "site:www.nodeseek.com ns connect")
    }

    @Test func historyRecordsKeepScopeAndDecodeLegacyRecordsAsPost() throws {
        let legacy = #"[{"query":"美西","category":"tech"}]"#.data(using: .utf8)!
        let suiteName = "search-history-tests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        userDefaults.set(legacy, forKey: "history")
        let store = SearchHistoryStore(userDefaults: userDefaults, storageKey: "history")

        #expect(store.records() == [SearchHistoryRecord(query: "美西", category: .tech, scope: .post)])

        store.record(query: "酒神", category: .tech, scope: .user)
        store.record(query: "ns", category: .all, scope: .google)
        store.record(query: "酒神", category: .all, scope: .post)
        #expect(store.records().map(\.query) == ["酒神", "ns", "酒神", "美西"])
        #expect(store.records().map(\.tagTitle) == [nil, NSLocalizedString("谷歌", tableName: "Search", comment: ""), NSLocalizedString("用户", tableName: "Search", comment: ""), NSLocalizedString("技术", tableName: "Search", comment: "")])
    }
}

private func makeSearchHistoryStore() -> SearchHistoryStore {
    let suiteName = "search-history-tests-\(UUID().uuidString)"
    let userDefaults = UserDefaults(suiteName: suiteName)!
    return SearchHistoryStore(userDefaults: userDefaults, storageKey: "history")
}

private func makeSearchPreferenceStore() -> SearchPreferenceStore {
    let suiteName = "search-preference-tests-\(UUID().uuidString)"
    let userDefaults = UserDefaults(suiteName: suiteName)!
    return SearchPreferenceStore(userDefaults: userDefaults, categoryStorageKey: "category")
}

private final class StubUserSearcher: UserSearchLoading, @unchecked Sendable {
    let result: Result<[UserConnectionRecord], Error>
    private(set) var keywords: [String] = []

    init(result: Result<[UserConnectionRecord], Error>) {
        self.result = result
    }

    func findMembers(keyword: String) async throws -> [UserConnectionRecord] {
        keywords.append(keyword)
        return try result.get()
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("等待条件超时")
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

private struct StaticSearchHTMLClient: HTMLClient {
    let html: String
    var finalURL: URL? = nil
    var expectsRequest = true

    func get(_ url: URL) async throws -> HTMLResponse {
        #expect(expectsRequest, "游客提交搜索时不应请求帖子")
        return HTMLResponse(
            statusCode: 200,
            headers: [:],
            finalURL: finalURL ?? url,
            html: html
        )
    }

    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        try await get(url)
    }
}

private struct EmptyPostListParser: NodeSeekParser {
    func parsePostList(html: String) throws -> [PostSummary] { [] }
    func parsePostDetail(html: String, url: URL) throws -> PostDetail {
        throw NSError(domain: "EmptyPostListParser", code: 1)
    }
    func parseCheckInState(html: String, pageURL: URL) throws -> CheckInState {
        CheckInState(isCheckedIn: false, message: "", actionURL: nil, hiddenFields: [:])
    }
    func parseAccount(html: String) throws -> AccountResponse {
        AccountResponse(displayName: "未登录", isLoggedIn: false)
    }
}

private extension UIView {
    func firstButton(accessibilityIdentifier: String) -> UIButton? {
        if let button = self as? UIButton, button.accessibilityIdentifier == accessibilityIdentifier {
            return button
        }

        for subview in subviews {
            if let matched = subview.firstButton(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }

        return nil
    }

    func firstView(accessibilityIdentifier: String) -> UIView? {
        if self.accessibilityIdentifier == accessibilityIdentifier {
            return self
        }

        for subview in subviews {
            if let matched = subview.firstView(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }

        return nil
    }

    func firstButton(title: String) -> UIButton? {
        if let button = self as? UIButton, button.title(for: .normal) == title || button.configuration?.title == title {
            return button
        }

        for subview in subviews {
            if let matched = subview.firstButton(title: title) {
                return matched
            }
        }

        return nil
    }

    func allButtons(accessibilityIdentifierPrefix prefix: String) -> [UIButton] {
        var matches: [UIButton] = []
        if let button = self as? UIButton,
           button.accessibilityIdentifier?.hasPrefix(prefix) == true {
            matches.append(button)
        }

        for subview in subviews {
            matches.append(contentsOf: subview.allButtons(accessibilityIdentifierPrefix: prefix))
        }

        return matches
    }

    func firstTextField(accessibilityIdentifier: String) -> UITextField? {
        if let textField = self as? UITextField, textField.accessibilityIdentifier == accessibilityIdentifier {
            return textField
        }

        for subview in subviews {
            if let matched = subview.firstTextField(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }

        return nil
    }

    func firstLabel(text: String) -> UILabel? {
        if let label = self as? UILabel, label.text == text {
            return label
        }

        for subview in subviews {
            if let matched = subview.firstLabel(text: text) {
                return matched
            }
        }

        return nil
    }
}

private func inputRowTop(in view: UIView) throws -> CGFloat {
    let keywordTextField = try #require(view.firstTextField(accessibilityIdentifier: "search-keyword-text-field"))
    let searchButton = try #require(view.firstButton(accessibilityIdentifier: "search-submit-button"))
    return min(
        keywordTextField.convert(keywordTextField.bounds, to: view).minY,
        searchButton.convert(searchButton.bounds, to: view).minY
    )
}
