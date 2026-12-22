//
//  SettingsViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/2.
//

import UIKit
import UserNotifications

struct SettingsBuildInfo: Equatable {
    let appVersion: String
    let buildNumber: String
    let gitSHA: String?
    let workflowName: String?
    let githubRunID: String?
    let githubRunURL: URL?

    init(
        appVersion: String,
        buildNumber: String,
        gitSHA: String? = nil,
        workflowName: String? = nil,
        githubRunID: String? = nil,
        githubRunURL: URL? = nil
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.gitSHA = gitSHA
        self.workflowName = workflowName
        self.githubRunID = githubRunID
        self.githubRunURL = githubRunURL
    }

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        self.init(
            appVersion: Self.stringValue(info["CFBundleShortVersionString"]) ?? AppL10n.text("未知"),
            buildNumber: Self.stringValue(info["CFBundleVersion"]) ?? AppL10n.text("未知"),
            gitSHA: Self.stringValue(info["Build Git SHA"]),
            workflowName: Self.stringValue(info["Build Workflow"]),
            githubRunID: Self.stringValue(info["Build GitHub Run ID"]),
            githubRunURL: Self.urlValue(info["Build GitHub Run URL"])
        )
    }

    var shortGitSHA: String {
        guard let gitSHA, gitSHA.isEmpty == false else {
            return AppL10n.text("未注入")
        }
        return String(gitSHA.prefix(7))
    }

    var workflowDisplayText: String {
        switch (workflowName, githubRunID) {
        case let (workflow?, runID?) where !workflow.isEmpty && !runID.isEmpty:
            return "\(workflow) #\(runID)"
        case let (workflow?, _) where !workflow.isEmpty:
            return workflow
        case let (_, runID?) where !runID.isEmpty:
            return "Run #\(runID)"
        default:
            return AppL10n.text("本地构建")
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        return string.isEmpty ? nil : string
    }

    private static func urlValue(_ value: Any?) -> URL? {
        guard let string = stringValue(value) else { return nil }
        return URL(string: string)
    }
}

@MainActor
protocol NodeImageAuthorizationPresenting: AnyObject {
    func presentAuthorization(
        from presentingViewController: UIViewController,
        onAPIKey: @escaping @MainActor (String) -> Void
    )
}

@MainActor
final class DefaultNodeImageAuthorizationPresenter: NodeImageAuthorizationPresenting {
    func presentAuthorization(
        from presentingViewController: UIViewController,
        onAPIKey: @escaping @MainActor (String) -> Void
    ) {
        let authViewController = NodeImageAuthViewController { [weak presentingViewController] apiKey in
            presentingViewController?.dismiss(animated: true) {
                Task { @MainActor in
                    onAPIKey(apiKey)
                }
            }
        }
        presentingViewController.present(UINavigationController(rootViewController: authViewController), animated: true)
    }
}

class SettingsViewController: UITableViewController {
    private enum Section: CaseIterable {
        case account
        case display
        case browsing
        case alerts
        case services
        case other
        case logout
    }

    private enum Row {
        case accountManagement
        case appearance
        case textSize
        case navigationLayout
        case language
        case home
        case postsAndMessages
        case pushNotification
        case autoCheckIn
        case nodeImage
        case collectionCloud
        case cache
        case debug
        case about
        case logout
    }

    private let cacheManager: SettingsCacheManaging
    private let sessionManager: SettingsSessionManaging
    private let currentAccountStore: CurrentAccountStore
    private let accountVaultStore: AccountVaultStore
    private let buildInfo: SettingsBuildInfo
    private let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    private let nodeImageAuthorizationPresenter: NodeImageAuthorizationPresenting
    private let textSizeSettings: AppTextSizeSettings
    private let signatureDisplaySettings: PostSignatureDisplaySettings
    private let peerReadSettings: DirectMessagePeerReadSettings
    private let replyPaginationSettings: ReplyPaginationDisplaySettings
    private let imageDimmingSettings: DetailImageDimmingSettings
    private let searchEntrySettings: PostListSearchEntrySettings
    private let sortPreferenceStore: PostListSortPreferenceStoring
    private let categoryPreferenceStore: PostCategoryPreferenceStore
    private let specialFollowKeywordStore: SpecialFollowKeywordStore
    private let pushAuthorizationStatusProvider: @MainActor () async -> UNAuthorizationStatus
    private let autoCheckInSummaryProvider: @MainActor () -> String
    private let autoCheckInSettingsViewControllerFactory: @MainActor () -> UIViewController
    private let confirmsActionsImmediately: Bool
    private let onLogout: @MainActor () -> Void
    private let onLogFile: @MainActor () -> Void
    private let onDetailTest: (@MainActor () -> Void)?
    private var cacheByteSize: UInt64?
    private var pushAuthorizationStatus: UNAuthorizationStatus = .notDetermined
    private var isLoggedIn = false
    private var isLoggingOut = false
    private var visibleSections: [(section: Section, rows: [Row])] = []

