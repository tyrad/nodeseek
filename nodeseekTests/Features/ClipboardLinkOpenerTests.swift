import Testing
import UIKit
@testable import nodeseek

@MainActor
struct ClipboardLinkOpenerTests {
    @Test func detectsOnlyNewLinksWhenEnabled() async throws {
        let suite = "clipboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ClipboardLinkSettings(userDefaults: defaults)
        let link = ClipboardLinkOpener(settings: settings)
        settings.isEnabled = false
        var checks = 0
        var count = 7
        let disabled = await link.pendingChangeCount(changeCount: { checks += 1; return count },
                                                     containsURL: { checks += 1; return true })
        #expect(disabled == nil)
        #expect(checks == 0)
        settings.isEnabled = true
        #expect(await link.pendingChangeCount(changeCount: { count }, containsURL: { false }) == nil)
        #expect(await link.pendingChangeCount(changeCount: { count }, containsURL: { true }) == 7)
        settings.lastPromptedChangeCount = 7
        let duplicate = await link.pendingChangeCount(changeCount: { count }, containsURL: { checks += 1; return true })
        #expect(duplicate == nil)
        #expect(checks == 0)
        #expect(ClipboardLinkSettings(userDefaults: defaults).lastPromptedChangeCount == 7)
        count += 1
        #expect(await link.pendingChangeCount(changeCount: { count }, containsURL: { true }) == 8)
        let replaced = await link.pendingChangeCount(changeCount: { count }, containsURL: { count += 1; return true })
        #expect(replaced == nil)
        let cancelled = await link.pendingChangeCount(changeCount: { count }, containsURL: { settings.isEnabled = false; return true })
        #expect(cancelled == nil)
        #expect(settings.lastPromptedChangeCount == nil)
    }

    @Test(arguments: [
        // 开过键盘、没有复制：序号变化不是新内容。
        (keyboard: true, copied: false, prompted: 3, expected: 4),
        // App 内复制过，回来要提示。
        (keyboard: true, copied: true, prompted: 3, expected: 3),
        (keyboard: false, copied: true, prompted: 3, expected: 3),
        // 没开过键盘，变化可能来自网页内复制，照常提示。
        (keyboard: false, copied: false, prompted: 3, expected: 3),
        // 进入前台时的内容还没提示过，不能当作已提示。
        (keyboard: true, copied: false, prompted: 2, expected: 2)
    ])
    func onlyKeyboardNoiseIsTreatedAsAlreadyPrompted(keyboard: Bool, copied: Bool, prompted: Int, expected: Int) throws {
        let suite = "clipboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ClipboardLinkSettings(userDefaults: defaults)
        settings.lastPromptedChangeCount = prompted
        let link = ClipboardLinkOpener(settings: settings)
        link.sceneDidBecomeActive(changeCount: 3)
        if copied { NotificationCenter.default.post(name: UIPasteboard.changedNotification, object: UIPasteboard.general) }
        if keyboard { NotificationCenter.default.post(name: UIResponder.keyboardDidShowNotification, object: nil) }
        link.sceneWillResignActive(changeCount: 4)
        #expect(settings.lastPromptedChangeCount == expected)
    }

