import UIKit
import WebKit

/// 只显示站点授权流程或官方 Key 签发页。登录成功后返回原生页面。
final class SeekMailManagementViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private let entry: URL
    private let web: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var popup: WKWebView?
    private let onReturn: () -> Void
    private var didReturn = false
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
            if !didReturn { didReturn = true; onReturn() }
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

    static let sidebarScript = """
    (() => {
      if (location.origin !== 'https://seek.li') return;
      function authorized() {
        if (document.querySelector('aside.mail-sidebar .sidebar-user-row, aside.mail-sidebar nav'))
          window.webkit.messageHandlers.seekMailNavigation.postMessage(true);
      }
      new MutationObserver(authorized).observe(document.body, {childList:true,subtree:true});
      authorized();
    })()
    """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard !didReturn, entry != SeekMailLinks.developerConsole,
              message.webView === web, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.host == "seek.li", message.body as? Bool == true,
              navigationController?.topViewController === self else { return }
        didReturn = true
        SeekMailSiteSession.shared.reset()
        navigationController?.popViewController(animated: true)
        onReturn()
    }

    private func updateMenu() {
        title = (popup ?? web).url?.host ?? SeekMailL10n.text("登录 SeekMail")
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
        navigationItem.rightBarButtonItems = []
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