    init(
        cacheManager: SettingsCacheManaging? = nil,
        sessionManager: SettingsSessionManaging? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        accountVaultStore: AccountVaultStore = .shared,
        buildInfo: SettingsBuildInfo = SettingsBuildInfo(),
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        nodeImageAuthorizationPresenter: NodeImageAuthorizationPresenting? = nil,
        textSizeSettings: AppTextSizeSettings = .shared,
        signatureDisplaySettings: PostSignatureDisplaySettings = .shared,
        peerReadSettings: DirectMessagePeerReadSettings = .shared,
        replyPaginationSettings: ReplyPaginationDisplaySettings = .shared,
        imageDimmingSettings: DetailImageDimmingSettings = .shared,
        searchEntrySettings: PostListSearchEntrySettings = .shared,
        sortPreferenceStore: PostListSortPreferenceStoring = PostListSortPreferenceStore.shared,
        categoryPreferenceStore: PostCategoryPreferenceStore = .shared,
        specialFollowKeywordStore: SpecialFollowKeywordStore = .shared,
        pushAuthorizationStatusProvider: @escaping @MainActor () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        autoCheckInSummaryProvider: @escaping @MainActor () -> String = { AutoCheckInModule.settingsSummary },
        autoCheckInSettingsViewControllerFactory: @escaping @MainActor () -> UIViewController = {
            AutoCheckInModule.makeSettingsViewController()
        },
        confirmsActionsImmediately: Bool = false,
        onLogout: @escaping @MainActor () -> Void = {},
        onLogFile: @escaping @MainActor () -> Void = {},
        onDetailTest: (@MainActor () -> Void)? = nil
    ) {
        self.cacheManager = cacheManager ?? DefaultSettingsCacheManager()
        self.sessionManager = sessionManager ?? DefaultSettingsSessionManager()
        self.currentAccountStore = currentAccountStore
        self.accountVaultStore = accountVaultStore
        self.buildInfo = buildInfo
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.nodeImageAuthorizationPresenter = nodeImageAuthorizationPresenter ?? DefaultNodeImageAuthorizationPresenter()
        self.textSizeSettings = textSizeSettings
        self.signatureDisplaySettings = signatureDisplaySettings
        self.peerReadSettings = peerReadSettings
        self.replyPaginationSettings = replyPaginationSettings
        self.imageDimmingSettings = imageDimmingSettings
        self.searchEntrySettings = searchEntrySettings
        self.sortPreferenceStore = sortPreferenceStore
        self.categoryPreferenceStore = categoryPreferenceStore
        self.specialFollowKeywordStore = specialFollowKeywordStore
        self.pushAuthorizationStatusProvider = pushAuthorizationStatusProvider
        self.autoCheckInSummaryProvider = autoCheckInSummaryProvider
        self.autoCheckInSettingsViewControllerFactory = autoCheckInSettingsViewControllerFactory
        self.confirmsActionsImmediately = confirmsActionsImmediately
        self.onLogout = onLogout
        self.onLogFile = onLogFile
        self.onDetailTest = onDetailTest
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = SettingsL10n.text("设置")
        // 黑白主题：图标等跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "settings-table-view"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        NotificationCenter.default.addObserver(self, selector: #selector(cloudStatusChanged),
                                               name: CollectionFolderCloudSync.statusChanged, object: nil)
        reloadContent()
        refreshCacheSize()
        refreshAccountState()
        refreshPushAuthorizationStatus()
        // 字号在下一级页面里调整，返回前整表按新字号重排。
        NotificationCenter.default.addObserver(
            self, selector: #selector(appTextSizeDidChange),
            name: AppTextSizeSettings.didChangeNotification, object: nil
        )
    }

    @objc private func appTextSizeDidChange() {
        reloadContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 在转场开始前刷新并布局完；否则新行会按估算高度出现，在推入动画里滑到正位，看起来在跳
        UIView.performWithoutAnimation {
            reloadContent()
            tableView.layoutIfNeeded()
        }
        // 账号管理里可以登录、切换或退出，返回时要重新读取登录状态
        refreshAccountState()
        refreshPushAuthorizationStatus()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 分组

    /// 只保留有内容的分组；未登录且没有已保存账号时，账号和退出登录不占位。
    /// 登录和账号状态随时会变，分组和行必须一起缓存、和表格刷新同步更新，否则单行刷新时数量对不上会崩溃。
    private func reloadContent() {
        visibleSections = Section.allCases
            .map { (section: $0, rows: currentRows(in: $0)) }
            .filter { $0.rows.isEmpty == false }
        tableView.reloadData()
    }

    /// 只供 reloadContent 使用；表格数据源一律读 visibleSections。
    private func currentRows(in section: Section) -> [Row] {
        switch section {
        case .account:
            return isLoggedIn || accountVaultStore.accounts.isEmpty == false ? [.accountManagement] : []
        case .display:
            return [.appearance, .textSize, .navigationLayout, .language]
        case .browsing:
            return [.home, .postsAndMessages]
        case .alerts:
            return [.pushNotification, .autoCheckIn]
        case .services:
            return [.nodeImage, .collectionCloud, .cache]
        case .other:
            return [.debug, .about]
        case .logout:
            return isLoggedIn ? [.logout] : []
        }
    }

    private func section(at index: Int) -> Section? {
        visibleSections.indices.contains(index) ? visibleSections[index].section : nil
    }

    private func row(at indexPath: IndexPath) -> Row? {
        guard visibleSections.indices.contains(indexPath.section) else { return nil }
        let rows = visibleSections[indexPath.section].rows
        return rows.indices.contains(indexPath.row) ? rows[indexPath.row] : nil
    }

    private func reloadRow(_ row: Row) {
        for (sectionIndex, item) in visibleSections.enumerated() {
            guard let rowIndex = item.rows.firstIndex(of: row) else { continue }
            tableView.reloadRows(at: [IndexPath(row: rowIndex, section: sectionIndex)], with: .none)
            return
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        visibleSections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleSections.indices.contains(section) ? visibleSections[section].rows.count : 0
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch self.section(at: section) {
        case .account:
            return SettingsL10n.text("账号")
        case .display:
            return SettingsL10n.text("显示")
        case .browsing:
            return SettingsL10n.text("浏览")
        case .alerts:
            return SettingsL10n.text("通知与签到")
        case .services:
            return SettingsL10n.text("数据与服务")
        case .other:
            return SettingsL10n.text("其他")
        case .logout, .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch self.section(at: section) {
        case .alerts:
            return SettingsL10n.text("自动签到只在打开 App 时进行，App 关闭或在后台时不会签到。")
        case .services where CollectionFolderCloudSync.shared.isCloudSupported:
            return UserContentL10n.text("更换 iCloud 账号后，本机分类会合入新账号。")
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let row = row(at: indexPath) else { return UITableViewCell() }
        let cell = makeCell(for: row)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(for row: Row) -> UITableViewCell {
        switch row {
        case .accountManagement:
            let count = accountVaultStore.accounts.count
            return SettingsCells.disclosure(
                AccountsL10n.text("账号管理"),
                value: count > 0 ? AccountsL10n.format("%d 个账号", count) : AccountsL10n.text("未保存"),
                symbol: "person.2",
                identifier: "settings-account-management-cell"
            )
        case .appearance:
            return SettingsCells.disclosure(
                NSLocalizedString("appearance.title", comment: ""),
                value: AppAppearance.saved().title,
                symbol: "circle.lefthalf.filled",
                identifier: "settings-appearance-cell"
            )
        case .textSize:
            return SettingsCells.disclosure(
                SettingsL10n.text("字体大小"),
                value: textSizeSettings.displayText,
                symbol: "textformat.size",
                identifier: "settings-text-size-cell"
            )
        case .navigationLayout:
            return SettingsCells.disclosure(
                SettingsL10n.text("界面布局"),
                value: AppNavigationLayoutSettings.shared.layout.title,
                symbol: "rectangle.split.3x1",
                identifier: "settings-navigation-layout-cell"
            )
        case .language:
            return SettingsCells.disclosure(
                SettingsL10n.text("语言"),
                value: AppLanguage.saved().title,
                symbol: "globe",
                identifier: "settings-language-cell"
            )
        case .home:
            return SettingsCells.disclosure(
                SettingsL10n.text("首页"),
                symbol: "house",
                identifier: "settings-home-cell"
            )
        case .postsAndMessages:
            return SettingsCells.disclosure(
                SettingsL10n.text("帖子与私信"),
                symbol: "text.bubble",
                identifier: "settings-posts-messages-cell"
            )
        case .pushNotification:
            return SettingsCells.disclosure(
                PushNotificationSettingsCopy.title,
                value: PushNotificationSettingsCopy.listSummary(for: pushAuthorizationStatus),
                symbol: "bell",
                identifier: "settings-push-notification-cell"
            )
        case .autoCheckIn:
            return SettingsCells.disclosure(
                SettingsL10n.text("自动签到 Beta"),
                value: autoCheckInSummaryProvider(),
                symbol: "checkmark.circle",
                identifier: "settings-auto-check-in-cell"
            )
        case .nodeImage:
            // photo.badge.plus 从 iOS 17 起才有
            let symbol: String
            if #available(iOS 17, *) { symbol = "photo.badge.plus" } else { symbol = "photo" }
            return SettingsCells.disclosure(
                SettingsL10n.text("NodeImage 图床"),
                value: SettingsL10n.text(hasNodeImageAuthorization ? "已授权" : "未授权"),
                symbol: symbol,
                identifier: "settings-nodeimage-authorization-cell"
            )
        case .collectionCloud:
            return collectionCloudCell()
        case .cache:
            return SettingsCells.disclosure(
                SettingsL10n.text("缓存管理"),
                value: cacheDetailText,
                symbol: "internaldrive",
                identifier: "settings-clear-cache-cell"
            )
        case .debug:
            return SettingsCells.disclosure(
                SettingsL10n.text("调试"),
                symbol: "hammer",
                identifier: "settings-debug-cell"
            )
        case .about:
            return SettingsCells.disclosure(
                SettingsL10n.text("关于"),
                symbol: "info.circle",
                identifier: "settings-about-cell"
            )
        case .logout:
            return logoutCell()
        }
    }

    private func collectionCloudCell() -> UITableViewCell {
        let sync = CollectionFolderCloudSync.shared
        let supported = sync.isCloudSupported
        return SettingsCells.toggle(
            UserContentL10n.text("iCloud 同步收藏分类"),
            detail: supported ? sync.status : UserContentL10n.text("此构建未启用 iCloud"),
            symbol: "icloud",
            isOn: sync.enabled,
            isEnabled: supported,
            identifier: "settings-collection-cloud-cell",
            switchIdentifier: "collection-cloud-switch"
        ) { sync.setEnabled($0) }
    }

    private func logoutCell() -> UITableViewCell {
        let cell = SettingsCells.make(
            SettingsL10n.text(isLoggingOut ? "正在退出登录..." : "退出登录"),
            symbol: nil,
            identifier: "settings-logout-cell"
        )
        if var content = cell.contentConfiguration as? UIListContentConfiguration {
            content.textProperties.color = .systemRed
            content.textProperties.alignment = .center
            cell.contentConfiguration = content
        }
        cell.selectionStyle = isLoggingOut ? .none : .default
        cell.isUserInteractionEnabled = !isLoggingOut
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch row(at: indexPath) {
        case .accountManagement:
            push(AccountManagementViewController(vaultStore: accountVaultStore))
        case .appearance:
            push(AppearanceSettingsViewController(imageDimmingSettings: imageDimmingSettings))
        case .textSize:
            push(SettingsTextSizeViewController(textSizeSettings: textSizeSettings))
        case .navigationLayout:
            push(LayoutChooserViewController(mode: .settings))
        case .language:
            push(LanguageSettingsViewController())
        case .home:
            push(SettingsHomeViewController(
                searchEntrySettings: searchEntrySettings,
                sortPreferenceStore: sortPreferenceStore,
                categoryPreferenceStore: categoryPreferenceStore,
                specialFollowKeywordStore: specialFollowKeywordStore
            ))
        case .postsAndMessages:
            push(SettingsPostsMessagesViewController(
                signatureDisplaySettings: signatureDisplaySettings,
                replyPaginationSettings: replyPaginationSettings,
                peerReadSettings: peerReadSettings
            ))
        case .pushNotification:
            push(PushNotificationSettingsViewController())
        case .autoCheckIn:
            push(autoCheckInSettingsViewControllerFactory())
        case .nodeImage:
            handleNodeImageAuthorizationSelection()
        case .cache:
            push(StorageAnalysisViewController(
                cacheManager: cacheManager,
                confirmsActionsImmediately: confirmsActionsImmediately,
                onCacheCleared: { [weak self] in self?.refreshCacheSize() }
            ))
        case .debug:
            push(SettingsDebugViewController(onLogFile: onLogFile, onDetailTest: onDetailTest))
        case .about:
            push(SettingsAboutViewController(buildInfo: buildInfo))
        case .logout:
            guard isLoggedIn else { return }
            confirmLogout()
        case .collectionCloud, .none:
            break
        }
    }

    private func push(_ viewController: UIViewController) {
        navigationController?.pushViewController(viewController, animated: true)
    }

    @objc private func cloudStatusChanged() {
        reloadRow(.collectionCloud)
    }

    private var cacheDetailText: String {
        guard let cacheByteSize else {
            return SettingsL10n.text("计算中")
        }
        return ByteCountFormatter.string(fromByteCount: Int64(cacheByteSize), countStyle: .file)
    }

    private var hasNodeImageAuthorization: Bool {
        nodeImageAPIKeyStore.apiKey()?.isEmpty == false
    }

    private func refreshCacheSize() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            cacheByteSize = await cacheManager.cacheByteSize()
            reloadRow(.cache)
        }
    }

    private func refreshPushAuthorizationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            pushAuthorizationStatus = await pushAuthorizationStatusProvider()
            reloadRow(.pushNotification)
        }
    }

    private func refreshAccountState() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await currentAccountStore.snapshot()
            let loggedIn = snapshot?.account.isLoggedIn == true
            guard loggedIn != isLoggedIn else { return }
            isLoggedIn = loggedIn
            reloadContent()
        }
    }

    private func handleNodeImageAuthorizationSelection() {
        if hasNodeImageAuthorization {
            confirmCancelNodeImageAuthorization()
        } else {
            presentNodeImageAuthorization()
        }
    }

    private func confirmCancelNodeImageAuthorization() {
        guard !confirmsActionsImmediately else {
            performCancelNodeImageAuthorization()
            return
        }

        let alert = UIAlertController(
            title: SettingsL10n.text("取消 NodeImage 授权"),
            message: SettingsL10n.text("将清除本机保存的 NodeImage API Key，不会退出 NodeSeek。"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: SettingsL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: SettingsL10n.text("取消授权"), style: .destructive) { [weak self] _ in
            self?.performCancelNodeImageAuthorization()
        })
        present(alert, animated: true)
    }

    private func performCancelNodeImageAuthorization() {
        nodeImageAPIKeyStore.clear()
        reloadRow(.nodeImage)
        showAlert(title: SettingsL10n.text("已取消 NodeImage 授权"), message: SettingsL10n.text("之后上传图片时需要重新授权。"))
    }

    private func presentNodeImageAuthorization() {
        nodeImageAuthorizationPresenter.presentAuthorization(from: self) { [weak self] apiKey in
            guard let self else { return }
            nodeImageAPIKeyStore.save(apiKey: apiKey)
            reloadRow(.nodeImage)
        }
    }

    private func confirmLogout() {
        guard !isLoggingOut else { return }
        guard !confirmsActionsImmediately else {
            performLogout()
            return
        }

        let alert = UIAlertController(
            title: SettingsL10n.text("退出登录"),
            message: SettingsL10n.text("将清除 NodeSeek 登录 Cookie 和本地账号状态。"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: SettingsL10n.text("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: SettingsL10n.text("退出登录"), style: .destructive) { [weak self] _ in
            self?.performLogout()
        })
        present(alert, animated: true)
    }

    private func performLogout() {
        isLoggingOut = true
        reloadRow(.logout)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await sessionManager.logout()
            isLoggingOut = false
            isLoggedIn = false
            reloadContent()
            onLogout()
            navigationController?.popViewController(animated: true)
        }
    }

    private func showAlert(title: String, message: String) {
        guard !confirmsActionsImmediately else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: SettingsL10n.text("确定"), style: .default))
        present(alert, animated: true)
    }
}

