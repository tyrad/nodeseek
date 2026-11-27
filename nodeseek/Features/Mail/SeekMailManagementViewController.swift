import UIKit
import WebKit

/// 管理台的侧栏从当前会话的 DOM 读取。表单和授权弹窗继续由站点处理。
final class SeekMailManagementViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private let entry: URL
    private let web: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var popup: WKWebView?
    private let onReturn: () -> Void
    private var accountName = ""
    private var links: [[String: String]] = []
    private static let channel = "seekMailNavigation"

    init(entry: URL = SeekMailLinks.manage, onReturn: @escaping () -> Void = {}) {
        self.entry = entry
        self.onReturn = onReturn
        super.init(nibName: nil, bundle: nil)
        title = SeekMailL10n.text("邮箱管理")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scripts = web.configuration.userContentController
        scripts.add(WeakScriptMessageHandler(delegate: self), contentWorld: .defaultClient, name: Self.channel)
        scripts.addUserScript(WKUserScript(source: Self.sidebarScript, injectionTime: .atDocumentEnd,
                                           forMainFrameOnly: true, in: .defaultClient))
        mount(web)
        Task { [weak self] in
            await NodeSeekCookieSession().prepareWebViewLoad()
            guard let self else { return }
            web.load(URLRequest(url: entry))
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            web.configuration.userContentController.removeScriptMessageHandler(forName: Self.channel, contentWorld: .defaultClient)
            onReturn()
        }
    }

    private func mount(_ browser: WKWebView) {
        browser.uiDelegate = self
        browser.navigationDelegate = self
        browser.allowsBackForwardNavigationGestures = true
        browser.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(browser)
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            browser.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            browser.topAnchor.constraint(equalTo: area.topAnchor),
            browser.bottomAnchor.constraint(equalTo: area.bottomAnchor)
        ])
    }

    // 只有识别到站点的侧栏时才接管导航。保留元素引用，以区分同名的系统文件夹和自定义标签。
    static let sidebarScript = """
    (() => {
      if (location.origin !== 'https://seek.li') return;
      const style = document.createElement('style');
      style.textContent = `
        html[data-seek-menu] .mail-sidebar,
        html[data-seek-menu] div:has(> aside.mail-sidebar),
        html[data-seek-menu] [aria-label="打开侧边栏"],
        html[data-seek-menu] main > div:has(> button[aria-label="打开侧边栏"]:first-child + span:last-child) {
          display: none !important;
        }`;
      document.head.append(style);
      const ids = new WeakMap();
      let targets = new Map(), nextID = 0, previous, scheduled = false;
      window.selectSeekMailItem = id => {
        const element = targets.get(id);
        if (element?.isConnected && element.closest('aside.mail-sidebar')) element.click();
      };
      function update() {
        scheduled = false;
        const side = document.querySelector('aside.mail-sidebar');
        const elements = side?.querySelectorAll('a.sidebar-header-action[href], nav a[href], nav button') || [];
        targets = new Map();
        const links = [];
        for (const el of elements) {
          if (el.disabled || (el.tagName === 'A' && el.origin !== location.origin)) continue;
          const title = el.textContent.trim() || el.title;
          if (!title) continue;
          if (!ids.has(el)) ids.set(el, String(++nextID));
          const id = ids.get(el);
          targets.set(id, el);
          links.push({id, title, selected: el.getAttribute('aria-current') === 'page' ? '1' : '0'});
        }
        const account = document.querySelector('.sidebar-user-row .truncate')?.textContent.trim() || '';
        const value = JSON.stringify([location.href, account, links]);
        if (previous === value) return;
        previous = value;
        window.webkit.messageHandlers.seekMailNavigation.postMessage({account, links});
      }
      new MutationObserver(() => {
        if (!scheduled) { scheduled = true; requestAnimationFrame(update); }
      }).observe(document.body, {childList:true, subtree:true, characterData:true, attributes:true,
                                 attributeFilter:['href','aria-current']});
      update();
    })()
    """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.webView === web, message.frameInfo.isMainFrame, origin.protocol == "https",
              origin.host == "seek.li", let body = message.body as? [String: Any],
              let entries = body["links"] as? [[String: String]] else { return }
        accountName = body["account"] as? String ?? ""
        links = entries.filter { $0["id"] != nil && $0["title"]?.isEmpty == false }
        updateMenu()
        web.evaluateJavaScript("document.documentElement.toggleAttribute('data-seek-menu', \(!links.isEmpty))")
    }

    private func updateMenu() {
        title = (popup ?? web).url?.host ?? SeekMailL10n.text("邮箱管理")
        if let popup {
            let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.popup?.evaluateJavaScript("window.close()")
                self?.closePopup()
            })
            var items = [cancel]
            if let url = popup.url, url.path == "/connect",
               ["www.nodeseek.com", "nodeseek.com"].contains(url.host ?? "") {
                items.append(UIBarButtonItem(title: SeekMailL10n.text("登录 NodeSeek"), primaryAction: UIAction { [weak self, weak popup] _ in
                    LoginWebViewController.open(from: self) { popup?.reload() }
                }))
            }
            navigationItem.rightBarButtonItems = items
            return
        }
        guard !links.isEmpty else {
            navigationItem.rightBarButtonItem = nil
            return
        }
        var actions = links.compactMap { item -> UIAction? in
            guard let title = item["title"], let id = item["id"] else { return nil }
            return UIAction(title: title, state: item["selected"] == "1" ? .on : .off) { [weak self] _ in
                self?.web.callAsyncJavaScript("window.selectSeekMailItem(id)", arguments: ["id": id],
                                              in: nil, in: .defaultClient, completionHandler: nil)
            }
        }
        // 头像、退出及站点新增的侧栏操作仍可从完整菜单进入。
        actions.append(UIAction(title: SeekMailL10n.text("完整网页菜单")) { [weak self] _ in
            self?.web.evaluateJavaScript("""
                document.documentElement.removeAttribute('data-seek-menu');
                const toggle = document.querySelector('button[aria-label="打开侧边栏"]');
                if (toggle && toggle.getClientRects().length) toggle.click();
                """)
        })
        let item = UIBarButtonItem(image: UIImage(systemName: "sidebar.leading"), menu: UIMenu(title: accountName, children: actions))
        item.accessibilityLabel = SeekMailL10n.text("邮箱管理")
        item.accessibilityIdentifier = "seek-mail-management-menu"
        navigationItem.rightBarButtonItem = item
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === web {
            links = []
            updateMenu()
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, popup == nil,
              navigationAction.sourceFrame.securityOrigin.protocol == "https",
              ["seek.li", "www.nodeseek.com", "nodeseek.com"].contains(navigationAction.sourceFrame.securityOrigin.host)
        else { return nil }
        let child = WKWebView(frame: .zero, configuration: configuration)
        popup = child
        mount(child)
        updateMenu()
        return child
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateMenu()
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popup { closePopup() }
    }

    private func closePopup() {
        popup?.removeFromSuperview()
        popup = nil
        updateMenu()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, presentedViewController == nil else { return }
        let alert = UIAlertController(title: nil, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: SeekMailL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: SeekMailL10n.text("重试"), style: .default) { [weak self] _ in
            if let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL { webView.load(URLRequest(url: url)) }
            else if let self { web.load(URLRequest(url: entry)) }
        })
        present(alert, animated: true)
    }
}
