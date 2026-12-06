import SafariServices
import UIKit

@MainActor
final class AppDeepLinkRouter {
    private var pending: (route: AppDeepLink, url: URL)?
    private weak var lastPage: UIViewController?
    private var lastURL: String?
    private var composeTask: Task<Void, Never>?

    /// 清理旧会话期间 Scene 可能已收到新链接，优先打开最后一次点按的地址。
    func openPending(in app: AppRouter) -> Bool {
        guard let pending else { return false }
        self.pending = nil
        open(pending.route, url: pending.url, in: app)
        return true
    }

    func open(_ route: AppDeepLink, url: URL, in app: AppRouter) {
        guard let nav = app.navigationController, let top = nav.topViewController else {
            pending = (route, url)
            return
        }
        guard nav.presentedViewController == nil, !(top is LoginWebViewController) else { return }
        let visible = (top as? UITabBarController)?.selectedViewController ?? top
        switch route {
        case .hotList, .search:
            // 常驻 Tab 内可以切榜或改词，再次打开要按链接恢复目标。
            break
        default:
            if visible === lastPage, lastURL == url.absoluteString { return }
        }
        composeTask?.cancel()
        switch route {
        case let .post(id, page, floor, target):
            app.open(.reply(postID: id, page: page, floor: floor, url: target))
        case let .hotList(kind):
            let hot: HotListViewController
            if let current = visible as? HotListViewController {
                hot = current
            } else if let tabs = top as? MainTabBarController, tabs.tabItems.contains(.hot) {
                tabs.select(.hot)
                guard let selected = tabs.selectedViewController as? HotListViewController else { return }
                hot = selected
            } else {
                hot = HotListViewController()
                hot.onSelectPost = { [weak app] post in
                    app?.push(PostDetailRouter.createModule(post: post, page: 1, initialAnchorID: nil))
                }
                app.push(hot)
            }
            hot.loadViewIfNeeded()
            hot.select(kind, animated: false)
            return
        case let .probe(link):
            app.open(.probe(link))
        case let .externalWebPage(target):
            nav.present(SFSafariViewController(url: target), animated: true)
            return
        case let .user(uid):
            app.push(UserProfileViewController(uid: uid))
        case let .search(query, scope):
            let search: SearchViewController
            if let tabs = top as? MainTabBarController, tabs.tabItems.contains(.search) {
                tabs.select(.search)
                guard let selected = tabs.selectedViewController as? SearchViewController else { return }
                search = selected
            } else if let current = top as? SearchViewController {
                search = current
            } else {
                search = SearchViewController()
                app.push(search)
            }
            let targetScope: SearchScope = scope == .user ? .user : .post
            if !search.isShowingDeepLinkSearch(query: query, scope: targetScope) {
                search.submitDeepLinkSearch(query: query, scope: targetScope)
            }
            lastPage = nil
            lastURL = nil
            return
        case let .compose(title, body):
            composeTask = Task { [weak app, weak nav, weak top] in
                // 模拟器和真机都可能留有过期的账号快照，预填前确认当前会话。
                let account = await CurrentAccountRefresher.shared.refreshIfNeeded(maxAge: 60)
                guard !Task.isCancelled, let nav, let top, nav === app?.navigationController,
                      nav.topViewController === top, nav.presentedViewController == nil else { return }
                guard account?.isLoggedIn == true else {
                    LoginWebViewController.open(from: top)
                    return
                }
                let editor = NewDiscussionRouter.createModule(initialDraft: .init(title: title, content: body)) { [weak app] route in
                    guard let route else { return }
                    app?.open(.reply(postID: route.postID, page: route.page, floor: route.anchorID, url: route.url))
                }
                nav.present(editor, animated: true)
            }
            return
        }
        lastPage = nav.topViewController
        lastURL = url.absoluteString
    }
}