final class SettingsTextSizeViewController: UITableViewController {
    private enum Row: Int, CaseIterable {
        case adjustment
        case preview
    }

    private let textSizeSettings: AppTextSizeSettings

    init(textSizeSettings: AppTextSizeSettings = .shared) {
        self.textSizeSettings = textSizeSettings
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = SettingsL10n.text("字体大小")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.accessibilityIdentifier = "settings-text-size-table-view"
        tableView.register(
            SettingsTextSizeAdjustmentCell.self,
            forCellReuseIdentifier: "SettingsTextSizeAdjustmentCell"
        )
        tableView.register(
            SettingsTextSizePreviewCell.self,
            forCellReuseIdentifier: "SettingsTextSizePreviewCell"
        )
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Row.allCases.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Row(rawValue: indexPath.row) {
        case .adjustment:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: "SettingsTextSizeAdjustmentCell",
                for: indexPath
            ) as? SettingsTextSizeAdjustmentCell else {
                return UITableViewCell()
            }
            cell.configure(pointOffset: textSizeSettings.pointOffset)
            cell.onPointOffsetChanged = { [weak self] pointOffset in
                self?.updateTextSize(pointOffset: pointOffset)
            }

            return cell
        case .preview:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: "SettingsTextSizePreviewCell",
                for: indexPath
            ) as? SettingsTextSizePreviewCell else {
                return UITableViewCell()
            }
            cell.configure(pointOffset: textSizeSettings.pointOffset)
            return cell
        case .none:
            return UITableViewCell()
        }
    }

    private func updateTextSize(pointOffset: CGFloat) {
        textSizeSettings.setPointOffset(pointOffset)
        let previewIndexPath = IndexPath(row: Row.preview.rawValue, section: 0)
        if let previewCell = tableView.cellForRow(at: previewIndexPath) as? SettingsTextSizePreviewCell {
            previewCell.configure(pointOffset: textSizeSettings.pointOffset)
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        } else {
            tableView.reloadRows(at: [previewIndexPath], with: .none)
        }
    }
}