    @Test func onlyActiveTextInputCountsAsEditing() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let container = UIView()
        let field = UITextField()
        let body = UITextView()
        body.isEditable = false
        controller.view.addSubview(container)
        container.addSubview(field)
        container.addSubview(body)
        #expect(!ClipboardLinkOpener.isEditing(in: controller.view))
        #expect(field.becomeFirstResponder())
        #expect(ClipboardLinkOpener.isEditing(in: controller.view))
        #expect(body.becomeFirstResponder())
        #expect(!ClipboardLinkOpener.isEditing(in: controller.view))
    }

    @Test func recognizesNativePages() throws {
        func target(_ text: String) -> ClipboardLinkOpener.Target? { ClipboardLinkOpener.target(for: text) }
        func post(_ id: String, _ page: Int, _ floor: String?) -> ClipboardLinkOpener.Target {
            .deepLink(.post(postID: id, page: page, floor: floor, url: NodeSeekSite.postURL(id: id, page: page)))
        }
        #expect(target(" https://www.nodeseek.com/post-123-4?ref=share#52\n") == post("123", 4, "52"))
        #expect(target("http://nodeseek.com/post-123") == post("123", 1, nil))
        #expect(target("https://www.nodeseek.com/post-123-1/") == post("123", 1, nil))
        #expect(target("https://www.nodeseek.com/space/5230/") == .deepLink(.user(5230)))
        #expect(target("https://www.nodeseek.com/space/5230#/comments") == .deepLink(.user(5230)))
        #expect(target("https://www.nodeseek.com/search?q=Swift%20UI") == .deepLink(.search(query: "Swift UI", scope: .post)))
        #expect(target("https://www.nodeseek.com/member?q=abc") == .deepLink(.search(query: "abc", scope: .user)))
        let member = "https://www.nodeseek.com/member?t=abc"
        #expect(target(member) == .member(name: "abc", url: try #require(URL(string: member))))

        let notification = "https://www.nodeseek.com/notification"
        #expect(target(notification + "#/message?mode=talk&to=5230") == .notification(.directMessage(peerID: 5230, name: nil)))
        #expect(target(notification + "#/message?mode=list") == .notification(.messageList))
        #expect(target(notification + "#/atMe") == .notification(.atMeList))
        #expect(target(notification + "#/reply") == .notification(.replyList))
        #expect(target(notification) == .notification(.inbox))
    }

    @Test(arguments: [
        "https://www.nodeseek.com/categories/trade", "https://nodeseek.com/award",
        "https://nodeseek.com/space/abc", "https://nodeseek.com/space/0", "https://nodeseek.com/search",
        "https://www.nodeseek.com", "https://www.nodeseek.com/", "https://www.nodeseek.com/categories/trade/?sortBy=postTime",
        "https://www.nodeseek.com/jumping", "https://www.nodeseek.com/api-docs"
    ])
    func otherSitePagesOpenInWebView(_ text: String) throws {
        #expect(ClipboardLinkOpener.target(for: text) == .web(try #require(URL(string: text))))
    }

    @Test(arguments: [
        "https://example.com/post-123-1", "https://nodeseek.com.example.com/post-1",
        "https://nodeseek.com/jump?to=https%3A%2F%2Fexample.com", "https://nodeseek.com/api/account",
        "https://nodeseek.com/%6Aump?to=https%3A%2F%2Fexample.com",
        "file://nodeseek.com/post-123", "https://user@nodeseek.com/post-123",
        "nsconnect://user/1", "/post-123-1", "hello"
    ])
    func rejectsOtherLinks(_ text: String) {
        #expect(ClipboardLinkOpener.target(for: text) == nil)
    }

    @Test func eachLinkOpensItsOwnPage() throws {
        let suite = "clipboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let link = ClipboardLinkOpener(settings: ClipboardLinkSettings(userDefaults: defaults))
        let layout = AppNavigationLayoutSettings(userDefaults: defaults)
        layout.setLayout(.tabs)
        let app = AppRouter(layoutSettings: layout)
        let nav = try #require(app.makeRootViewController() as? UINavigationController)
        func page(for path: String) throws -> UIViewController? {
            nav.popToRootViewController(animated: false)
            link.open(try #require(ClipboardLinkOpener.target(for: "https://www.nodeseek.com" + path)), in: app)
            #expect(nav.viewControllers.count == 2)
            return nav.topViewController
        }
        #expect(try page(for: "/post-123-4#52") is PostDetailViewController)
        #expect(try page(for: "/space/5230") is UserProfileViewController)
        #expect((try page(for: "/notification#/message?mode=talk&to=5230") as? DirectMessageViewController)?.peerID == 5230)
        #expect(try page(for: "/notification#/reply") is NotificationViewController)
        #expect(try page(for: "/search?q=Swift") is SearchViewController)
        #expect((try page(for: "/award") as? NodeSeekWebViewController)?.testInitialURL.path == "/award")
    }

    @Test func plainHTTPPagesAreUpgraded() throws {
        #expect(ClipboardLinkOpener.target(for: "http://nodeseek.com/award") == .web(try #require(URL(string: "https://nodeseek.com/award"))))
        #expect(ClipboardLinkOpener.target(for: "http://nodeseek.com/member?t=abc")
                == .member(name: "abc", url: try #require(URL(string: "https://nodeseek.com/member?t=abc"))))
    }

    @Test(arguments: [
        "/jump", "/jump/", "/jump/1", "/Jump", "/%4Aump", "/./jump", "/foo/../jump", "//jump", "/%2Fjump",
        "/api", "/api/account", "/API/account", "/%41pi/account", "/a/%2e%2e/api/account", "//api/account"
    ])
    func rejectsDisguisedRedirectsAndAPI(_ path: String) {
        #expect(ClipboardLinkOpener.target(for: "https://www.nodeseek.com\(path)?to=https%3A%2F%2Fexample.com") == nil)
    }

    @Test(arguments: ["Abc", "abcd"])
    func memberLinkOpensExactNameOrWebPage(_ foundName: String) async throws {
        let suite = "clipboard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppRouter()
        let nav = try #require(app.makeRootViewController() as? UINavigationController)
        let link = ClipboardLinkOpener(settings: ClipboardLinkSettings(userDefaults: defaults),
                                       memberFinder: StubMemberFinder(name: foundName))
        link.open(.member(name: "abc", url: try #require(URL(string: "https://www.nodeseek.com/member?t=abc"))), in: app)
        for _ in 0..<100 where nav.viewControllers.count == 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(nav.viewControllers.count == 2)
        #expect((nav.topViewController is UserProfileViewController) == (foundName == "Abc"))
        #expect((nav.topViewController is NodeSeekWebViewController) == (foundName == "abcd"))
    }

    @Test(arguments: [false, true])
    func promptUsesNavigationViewWhenPageIsDetached(inTabs: Bool) throws {
        let page = UIViewController()
        let tabs = UITabBarController()
        if inTabs { tabs.viewControllers = [page] }
        let navigation = UINavigationController(rootViewController: inTabs ? tabs : page)
        navigation.loadViewIfNeeded()
        // 模拟回到前台时控制器仍被选中，但页面暂时不在导航视图里。
        page.view.removeFromSuperview()
        try #require(ClipboardLinkPrompt.visiblePageView(in: navigation) === navigation.view)

        let banner = ClipboardLinkPrompt()
        banner.show(in: navigation)
        #expect(banner.superview === navigation.view)
    }

    @Test func promptAndToastStayAboveTabBar() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let tabs = UITabBarController()
        let home = UIViewController()
        home.tabBarItem = UITabBarItem(title: "首页", image: nil, tag: 0)
        tabs.viewControllers = [home]
        let navigation = UINavigationController(rootViewController: tabs)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        #expect(ClipboardLinkPrompt.visiblePageView(in: navigation) === home.view)
        let banner = ClipboardLinkPrompt()
        banner.show(in: navigation)
        let toast = BottomToast.show("提示", style: .info, in: ClipboardLinkPrompt.visiblePageView(in: navigation))
        window.layoutIfNeeded()

        // 系统粘贴控件首次布局时可能还没有固有宽度，此时也要有可点的区域。
        let paste = try #require(banner.subviews.flatMap(\.subviews).first {
            $0.accessibilityIdentifier == "clipboard-link-paste"
        })
        #expect(paste.bounds.width >= 44)
        #expect(paste.bounds.height >= 44)

        let tabBarTop = tabs.tabBar.convert(tabs.tabBar.bounds, to: window).minY
        // 入场动画会临时改变 frame，用 center 和 bounds 计算最终位置。
        #expect(banner.center.y + banner.bounds.height / 2 <= tabBarTop - 60)
        #expect(banner.center.y > window.bounds.midY)
        #expect(toast.center.y + toast.bounds.height / 2 <= tabBarTop)
    }

    @Test func systemPasteAcceptsURLAndPlainText() async {
        let banner = ClipboardLinkPrompt()
        let text = "https://www.nodeseek.com/post-123-1#4"
        for provider in [NSItemProvider(object: text as NSString), NSItemProvider(object: NSURL(string: text)!)] {
            await confirmation { pasted in
                await withCheckedContinuation { continuation in
                    banner.onPaste = { raw in
                        #expect(raw == text)
                        pasted()
                        continuation.resume()
                    }
                    banner.paste(itemProviders: [provider])
                }
            }
        }
    }
}

private struct StubMemberFinder: UserSearchLoading {
    let name: String
    func findMembers(keyword: String) async throws -> [UserConnectionRecord] {
        [UserConnectionRecord(uid: 9, name: name, rank: nil, coin: nil, stardust: nil, bio: nil,
                              postCount: nil, commentCount: nil, fans: nil, followed: nil)]
    }
}
