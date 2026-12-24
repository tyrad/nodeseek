import UIKit

@MainActor
final class ClipboardLinkOpener {
    enum Target: Equatable {
        case deepLink(AppDeepLink)
        case notification(PushNotificationRoute)
        /// 正文里的 @用户名 链接只带名字，要先查 uid。
        case member(name: String, url: URL)
        case web(URL)
    }

    private let settings: ClipboardLinkSettings
    private let memberFinder: any UserSearchLoading
    private weak var prompt: ClipboardLinkPrompt?
    private var memberTask: Task<Void, Never>?
    private var activeChangeCount: Int?
    private var didCopyInApp = false
    private var didUseKeyboard = false

    init(settings: ClipboardLinkSettings, memberFinder: (any UserSearchLoading)? = nil) {
        self.settings = settings
        self.memberFinder = memberFinder ?? NodeSeekUserContentClient()
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismiss), name: ClipboardLinkSettings.didDisableNotification, object: settings
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(pasteboardDidChange), name: UIPasteboard.changedNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardDidShow), name: UIResponder.keyboardDidShowNotification, object: nil
        )
    }

    @objc func dismiss() {
        prompt?.removeFromSuperview()
        prompt = nil
    }

    func check(in app: AppRouter) async {
        guard settings.isEnabled else { return }
        // 正在输入时，复制的链接多半要贴进输入框，不打断。
        // 输入框有焦点时系统还会在切换前后台时改动变更序号，记下当前值避免重复提示。
        if let view = app.navigationController?.view, Self.isEditing(in: view) {
            let count = UIPasteboard.general.changeCount
            settings.lastPromptedChangeCount = count
            activeChangeCount = count
            didUseKeyboard = true
            AppLog.info(.service, "剪贴板提示跳过：正在输入")
            return
        }
        guard let nav = app.navigationController, nav.presentedViewController == nil,
              let top = nav.topViewController, !(top is LoginWebViewController),
              let count = await pendingChangeCount(),
              app.navigationController === nav, nav.topViewController === top,
              nav.presentedViewController == nil,
              nav.view.window?.windowScene?.activationState == .foregroundActive else { return }

        dismiss()
        let banner = ClipboardLinkPrompt()
        banner.onPaste = { [weak self, weak app, weak nav, weak banner] raw in
            guard let self, let banner, self.prompt === banner, banner.window != nil else { return }
            self.dismiss()
            guard self.settings.isEnabled, let app, let nav, app.navigationController === nav,
                  nav.presentedViewController == nil, !(nav.topViewController is LoginWebViewController) else { return }
            guard let target = Self.target(for: raw) else {
                BottomToast.show(AppL10n.text("只能打开 NodeSeek 站内链接"), style: .info,
                                 in: ClipboardLinkPrompt.visiblePageView(in: nav))
                return
            }
            self.open(target, in: app)
        }
        prompt = banner
        banner.show(in: nav)
        settings.lastPromptedChangeCount = count
        AppLog.info(.service, "剪贴板提示已显示 count=\(count)")
    }

    static func isEditing(in view: UIView) -> Bool {
        if view.isFirstResponder, view is UITextInput {
            // 只读正文选中文字时也会成为第一响应者，不算输入。
            return (view as? UITextView)?.isEditable ?? true
        }
        return view.subviews.contains(where: isEditing(in:))
    }

    // 检测阶段只询问网址类型。检测期间用户可能切换 App、关闭开关或复制新内容。
    func pendingChangeCount(
        changeCount: () -> Int = { UIPasteboard.general.changeCount },
        containsURL: () async throws -> Bool = {
            let patterns = try await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            return patterns.contains(\.probableWebURL)
        }
    ) async -> Int? {
        guard settings.isEnabled else { return nil }
        let count = changeCount()
        guard count != settings.lastPromptedChangeCount else {
            AppLog.info(.service, "剪贴板提示跳过：没有新内容 count=\(count)")
            return nil
        }
        let hasURL = (try? await containsURL()) == true
        guard hasURL, !Task.isCancelled, settings.isEnabled, changeCount() == count,
              count != settings.lastPromptedChangeCount else {
            AppLog.info(.service, "剪贴板提示跳过：hasURL=\(hasURL) cancelled=\(Task.isCancelled) count=\(count) now=\(changeCount())")
            return nil
        }
        return count
    }

    /// 点开输入框时，系统会在内容没变的情况下改动变更序号。
    /// 开过键盘又没有收到复制通知，就把新序号当作已提示过的那份内容，避免旧链接再弹一次。
    func sceneDidBecomeActive(changeCount: @autoclosure () -> Int = UIPasteboard.general.changeCount) {
        didCopyInApp = false
        didUseKeyboard = false
        activeChangeCount = settings.isEnabled ? changeCount() : nil
    }

    func sceneWillResignActive(changeCount: @autoclosure () -> Int = UIPasteboard.general.changeCount) {
        guard settings.isEnabled, let activeChangeCount else { return }
        self.activeChangeCount = nil
        guard didUseKeyboard, !didCopyInApp, settings.lastPromptedChangeCount == activeChangeCount else { return }
        let count = changeCount()
        guard count != activeChangeCount else { return }
        settings.lastPromptedChangeCount = count
        AppLog.info(.service, "剪贴板序号因键盘变化，内容视为已提示 \(activeChangeCount)->\(count)")
    }

    @objc private func pasteboardDidChange() { didCopyInApp = true }

    @objc private func keyboardDidShow() { didUseKeyboard = true }

    func open(_ target: Target, in app: AppRouter) {
        memberTask?.cancel()
        switch target {
        case let .deepLink(link):
            // 系统深链会忽略同一页上的重复点按，粘贴是用户主动操作，每次用新的路由都响应。
            AppDeepLinkRouter().open(link, url: NodeSeekSite.baseURL, in: app)
        case let .notification(route):
            app.open(route)
        case let .member(name, url):
            openMember(name, fallback: url, in: app)
        case let .web(url):
            app.push(NodeSeekWebViewController(url: url))
        }
    }

    private func openMember(_ name: String, fallback: URL, in app: AppRouter) {
        guard let nav = app.navigationController, let top = nav.topViewController else { return }
        memberTask = Task { [weak app, weak nav, weak top, memberFinder] in
            let records = try? await memberFinder.findMembers(keyword: name)
            // 查询期间用户已去了别的页面，就不再跳转。
            guard !Task.isCancelled, let app, let nav, let top, app.navigationController === nav,
                  nav.topViewController === top, nav.presentedViewController == nil else { return }
            // 搜索是模糊匹配，只认名字完全相同（忽略大小写）的那一位。
            if let uid = records?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.uid {
                app.push(UserProfileViewController(uid: uid))
            } else {
                app.push(NodeSeekWebViewController(url: fallback))
            }
        }
    }

    /// 外跳页和接口不打开。`/a/../jump`、`//jump` 这类写法会被网页还原成受限地址，一并拒绝。
    private static func isOpenablePath(_ path: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !segments.contains("."), !segments.contains(".."), !segments.dropLast().contains("") else { return false }
        return !["jump", "api"].contains(segments.first?.lowercased() ?? "")
    }

    static func target(for text: String) -> Target? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host?.lowercased(), host == NodeSeekSite.rootHost || host == NodeSeekSite.baseURL.host,
              components.user == nil, components.password == nil, components.port == nil,
              isOpenablePath(components.path) else { return nil }
        components.scheme = "https"
        guard let url = components.url else { return nil }

        if let post = NodeSeekPostRouteResolver.route(for: url, baseURL: NodeSeekSite.baseURL) {
            return .deepLink(.post(postID: post.postID, page: post.page, floor: post.anchorID,
                                   url: NodeSeekSite.postURL(id: post.postID, page: post.page)))
        }
        if let uid = UserProfileRouter.nativeUID(for: url), uid > 0 {
            return .deepLink(.user(uid))
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func value(_ name: String) -> String? {
            let value = query?.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        switch url.path {
        case "/notification":
            let route = PushNotificationRoute(userInfo: ["type": "notification", "url": url.absoluteString])
            // 没带分栏的通知页，推送路由会给出网页，这里进原生通知页。
            if case .webPage = route { return .notification(.inbox) }
            return .notification(route ?? .inbox)
        case "/member":
            if let name = value("t") { return .member(name: name, url: url) }
            if let keyword = value("q") { return .deepLink(.search(query: keyword, scope: .user)) }
        case "/search":
            if let keyword = value("q") { return .deepLink(.search(query: keyword, scope: .post)) }
        default:
            break
        }
        return .web(url)
    }
}