final class SettingsAboutViewController: UITableViewController {
    private enum Row: Int, CaseIterable {
        case appVersion
        case whatsNew
        case buildNumber
        case gitSHA
        case repository
        case workflow
        case githubURL
    }

    private let repositoryURL = URL(string: "https://github.com/tyrad/nodeseek")!
    private let buildInfo: SettingsBuildInfo
    private let rows: [Row]

    init(buildInfo: SettingsBuildInfo = SettingsBuildInfo(), showsWhatsNew: Bool = WhatsNewModule.hasContent) {
        self.buildInfo = buildInfo
        // 没有新功能内容时隐藏入口，避免点了没反应
        self.rows = Row.allCases.filter { showsWhatsNew || $0 != .whatsNew }
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = SettingsL10n.text("关于")
        tableView.accessibilityIdentifier = "settings-about-table-view"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        let row = rows.indices.contains(indexPath.row) ? rows[indexPath.row] : nil
        let usesSubtitle = row == .repository || row == .githubURL
        let cell = UITableViewCell(style: usesSubtitle ? .subtitle : .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.selectionStyle = .none
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = usesSubtitle ? 2 : 1
        switch row {
        case .appVersion:
            cell.textLabel?.text = AppL10n.text("版本")
            cell.detailTextLabel?.text = buildInfo.appVersion
            cell.accessibilityIdentifier = "settings-version-cell"
        case .whatsNew:
            cell.textLabel?.text = AppL10n.text("新功能")
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "settings-whats-new-cell"
        case .buildNumber:
            cell.textLabel?.text = "Build"
            cell.detailTextLabel?.text = buildInfo.buildNumber
            cell.accessibilityIdentifier = "settings-build-number-cell"
        case .gitSHA:
            cell.textLabel?.text = "Git"
            cell.detailTextLabel?.text = buildInfo.shortGitSHA
            cell.accessibilityIdentifier = "settings-git-sha-cell"
        case .repository:
            cell.textLabel?.text = AppL10n.text("仓库")
            cell.detailTextLabel?.text = repositoryURL.absoluteString
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "settings-github-repository-cell"
        case .workflow:
            cell.textLabel?.text = "Workflow"
            cell.detailTextLabel?.text = buildInfo.workflowDisplayText
            cell.accessoryType = buildInfo.githubRunURL == nil ? .none : .disclosureIndicator
            cell.selectionStyle = buildInfo.githubRunURL == nil ? .none : .default
            cell.accessibilityIdentifier = "settings-workflow-cell"
        case .githubURL:
            cell.textLabel?.text = "GitHub"
            cell.detailTextLabel?.text = buildInfo.githubRunURL?.absoluteString ?? AppL10n.text("未注入")
            cell.accessibilityIdentifier = "settings-github-run-url-cell"
        case .none:
            break
        }

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows.indices.contains(indexPath.row) ? rows[indexPath.row] : nil {
        case .whatsNew:
            guard let viewController = WhatsNewModule.makeViewController() else { return }
            present(viewController, animated: true)
        case .repository:
            UIApplication.shared.open(repositoryURL)
        case .workflow:
            guard let githubRunURL = buildInfo.githubRunURL else { return }
            UIApplication.shared.open(githubRunURL)
        case .appVersion, .buildNumber, .gitSHA, .githubURL, .none:
            return
        }
    }
}

final class SettingsDebugViewController: UITableViewController {
    private enum Row: Int, CaseIterable {
        case fileLogging
        case logFile
        case detailTest
        #if DEBUG
        case fiveFloorImage
        case debugLinks
        case cloneAccountForTesting
        #endif

