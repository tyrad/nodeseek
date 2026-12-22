//
//  LoginWebViewController.swift
//  nodeseek
//

import UIKit
import WebKit

final class LoginWebViewController: BaseWebViewController {
    private let onClose: @MainActor () -> Void
    private let onlyAfterLogin: Bool
    private var didLogin = false
    private var isClosing = false
    private var loginDetectionTask: Task<Void, Never>?
    private let readsAccountOnClose: Bool

    private let hintContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 12
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 0.5
        view.layer.borderColor = UIColor.separator.cgColor
        view.accessibilityIdentifier = "login-hint-container"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let hintIconView: UIImageView = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        let imageView = UIImageView(image: UIImage(systemName: "checkmark.seal.fill", withConfiguration: configuration))
        imageView.tintColor = .label
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let hintLabel: UILabel = {
        let label = UILabel()
        label.text = AppL10n.text("登录成功后将自动关闭")
        label.font = AppTypography.font(.footnote)
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    init(
        cookieSession: NodeSeekCookieSessionManaging? = nil,
        automaticallyLoadsPage: Bool = true,
        readsAccountOnClose: Bool = true,
        onlyAfterLogin: Bool = false,
        onClose: @escaping @MainActor () -> Void = {}
    ) {
        self.onClose = onClose
        self.onlyAfterLogin = onlyAfterLogin
        self.readsAccountOnClose = readsAccountOnClose
        super.init(
            initialURL: NodeSeekSite.loginURL,
            pageTitle: AppL10n.text("登录 NodeSeek"),
            automaticallyLoadsPage: automaticallyLoadsPage,
            cookieSession: cookieSession
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func open(
        from source: UIViewController?,
        onlyAfterLogin: Bool = false,
        onClose: @escaping @MainActor () -> Void = {}
    ) {
        guard let source, source.presentedViewController == nil else { return }
        let login = LoginWebViewController(onlyAfterLogin: onlyAfterLogin, onClose: onClose)
        if let navigation = source.navigationController {
            guard !navigation.viewControllers.contains(where: { $0 is LoginWebViewController }),
                  navigation.presentedViewController == nil else { return }
            navigation.pushViewController(login, animated: true)
        } else {
            source.present(UINavigationController(rootViewController: login), animated: true)
        }
    }

    override func configureNavigationItems() {
        let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let closeButton = UIBarButtonItem(
            image: UIImage(systemName: "xmark", withConfiguration: symbolConfiguration),
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        closeButton.accessibilityLabel = AppL10n.text("关闭登录页")
        closeButton.tintColor = .label
        navigationItem.rightBarButtonItem = closeButton
    }

    override func configureWebView() {
        configureWebViewProperties()
        hintContainerView.addSubview(hintIconView)
        hintContainerView.addSubview(hintLabel)
        view.addSubview(hintContainerView)
        view.addSubview(webView)
        view.addSubview(loadingIndicator)

        NSLayoutConstraint.activate([
            hintContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            hintContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            hintContainerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),

            hintIconView.leadingAnchor.constraint(equalTo: hintContainerView.leadingAnchor, constant: 14),
            hintIconView.topAnchor.constraint(greaterThanOrEqualTo: hintContainerView.topAnchor, constant: 12),
            hintIconView.centerYAnchor.constraint(equalTo: hintContainerView.centerYAnchor),
            hintIconView.widthAnchor.constraint(equalToConstant: 22),
            hintIconView.heightAnchor.constraint(equalToConstant: 22),

            hintLabel.leadingAnchor.constraint(equalTo: hintIconView.trailingAnchor, constant: 10),
            hintLabel.trailingAnchor.constraint(equalTo: hintContainerView.trailingAnchor, constant: -14),
            hintLabel.topAnchor.constraint(equalTo: hintContainerView.topAnchor, constant: 12),
            hintLabel.bottomAnchor.constraint(equalTo: hintContainerView.bottomAnchor, constant: -12),

            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: hintContainerView.bottomAnchor, constant: 10),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !isClosing else { return }
        loginDetectionTask?.cancel()
        // 登录后账号区域可能异步出现，因此页面可见期间持续检查。
        loginDetectionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.checkLoginStatus()
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch { return }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loginDetectionTask?.cancel()
        loginDetectionTask = nil
    }

    private func checkLoginStatus() async {
        guard !isClosing, !webView.isLoading,
              let url = webView.url,
              url.scheme == "https", url.host == NodeSeekSite.baseURL.host,
              let html = await readCurrentPageHTML() else { return }
        await closeIfLoggedIn(html: html)
    }

    func closeIfLoggedIn(html: String) async {
        guard !isClosing, !Task.isCancelled else { return }
        let account = await Task.detached(priority: .userInitiated) {
            try? KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parseAccount(html: html)
        }.value
        guard !Task.isCancelled, let account, account.isLoggedIn,
              account.profileURL != nil else { return }
        close(account: account)
    }

    @objc private func closeTapped() {
        close(account: nil)
    }

    private func close(account: AccountResponse?) {
        guard !isClosing else { return }
        isClosing = true
        loginDetectionTask?.cancel()
        loginDetectionTask = nil
        navigationItem.rightBarButtonItem?.isEnabled = false
        cancelLoad()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            await webViewContext.captureWebViewSession()
            if let account {
                await saveLoggedInAccount(account)
            } else {
                await saveAccountFromCurrentPage()
            }
            // 回复回调可能立即提交，先丢弃登录前预载的帖子页面。
            HiddenWebViewPostActionPageScheduler.invalidatePreparedPage()
            NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
            closeSelf()
        }
    }

    private func saveLoggedInAccount(_ account: AccountResponse) async {
        await CurrentAccountStore.shared.save(account)
        await AccountsModule.adoptAfterDirectLogin(account: account)
        didLogin = true
        NotificationCenter.default.post(name: .nodeSeekAccountSessionDidChange, object: nil)
    }

    /// 关闭时若能从当前页解析出账号，就立即显示。页面尚未就绪时由后台刷新确认。
    private func saveAccountFromCurrentPage() async {
        guard readsAccountOnClose, let html = await readCurrentPageHTML(), html.isEmpty == false else {
            return
        }
        let account = await Task.detached(priority: .userInitiated) {
            try? KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parseAccount(html: html)
        }.value
        guard let account, account.isLoggedIn, account.profileURL != nil else { return }
        await saveLoggedInAccount(account)
        AppLog.debug(.account, "login: 关闭时从页面取到账号 -> \(account.displayName)")
    }

    /// 页面异常时 evaluateJavaScript 可能迟迟不回调，最多等 0.8 秒，避免关闭按钮卡住。
    private func readCurrentPageHTML() async -> String? {
        await withCheckedContinuation { continuation in
            var isResumed = false
            let finish: @MainActor (String?) -> Void = { html in
                guard isResumed == false else { return }
                isResumed = true
                continuation.resume(returning: html)
            }
            webView.evaluateJavaScript(NodeSeekPageScripts.outerHTMLWithCapturedConfig) { result, _ in
                MainActor.assumeIsolated { finish(result as? String) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                finish(nil)
            }
        }
    }

    private func closeSelf() {
        // 本地账号快照可能已过期，续搜等操作只认本次登录页确认的结果。
        let completion = onlyAfterLogin && !didLogin ? nil : onClose
        if let navigationController, navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: true)
            if let coordinator = navigationController.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in completion?() }
            } else {
                completion?()
            }
            return
        }

        let container = navigationController ?? self
        if container.presentingViewController != nil {
            container.dismiss(animated: true, completion: completion)
        } else {
            completion?()
        }
    }
}
