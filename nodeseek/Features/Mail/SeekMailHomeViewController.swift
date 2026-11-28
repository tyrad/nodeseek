//
//  SeekMailHomeViewController.swift
//  nodeseek
//

import UIKit

/// 邮箱入口优先使用已绑定的 Key，其余邮件能力使用独立的网页登录会话。
/// 「我的」、侧边栏和底部栏都打开这一页。
final class SeekMailHomeViewController: UIViewController {
    private let keyStore: SeekMailAPIKeyStoring
    private let transport: SeekMailProvider<SeekMailAPI>.Transport?
    private var content: UIViewController?
    /// 当前邮件页用的 Key；更换 Key 后要用新 Key 重新加载。
    private var shownKey: String?
    private var websiteDestination: SeekMailDestination = .inbox
    private var websiteMailbox: Int64?
    private var keyInbox: SeekMailInboxViewController?

    /// Key 失效被清掉时，回到绑定页要说明原因。
    private var pendingBindMessage: String?
    private let selectionStore: SeekMailSelectionStore
    private let cache: SeekMailListCache?
    private let memoryCache: SeekMailMemoryCache?

    /// transport 只在测试里替换，正常使用走 URLSession。
    init(keyStore: SeekMailAPIKeyStoring = SeekMailAPIKeyStore.shared,
         transport: SeekMailProvider<SeekMailAPI>.Transport? = nil,
         selectionStore: SeekMailSelectionStore = SeekMailSelectionStore(),
         cache: SeekMailListCache? = SeekMailListCache(),
         memoryCache: SeekMailMemoryCache? = .shared) {
        self.keyStore = keyStore
        self.transport = transport
        self.selectionStore = selectionStore
        self.cache = cache
        self.memoryCache = memoryCache
        super.init(nibName: nil, bundle: nil)
        title = SeekMailL10n.text("邮箱")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        // 搜索框挂在导航栏上，结果直接显示在本页
        definesPresentationContext = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyDidChange),
            name: SeekMailAPIKeyStore.didChangeNotification, object: nil
        )
        render()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 刚读过邮件，离开时让入口的未读数跟上
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            SeekMailUnreadMonitor.shared.check(force: true)
        }
    }

    @objc private func keyDidChange() {
        render()
    }

    /// 当前列表对应的文件夹：Key 列表按筛选范围换算，网页列表直接取目的地。
    private var currentDestination: SeekMailDestination {
        if let page = content as? SeekMailSiteList { return page.destination }
        guard let inbox = keyInbox else { return websiteDestination }
        switch inbox.model.scope {
        case .inbox: return .inbox
        case .spam: return .spam
        case .trash: return .trash
        case .custom(let id): return .folder(id, inbox.model.scopeTitle)
        case .tag(let id, let name): return .tag(id, name)
        }
    }

    private var currentMailbox: Int64? {
        keyInbox?.model.selectedMailboxID ?? websiteMailbox
    }

    private func render() {
        let key = keyStore.apiKey()
        if let key, keyInbox != nil, key == shownKey { return }
        if key == nil, content is SeekMailSiteList || content is SeekMailBindViewController
            || content is SeekMailOnboardingViewController { return }

        shownKey = key
        keyInbox = nil
        websiteMailbox = nil
        websiteDestination = .inbox
        let next: UIViewController
        if key != nil {
            let inbox = SeekMailInboxViewController(keyStore: keyStore, transport: transport,
                                                    selectionStore: selectionStore, cache: cache, memoryCache: memoryCache)
            inbox.usesDrawer = true
            keyInbox = inbox
            inbox.onNavigationChange = { [weak self, weak inbox] in
                guard let self, content === inbox else { return }
                configureNavigationItems(bound: true)
            }
            inbox.onOpenSettings = { [weak self] in self?.showSettings() }
            inbox.onUnauthorized = { [weak self] in
                self?.pendingBindMessage = SeekMailL10n.text("之前保存的 Key 已失效，请重新粘贴")
                self?.keyStore.clear()
            }
            next = inbox
        } else if pendingBindMessage != nil {
            let bind = SeekMailBindViewController(keyStore: keyStore)
            bind.initialErrorMessage = pendingBindMessage
            pendingBindMessage = nil
            next = bind
        } else if !SeekMailOnboardingViewController.Preference.skippedKey {
            next = makeOnboarding()
        } else {
            let page = SeekMailSiteList()
            page.destination = websiteDestination
            page.mailbox = websiteMailbox
            page.bind = { [weak self] in self?.showReplaceKey() }
            next = page
        }
        replaceContent(with: next)
        configureNavigationItems(bound: key != nil)
    }

    private func makeOnboarding() -> SeekMailOnboardingViewController {
        let page = SeekMailOnboardingViewController(keyStore: keyStore)
        page.login = { [weak self, weak page] in
            let auth = SeekMailManagementViewController { [weak page] in
                SeekMailSiteSession.shared.reset()
                page?.refreshLogin()
            }
            self?.navigationController?.pushViewController(auth, animated: true)
        }
        page.pasteKey = { [weak self] in self?.showReplaceKey() }
        page.skip = { [weak self] in self?.showWebsiteList() }
        // 保存 Key 会触发 keyDidChange，由 render 切到邮件列表。
        page.finished = nil
        return page
    }

    /// 选择只用网页授权后，换成网页邮件列表。
    private func showWebsiteList() {
        let page = SeekMailSiteList()
        page.destination = websiteDestination
        page.mailbox = websiteMailbox
        page.bind = { [weak self] in self?.showReplaceKey() }
        replaceContent(with: page)
        configureNavigationItems(bound: false)
    }

    private func replaceContent(with next: UIViewController) {
        if let content {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        addChild(next)
        next.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(next.view)
        let area = view.safeAreaLayoutGuide
        content = next
        NSLayoutConstraint.activate([next.view.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            next.view.trailingAnchor.constraint(equalTo: area.trailingAnchor), next.view.topAnchor.constraint(equalTo: area.topAnchor),
            next.view.bottomAnchor.constraint(equalTo: area.bottomAnchor)])
        next.didMove(toParent: self)
    }

    private weak var navigationInbox: SeekMailInboxViewController?
    private var navigationCanCompose: Bool?

    private func configureNavigationItems(bound: Bool) {
        let inbox = content as? SeekMailInboxViewController
        let canCompose = inbox?.model.canCompose
        // 未读数变化不影响导航操作，复用按钮以免系统重复过渡。
        if bound, let inbox {
            // 和网页手机版一样，标题显示当前文件夹。
            let label = currentDestination.name
            if navigationInbox === inbox, navigationCanCompose == canCompose, title == label { return }
            title = label
        }
        navigationInbox = bound ? inbox : nil
        navigationCanCompose = bound ? canCompose : nil
        // 作为 Tab 根页面时，导航栏按钮要同步到外层导航栏
        defer {
            if let tabs = parent as? MainTabBarController, tabs.selectedViewController === self {
                tabs.syncNavigationItemWithSelectedTab()
            }
        }
        // 引导页只做授权，目录和写信都要等授权后才能用。
        if content is SeekMailOnboardingViewController {
            title = SeekMailL10n.text("邮箱")
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItems = []
            return
        }
        let drawer = UIBarButtonItem(image: UIImage(systemName: "sidebar.leading"), primaryAction: UIAction { [weak self] _ in self?.openDrawer() })
        drawer.accessibilityLabel = SeekMailL10n.text("邮箱侧栏")
        drawer.accessibilityIdentifier = "seek-mail-drawer-button"
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.leftBarButtonItem = drawer
        guard bound else {
            if let page = content as? SeekMailSiteList {
                title = page.destination.name
                let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak page] _ in page?.searchMail() })
                search.accessibilityLabel = SeekMailL10n.text("搜索邮件")
                let compose = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction { [weak self, weak page] _ in
                    if let inbox = self?.keyInbox { self?.presentKeyCompose(inbox) }
                    else { page?.composeSite(mailboxID: page?.mailbox) { [weak page] in page?.reload() } }
                })
                compose.accessibilityLabel = SeekMailL10n.text("写信")
                navigationItem.rightBarButtonItems = keyInbox?.model.canCompose == false ? [search] : [compose, search]
            } else { navigationItem.rightBarButtonItems = [] }
            return
        }
        // 邮箱设置在抽屉里，导航栏保留搜索和写信。
        var items: [UIBarButtonItem] = []
        if let inbox = content as? SeekMailInboxViewController, inbox.model.canCompose {
            let compose = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction { [weak inbox] _ in
                inbox?.presentCompose()
            })
            compose.accessibilityLabel = SeekMailL10n.text("写信")
            compose.accessibilityIdentifier = "seek-mail-compose"
            items.append(compose)
        }
        if let inbox = content as? SeekMailInboxViewController {
            let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak inbox] _ in
                inbox?.showSearch()
            })
            search.accessibilityLabel = NSLocalizedString("搜索", tableName: "Search", comment: "")
            search.accessibilityIdentifier = "seek-mail-search-button"
            items.append(search)
        }
        navigationItem.rightBarButtonItems = items
    }

    private func openDrawer() {
        let drawer = SeekMailDrawer()
        if let inbox = keyInbox {
            drawer.keyProvider = inbox.model.provider
            drawer.boxes = inbox.model.mailboxOrder.compactMap { id in
                inbox.model.mailboxes.first { $0.id == id }.map { ["id": $0.id, "address": $0.address] }
            }
            drawer.folders = inbox.model.folders.map { ["id": $0.id, "name": $0.name] }
            drawer.selectedMailbox = inbox.model.selectedMailboxID
            drawer.counts["inbox"] = inbox.model.selectedMailboxID.flatMap { inbox.model.unreadByMailbox[$0] } ?? inbox.model.unreadTotal
            switch inbox.model.scope {
            case .inbox: drawer.current = .inbox
            case .spam: drawer.current = .spam
            case .trash: drawer.current = .trash
            case .custom(let id): drawer.current = .folder(id, inbox.model.scopeTitle)
            case .tag(let id, let name): drawer.current = .tag(id, name)
            }
            if inbox.canMarkAllRead { drawer.markRead = { [weak inbox] in inbox?.markAllRead() } }
            if let website = content as? SeekMailSiteList { drawer.current = website.destination }
        } else {
            drawer.current = websiteDestination
            drawer.selectedMailbox = websiteMailbox
        }
        drawer.manage = { [weak self] in self?.showManagement() }
        drawer.settings = { [weak self] in
            guard let self else { return }
            if keyInbox != nil { showSettings() } else { showManagement() }
        }
        drawer.compose = { [weak self] in self?.compose() }
        drawer.choose = { [weak self] item, mailbox in self?.select(item, mailbox: mailbox) }
        drawer.modalPresentationStyle = .overFullScreen
        present(drawer, animated: false)
    }

    /// 侧栏的「写邮件」：有 Key 用原生写信，否则用网页会话。
    private func compose() {
        if let inbox = keyInbox, inbox.model.canCompose {
            if content === inbox { inbox.presentCompose() } else { presentKeyCompose(inbox) }
        } else if let page = content as? SeekMailSiteList {
            page.composeSite(mailboxID: page.mailbox) { [weak page] in page?.reload() }
        }
    }

    private func login() {
        let auth = SeekMailManagementViewController { [weak self] in
            SeekMailSiteSession.shared.reset()
            (self?.content as? SeekMailSiteList)?.reload()
        }
        navigationController?.pushViewController(auth, animated: true)
    }

    private func select(_ item: SeekMailDestination, mailbox: Int64?) {
        selectionRefresh?.cancel()
        if let inbox = keyInbox {
            let scope: SeekMailFolderScope?
            switch item {
            case .inbox: scope = .inbox
            case .spam: scope = .spam
            case .trash: scope = .trash
            case .folder(let id, _): scope = .custom(id)
            case .tag(let id, let name): scope = .tag(id, name)
            default: scope = nil
            }
            if let scope {
                if content !== inbox { replaceContent(with: inbox) }
                inbox.model.selectMailbox(mailbox)
                inbox.model.selectScope(scope)
                configureNavigationItems(bound: true)
                return
            }
            let page = SeekMailSiteList()
            page.destination = item
            page.title = item.name
            // 两种凭据可能来自不同账号，用网站自己的归属列表解析地址。
            page.requiredAddress = inbox.model.mailboxes.first { $0.id == mailbox }?.address
            inbox.model.selectMailbox(mailbox)
            replaceContent(with: page)
            configureNavigationItems(bound: false)
        } else {
            websiteDestination = item
            websiteMailbox = mailbox
            let page = (content as? SeekMailSiteList) ?? SeekMailSiteList()
            page.bind = { [weak self] in self?.showReplaceKey() }
            page.destination = item
            page.mailbox = mailbox
            page.search = ""
            if content !== page { replaceContent(with: page) } else { page.reload() }
            configureNavigationItems(bound: false)
        }
    }

    private func showManagement(create: Bool = false) {
        let page = SeekMailAccountManagement()
        page.showCreateOnLoad = create
        page.changed = { [weak self] in
            self?.keyInbox?.model.refreshAfterManagement()
            self?.refreshWebsiteSelection()
        }
        page.created = { [weak self] address in
            self?.refreshWebsiteSelection(createdAddress: address)
        }
        navigationController?.pushViewController(page, animated: true)
    }

    private var selectionRefresh: Task<Void, Never>?

    private func refreshWebsiteSelection(createdAddress: String? = nil) {
        guard let list = content as? SeekMailSiteList else { return }
        selectionRefresh?.cancel()
        selectionRefresh = Task { [weak self, weak list] in
            guard let self, let list else { return }
            do {
                let response = try await SeekMailSiteSession.shared.request("mailboxes")
                let owned = try SeekMailSiteSession.records(response, key: "owned")
                try Task.checkCancellation()
                if let createdAddress, let new = owned.first(where: { $0.mailText("address") == createdAddress }) {
                    select(.inbox, mailbox: new.mailID)
                } else {
                    if !owned.contains(where: { $0.mailID == self.websiteMailbox }) { websiteMailbox = nil }
                    list.mailbox = websiteMailbox
                    list.reload()
                }
            } catch where Task.isCancelled { return }
            catch { list.showLoadError(error) }
        }
    }

    private func presentKeyCompose(_ inbox: SeekMailInboxViewController) {
        guard inbox.model.canCompose else { return }
        let composer = SeekMailComposeViewController(provider: inbox.model.provider, mailboxes: inbox.model.mailboxes,
            names: inbox.model.names, content: SeekMailComposeContent(mailboxID: inbox.model.selectedMailboxID)) { [weak self] in
                (self?.content as? SeekMailSiteList)?.reload()
            }
        present(UINavigationController(rootViewController: composer), animated: true)
    }

    private func showSettings() {
        guard let inbox = keyInbox else { return }
        let actions = SeekMailSettingsViewController.Actions(
            makeCreateMailbox: { [weak inbox] onCreated in
                inbox?.makeCreateMailboxController(onCreated: onCreated) ?? UIViewController()
            },
            refreshMailboxes: { [weak inbox] in inbox?.model.refreshAfterManagement() },
            login: { [weak self] in self?.login() },
            replaceKey: { [weak self] in self?.showReplaceKey() },
            removeKey: { [weak self] in self?.removeKey() }
        )
        let settings = SeekMailSettingsViewController(selectionStore: selectionStore, provider: inbox.model.provider, actions: actions)
        navigationController?.pushViewController(settings, animated: true)
    }

    /// 新 Key 验证通过才替换旧 Key，验证失败时旧 Key 继续可用。
    private func showReplaceKey() {
        let bind = SeekMailBindViewController(keyStore: keyStore, onBound: { [weak self] _ in
            guard let self else { return }
            navigationController?.popToViewController(self.navigationAnchor, animated: true)
        })
        bind.title = SeekMailL10n.text(keyStore.apiKey() == nil ? "绑定 API Key" : "更换 API Key")
        navigationController?.pushViewController(bind, animated: true)
    }

    /// 作为 Tab 根页面时，导航栈里的是外层 MainTabBarController。
    private var navigationAnchor: UIViewController {
        parent is MainTabBarController ? parent! : self
    }

    /// 设置页确认后调用：记住的邮箱属于旧账号，一起清掉，再回到邮箱页显示绑定页。
    private func removeKey() {
        navigationController?.popToViewController(navigationAnchor, animated: true)
        selectionStore.clear()
        SeekMailOnboardingViewController.Preference.skippedKey = false
        cache?.clear()
        memoryCache?.clear()
        keyStore.clear()
    }
}