        static var visibleRows: [Row] {
            var rows: [Row] = [.fileLogging, .logFile]
            #if DEBUG
            if NodeSeekDebugConfig.enablePostDetailTestEntry {
                rows.append(.detailTest)
                rows.append(.debugLinks)
                rows.append(.fiveFloorImage)
            }
            rows.append(.cloneAccountForTesting)
            #endif
            return rows
        }
    }

    private let onLogFile: @MainActor () -> Void
    private let onDetailTest: (@MainActor () -> Void)?

    init(
        onLogFile: @escaping @MainActor () -> Void = {},
        onDetailTest: (@MainActor () -> Void)? = nil
    ) {
        self.onLogFile = onLogFile
        self.onDetailTest = onDetailTest
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = SettingsL10n.text("调试")
        // 黑白主题：图标等跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "settings-debug-table-view"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Row.visibleRows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        switch Row.visibleRows[indexPath.row] {
        case .fileLogging:
            cell.textLabel?.text = AppL10n.text("记录日志")
            let loggingSwitch = UISwitch()
            loggingSwitch.isOn = NodeSeekDebugConfig.enableFileLogging
            loggingSwitch.accessibilityIdentifier = "settings-file-logging-switch"
            loggingSwitch.addTarget(self, action: #selector(fileLoggingSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = loggingSwitch
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "settings-file-logging-cell"
            return cell
        case .logFile:
            cell.textLabel?.text = AppL10n.text("日志文件")
            cell.imageView?.image = UIImage(systemName: "doc.text")
            cell.accessibilityIdentifier = "settings-log-file-cell"
        case .detailTest:
            cell.textLabel?.text = AppL10n.text("详情测试")
            cell.imageView?.image = UIImage(systemName: "doc.text.magnifyingglass")
            cell.accessibilityIdentifier = "settings-detail-test-cell"
        #if DEBUG
        case .fiveFloorImage:
            cell.textLabel?.text = DetailListStrings.text("debug-five-floor-image")
            cell.imageView?.image = UIImage(systemName: "photo")
            cell.accessibilityIdentifier = "settings-five-floor-image-cell"
        case .debugLinks:
            cell.textLabel?.text = AppL10n.text("调试链接")
            cell.imageView?.image = UIImage(systemName: "link")
            cell.accessibilityIdentifier = "settings-debug-links-cell"
        case .cloneAccountForTesting:
            cell.textLabel?.text = AppL10n.text("克隆当前账号为测试分身")
            cell.imageView?.image = UIImage(systemName: "person.2.badge.gearshape")
            cell.accessibilityIdentifier = "settings-clone-account-cell"
        #endif
        }
        cell.accessoryType = .disclosureIndicator

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Row.visibleRows[indexPath.row] {
        case .fileLogging:
            break
        case .logFile:
            onLogFile()
        case .detailTest:
            guard let onDetailTest else { return }
            onDetailTest()
        #if DEBUG
        case .fiveFloorImage:
            navigationController?.pushViewController(FiveFloorImageDebugInteractor.makeViewController(), animated: true)
        case .debugLinks:
            guard NodeSeekDebugConfig.enablePostDetailTestEntry else { return }
            navigationController?.pushViewController(PostDetailDebugLinksViewController(), animated: true)
        case .cloneAccountForTesting:
            AccountsModule.cloneActiveAccountForTesting(in: self)
        #endif
        }
    }

    @objc private func fileLoggingSwitchChanged(_ sender: UISwitch) {
        NodeSeekDebugConfig.enableFileLogging = sender.isOn
    }
}

#if DEBUG
final class PostDetailDebugLinksViewController: UITableViewController {
    private let links: [PostDetailDebugLink]
    private let onSelectTarget: @MainActor (PostDetailTestTarget, UIViewController) -> Void

    init(
        links: [PostDetailDebugLink] = PostDetailDebugLink.allCases,
        onSelectTarget: (@MainActor (PostDetailTestTarget, UIViewController) -> Void)? = nil
    ) {
        self.links = links
        self.onSelectTarget = onSelectTarget ?? { target, viewController in
            let detailViewController = PostDetailRouter.createModule(
                post: target.post,
                page: target.page,
                initialAnchorID: target.anchorID
            )
            viewController.navigationController?.pushViewController(detailViewController, animated: true)
        }
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = AppL10n.text("调试链接")
        tableView.accessibilityIdentifier = "post-detail-debug-links-table-view"
        var actions = [UIAction(title: "TextKit") { [weak self] _ in
            self?.navigationController?.pushViewController(DetailMarkdownPrototypeController.demo(), animated: true)
        }]
        let targets = ["1067722", "917518"] + links.compactMap { $0.target?.post.id }
        for id in targets {
            actions.append(UIAction(title: "#\(id)") { [weak self] _ in
                Task { await self?.openPrototypePost(id) }
            })
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "TextKit", image: nil, primaryAction: nil, menu: UIMenu(children: actions))
    }

    private func showPrototype(id: String, source: DetailFloorSource) {
        let page = DetailMarkdownPrototypeController(id: id, source: source)
        navigationController?.pushViewController(page, animated: true)
    }

    private func openPrototypePost(_ id: String) async {
        do {
            switch try await NodeSeekService().loadPostDetail(postID: id) {
            case .value(let detail):
                let chooser = UIAlertController(title: detail.title, message: nil, preferredStyle: .actionSheet)
                let floors = [("#0", id, DetailFloorSource(post: detail))] + detail.comments.map {
                    ($0.floorText ?? $0.id, $0.id, DetailFloorSource(comment: $0))
                }
                for (label, floor, source) in floors {
                    chooser.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in self?.showPrototype(id: floor, source: source) })
                }
                chooser.addAction(UIAlertAction(title: NSLocalizedString("cancel", tableName: "DetailPrototype", comment: ""), style: .cancel))
                chooser.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
                present(chooser, animated: true)
            case .challenge(let challenge): showPrototypeError(challenge.logDescription)
            }
        } catch { showPrototypeError(error.localizedDescription) }
    }

    private func showPrototypeError(_ message: String) {
        let alert = UIAlertController(title: "TextKit", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("close", tableName: "DetailPrototype", comment: ""), style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        links.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        let link = links[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = link.title
        cell.detailTextLabel?.text = link.url.absoluteString
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "post-detail-debug-link-cell-\(indexPath.row)"

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let target = links[indexPath.row].target else { return }
        onSelectTarget(target, self)
    }
}
#endif
