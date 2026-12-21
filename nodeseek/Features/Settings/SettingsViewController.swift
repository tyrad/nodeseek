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
            appVersion: Self.stringValue(info["CFBundleShortVersionString"]) ?? "未知",
            buildNumber: Self.stringValue(info["CFBundleVersion"]) ?? "未知",
            gitSHA: Self.stringValue(info["Build Git SHA"]),
            workflowName: Self.stringValue(info["Build Workflow"]),
            githubRunID: Self.stringValue(info["Build GitHub Run ID"]),
            githubRunURL: Self.urlValue(info["Build GitHub Run URL"])
        )
    }

    var shortGitSHA: String {
        guard let gitSHA, gitSHA.isEmpty == false else {
            return "未注入"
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
            return "本地构建"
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
    private enum Section: Int, CaseIterable {
        case reading
        case features
        case notifications
        case storage
        case debug
        case about
        case account
    }

    private enum ReadingRow: Int, CaseIterable {
        case navigationLayout
        case categoryPreferences
        case homeSearchEntry
        case sortPreferences
        case textSize
        case signatureDisplay
        case replyPagination
        case appearance
        case imageDimming
        // 仅在开启变暗后显示，必须保持在最后一行。
        case imageDimmingLevel
    }

    private enum FeatureRow: Int, CaseIterable {
        case nodeImage
        case specialFollow
        case autoCheckIn
        case collectionCloud
        case directMessagePeerUnread
    }

    private enum NotificationRow: Int, CaseIterable {
        case pushNotification
    }

    private enum AccountRow: Int, CaseIterable {
        case management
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
        title = "设置"
        // 黑白主题：图标等跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.accessibilityIdentifier = "settings-table-view"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SettingsCell")
        NotificationCenter.default.addObserver(self, selector: #selector(cloudStatusChanged),
                                               name: CollectionFolderCloudSync.statusChanged, object: nil)
        refreshCacheSize()
        refreshAccountState()
        refreshPushAuthorizationStatus()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(specialFollowKeywordsDidChange(_:)),
            name: SpecialFollowKeywordStore.didChangeNotification,
            object: specialFollowKeywordStore
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(postCategoryPreferencesDidChange(_:)),
            name: PostCategoryPreferenceStore.didChangeNotification,
            object: categoryPreferenceStore
        )
        // 字号在下一级页面里调整，返回前整表按新字号重排。
        NotificationCenter.default.addObserver(
            self, selector: #selector(appTextSizeDidChange),
            name: AppTextSizeSettings.didChangeNotification, object: nil
        )
    }

    @objc private func appTextSizeDidChange() {
        tableView.reloadData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 在转场开始前刷新并布局完；否则新行会按估算高度出现，在推入动画里滑到正位，看起来在跳
        UIView.performWithoutAnimation {
            tableView.reloadSections(
                IndexSet([Section.reading.rawValue, Section.features.rawValue]),
                with: .none
            )
            tableView.layoutIfNeeded()
        }
        refreshPushAuthorizationStatus()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .reading:
            return ReadingRow.allCases.count - (imageDimmingSettings.isEnabled ? 0 : 1)
        case .features:
            return FeatureRow.allCases.count
        case .notifications:
            return NotificationRow.allCases.count
        case .storage:
            return 1
        case .debug:
            return 1
        case .about:
            return 1
        case .account:
            return visibleAccountRows.count
        case .none:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .reading:
            return "阅读"
        case .features:
            return "功能"
        case .notifications:
            return "通知"
        case .storage:
            return "存储"
        case .debug:
            return nil
        case .about:
            return nil
        case .account:
            return visibleAccountRows.isEmpty ? nil : "账号"
        case .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(tableView, at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func makeCell(_ tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .reading:
            return readingCell(for: indexPath)
        case .features:
            return featureCell(for: indexPath)
        case .notifications:
            return notificationCell(for: indexPath)
        case .storage:
            return cacheCell(for: indexPath)
        case .debug:
            return debugEntryCell(for: indexPath)
        case .about:
            return aboutCell(for: indexPath)
        case .account:
            let rows = visibleAccountRows
            guard rows.indices.contains(indexPath.row) else { return UITableViewCell() }
            switch rows[indexPath.row] {
            case .management:
                return accountManagementCell(for: indexPath)
            case .logout:
                return logoutCell(for: indexPath)
            }
        case .none:
            return UITableViewCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .reading:
            handleReadingSelection(at: indexPath)
        case .features:
            handleFeatureSelection(at: indexPath)
        case .notifications:
            handleNotificationSelection(at: indexPath)
        case .storage:
            showStorageAnalysis()
        case .debug:
            showDebugSettings()
        case .about:
            showAboutSettings()
        case .account:
            let rows = visibleAccountRows
            guard rows.indices.contains(indexPath.row) else { return }
            switch rows[indexPath.row] {
            case .management:
                navigationController?.pushViewController(AccountManagementViewController(vaultStore: accountVaultStore), animated: true)
            case .logout:
                guard isLoggedIn else { return }
                confirmLogout()
            }
        case .none:
            break
        }
    }

    private var visibleAccountRows: [AccountRow] {
        var rows: [AccountRow] = []
        if isLoggedIn || accountVaultStore.accounts.isEmpty == false {
            rows.append(.management)
        }
        if isLoggedIn {
            rows.append(.logout)
        }
        return rows
    }

    private func cacheCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "缓存管理"
        cell.detailTextLabel?.text = cacheDetailText
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-clear-cache-cell"

        return cell
    }

    private func readingCell(for indexPath: IndexPath) -> UITableViewCell {
        switch ReadingRow(rawValue: indexPath.row) {
        case .navigationLayout:
            return navigationLayoutCell()
        case .categoryPreferences:
            return categoryPreferencesCell(for: indexPath)
        case .homeSearchEntry:
            return homeSearchEntryCell(for: indexPath)
        case .sortPreferences:
            return sortPreferencesCell()
        case .textSize:
            return textSizeCell(for: indexPath)
        case .signatureDisplay:
            return signatureDisplayCell(for: indexPath)
        case .replyPagination:
            return replyPaginationCell()
        case .appearance:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            content.text = NSLocalizedString("appearance.title", comment: "")
            content.secondaryText = AppAppearance.saved().title
            content.image = UIImage(systemName: "circle.lefthalf.filled")
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "settings-appearance-cell"
            return cell
        case .imageDimming:
            return imageDimmingCell()
        case .imageDimmingLevel:
            return imageDimmingLevelCell()
        case .none:
            return UITableViewCell()
        }
    }

    private func featureCell(for indexPath: IndexPath) -> UITableViewCell {
        switch FeatureRow(rawValue: indexPath.row) {
        case .nodeImage:
            return nodeImageAuthorizationCell(for: indexPath)
        case .specialFollow:
            return specialFollowCell(for: indexPath)
        case .autoCheckIn:
            return autoCheckInCell(for: indexPath)
        case .collectionCloud:
            return collectionCloudCell()
        case .directMessagePeerUnread:
            return peerUnreadCell()
        case .none:
            return UITableViewCell()
        }
    }

    private func collectionCloudCell() -> UITableViewCell {
        let sync = CollectionFolderCloudSync.shared
        let supported = sync.isCloudSupported
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = UserContentL10n.text("iCloud 同步收藏分类")
        if supported {
            content.secondaryText = [UserContentL10n.text("更换 iCloud 账号后，本机分类会合入新账号。"), sync.status].compactMap { $0 }.joined(separator: "\n")
        } else {
            content.secondaryText = UserContentL10n.text("此构建未启用 iCloud")
        }
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        let toggle = UISwitch()
        toggle.isOn = sync.enabled
        toggle.isEnabled = supported
        toggle.accessibilityLabel = content.text
        toggle.accessibilityIdentifier = "collection-cloud-switch"
        toggle.addAction(UIAction { [weak toggle] _ in
            if let toggle { sync.setEnabled(toggle.isOn) }
        }, for: .valueChanged)
        cell.accessoryView = toggle
        return cell
    }

    @objc private func cloudStatusChanged() {
        let index = IndexPath(row: FeatureRow.collectionCloud.rawValue, section: Section.features.rawValue)
        if tableView.indexPathsForVisibleRows?.contains(index) == true {
            tableView.reloadRows(at: [index], with: .none)
        }
    }

    private func notificationCell(for indexPath: IndexPath) -> UITableViewCell {
        switch NotificationRow(rawValue: indexPath.row) {
        case .pushNotification:
            return pushNotificationCell(for: indexPath)
        case .none:
            return UITableViewCell()
        }
    }

    private func nodeImageAuthorizationCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        if hasNodeImageAuthorization {
            cell.textLabel?.text = "取消 NodeImage 授权"
            cell.textLabel?.textColor = .systemRed
            cell.imageView?.image = UIImage(systemName: "xmark.circle")
            cell.imageView?.tintColor = .systemRed
            cell.accessoryType = .none
        } else {
            cell.textLabel?.text = "NodeImage 授权"
            cell.imageView?.image = UIImage(systemName: "photo.badge.plus")
            cell.accessoryType = .disclosureIndicator
        }
        cell.accessibilityIdentifier = "settings-nodeimage-authorization-cell"

        return cell
    }

    private func signatureDisplayCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "显示帖子签名"
        cell.imageView?.image = UIImage(systemName: "signature")
        let signatureSwitch = UISwitch()
        signatureSwitch.isOn = signatureDisplaySettings.showsSignatures
        signatureSwitch.accessibilityIdentifier = "settings-post-signature-switch"
        signatureSwitch.addTarget(self, action: #selector(signatureDisplaySwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = signatureSwitch
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-post-signature-cell"

        return cell
    }

    private func replyPaginationCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "主帖下方显示回复页码"
        cell.imageView?.image = UIImage(systemName: "list.number")
        let paginationSwitch = UISwitch()
        paginationSwitch.isOn = replyPaginationSettings.showsInlineBar
        paginationSwitch.accessibilityIdentifier = "settings-reply-pagination-switch"
        paginationSwitch.addTarget(self, action: #selector(replyPaginationSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = paginationSwitch
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-reply-pagination-cell"

        return cell
    }

    private func imageDimmingCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "深色模式图片变暗"
        cell.imageView?.image = UIImage(systemName: "moon")
        let dimmingSwitch = UISwitch()
        dimmingSwitch.isOn = imageDimmingSettings.isEnabled
        dimmingSwitch.accessibilityLabel = "深色模式图片变暗"
        dimmingSwitch.accessibilityIdentifier = "settings-image-dimming-switch"
        dimmingSwitch.addTarget(self, action: #selector(imageDimmingSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = dimmingSwitch
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-image-dimming-cell"

        return cell
    }

    private func imageDimmingLevelCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "变暗程度"
        let levels = DetailImageDimmingSettings.Level.allCases
        let control = UISegmentedControl(items: levels.map(\.title))
        control.selectedSegmentIndex = levels.firstIndex(of: imageDimmingSettings.level) ?? UISegmentedControl.noSegment
        control.accessibilityLabel = "变暗程度"
        control.accessibilityIdentifier = "settings-image-dimming-level-control"
        control.addTarget(self, action: #selector(imageDimmingLevelChanged(_:)), for: .valueChanged)
        control.sizeToFit()
        cell.accessoryView = control
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-image-dimming-level-cell"

        return cell
    }

    @objc private func imageDimmingSwitchChanged(_ sender: UISwitch) {
        imageDimmingSettings.setEnabled(sender.isOn)
        let levelIndexPath = IndexPath(row: ReadingRow.imageDimmingLevel.rawValue, section: Section.reading.rawValue)
        if sender.isOn {
            tableView.insertRows(at: [levelIndexPath], with: .fade)
        } else {
            tableView.deleteRows(at: [levelIndexPath], with: .fade)
        }
    }

    @objc private func imageDimmingLevelChanged(_ sender: UISegmentedControl) {
        let levels = DetailImageDimmingSettings.Level.allCases
        guard levels.indices.contains(sender.selectedSegmentIndex) else { return }
        imageDimmingSettings.setLevel(levels[sender.selectedSegmentIndex])
    }

    private func homeSearchEntryCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "首页搜索入口"
        cell.imageView?.image = UIImage(systemName: "magnifyingglass")
        let searchEntrySwitch = UISwitch()
        searchEntrySwitch.isOn = searchEntrySettings.showsTopSearchEntry
        searchEntrySwitch.accessibilityIdentifier = "settings-home-search-entry-switch"
        searchEntrySwitch.addTarget(self, action: #selector(homeSearchEntrySwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = searchEntrySwitch
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-home-search-entry-cell"

        return cell
    }

    private func sortPreferencesCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = NSLocalizedString("sort.title", tableName: "PostList", comment: "")
        cell.detailTextLabel?.text = sortPreferenceStore.sortMode.accessibilityTitle
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "arrow.up.arrow.down")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-post-list-sort-cell"
        return cell
    }

    private func navigationLayoutCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "界面布局"
        cell.detailTextLabel?.text = AppNavigationLayoutSettings.shared.layout.title
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "rectangle.split.3x1")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-navigation-layout-cell"

        return cell
    }

    private func categoryPreferencesCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "首页分类"
        cell.detailTextLabel?.text = categoryPreferenceDetailText
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        cell.imageView?.image = UIImage(systemName: "list.bullet.rectangle")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-post-category-preferences-cell"

        return cell
    }

    private func textSizeCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "字体大小"
        cell.detailTextLabel?.text = textSizeSettings.displayText
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "textformat.size")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-text-size-cell"

        return cell
    }

    private func specialFollowCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "特别关注"
        cell.detailTextLabel?.text = specialFollowDetailText
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        cell.imageView?.image = UIImage(systemName: "star.circle")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-special-follow-cell"

        return cell
    }

    private func autoCheckInCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "自动签到"
        cell.detailTextLabel?.text = "Beta · \(autoCheckInSummaryProvider())"
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "checkmark.circle")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-auto-check-in-cell"

        return cell
    }

    private func peerUnreadCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = DirectMessageL10n.text("私信显示对方未读")
        cell.textLabel?.numberOfLines = 0
        cell.imageView?.image = UIImage(systemName: "envelope.badge")
        let toggle = UISwitch()
        toggle.isOn = peerReadSettings.showsPeerUnread
        toggle.accessibilityLabel = cell.textLabel?.text
        toggle.accessibilityIdentifier = "settings-dm-peer-unread-switch"
        toggle.addTarget(self, action: #selector(peerUnreadSwitchChanged(_:)), for: .valueChanged)
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "settings-dm-peer-unread-cell"
        return cell
    }

    private func pushNotificationCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = PushNotificationSettingsCopy.title
        cell.detailTextLabel?.text = PushNotificationSettingsCopy.listSummary(for: pushAuthorizationStatus)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "bell")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-push-notification-cell"

        return cell
    }

    private func accountManagementCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = AccountsL10n.text("账号管理")
        let count = accountVaultStore.accounts.count
        cell.detailTextLabel?.text = count > 0
            ? AccountsL10n.format("%d 个账号", count)
            : AccountsL10n.text("未保存")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "person.2")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-account-management-cell"

        return cell
    }

    private func logoutCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = isLoggingOut ? "正在退出登录..." : "退出登录"
        cell.textLabel?.textColor = .systemRed
        cell.textLabel?.textAlignment = .center
        cell.selectionStyle = isLoggingOut ? .none : .default
        cell.isUserInteractionEnabled = !isLoggingOut
        cell.accessibilityIdentifier = "settings-logout-cell"

        return cell
    }

    private func aboutCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "关于"
        cell.imageView?.image = UIImage(systemName: "info.circle")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-about-cell"

        return cell
    }

    private func debugEntryCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = "调试"
        cell.imageView?.image = UIImage(systemName: "hammer")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings-debug-cell"

        return cell
    }

    private var cacheDetailText: String {
        guard let cacheByteSize else {
            return "计算中"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(cacheByteSize), countStyle: .file)
    }

    private var hasNodeImageAuthorization: Bool {
        nodeImageAPIKeyStore.apiKey()?.isEmpty == false
    }

    private var specialFollowDetailText: String {
        let count = specialFollowKeywordStore.count
        guard count > 0 else {
            return "帖子列表关键字高亮展示"
        }
        return "帖子列表关键字高亮展示 · \(count) 个"
    }

    private var categoryPreferenceDetailText: String {
        let visible = categoryPreferenceStore.visibleCategoryItems
        let hiddenCount = categoryPreferenceStore.hiddenCategoryItems.count
        guard hiddenCount == 0 else {
            return "显示 \(visible.count) 个，隐藏 \(hiddenCount) 个"
        }

        let prefix = visible.prefix(3).map(\.title).joined(separator: "、")
        if visible.count > 3 {
            return "\(prefix)等 \(visible.count) 个"
        }
        return prefix
    }

    private func refreshCacheSize() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            cacheByteSize = await cacheManager.cacheByteSize()
            tableView.reloadSections(IndexSet(integer: Section.storage.rawValue), with: .none)
        }
    }

    private func refreshPushAuthorizationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            pushAuthorizationStatus = await pushAuthorizationStatusProvider()
            tableView.reloadSections(IndexSet(integer: Section.notifications.rawValue), with: .none)
        }
    }

    private func refreshAccountState() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await currentAccountStore.snapshot()
            isLoggedIn = snapshot?.account.isLoggedIn == true
            tableView.reloadSections(IndexSet(integer: Section.account.rawValue), with: .none)
        }
    }

    private func handleFeatureSelection(at indexPath: IndexPath) {
        switch FeatureRow(rawValue: indexPath.row) {
        case .nodeImage:
            handleNodeImageAuthorizationSelection()
        case .specialFollow:
            showSpecialFollowKeywords()
        case .autoCheckIn:
            showAutoCheckInSettings()
        case .collectionCloud, .directMessagePeerUnread, .none:
            break
        }
    }

    private func handleNotificationSelection(at indexPath: IndexPath) {
        switch NotificationRow(rawValue: indexPath.row) {
        case .pushNotification:
            showPushNotificationSettings()
        case .none:
            break
        }
    }

    private func handleReadingSelection(at indexPath: IndexPath) {
        switch ReadingRow(rawValue: indexPath.row) {
        case .navigationLayout:
            navigationController?.pushViewController(LayoutChooserViewController(mode: .settings), animated: true)
        case .categoryPreferences:
            showPostCategoryPreferences()
        case .sortPreferences:
            navigationController?.pushViewController(
                PostListSortSettingsViewController(store: sortPreferenceStore),
                animated: true
            )
        case .textSize:
            showTextSizeSettings()
        case .appearance:
            navigationController?.pushViewController(AppearanceSettingsViewController(style: .insetGrouped), animated: true)
        case .homeSearchEntry, .signatureDisplay, .replyPagination, .imageDimming, .imageDimmingLevel, .none:
            break
        }
    }

    private func showStorageAnalysis() {
        let viewController = StorageAnalysisViewController(
            cacheManager: cacheManager,
            confirmsActionsImmediately: confirmsActionsImmediately,
            onCacheCleared: { [weak self] in self?.refreshCacheSize() }
        )
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func handleNodeImageAuthorizationSelection() {
        if hasNodeImageAuthorization {
            confirmCancelNodeImageAuthorization()
        } else {
            presentNodeImageAuthorization()
        }
    }

    private func showSpecialFollowKeywords() {
        let viewController = SpecialFollowKeywordsViewController(store: specialFollowKeywordStore)
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func showPostCategoryPreferences() {
        let viewController = PostCategoryPreferencesViewController(store: categoryPreferenceStore)
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func showTextSizeSettings() {
        let viewController = SettingsTextSizeViewController(textSizeSettings: textSizeSettings)
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func showAutoCheckInSettings() {
        navigationController?.pushViewController(autoCheckInSettingsViewControllerFactory(), animated: true)
    }

    private func showPushNotificationSettings() {
        navigationController?.pushViewController(PushNotificationSettingsViewController(), animated: true)
    }

    private func showAboutSettings() {
        let viewController = SettingsAboutViewController(buildInfo: buildInfo)
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func showDebugSettings() {
        let viewController = SettingsDebugViewController(
            onLogFile: onLogFile,
            onDetailTest: onDetailTest
        )
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func confirmCancelNodeImageAuthorization() {
        guard !confirmsActionsImmediately else {
            performCancelNodeImageAuthorization()
            return
        }

        let alert = UIAlertController(
            title: "取消 NodeImage 授权",
            message: "将清除本机保存的 NodeImage API Key，不会退出 NodeSeek。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "取消授权", style: .destructive) { [weak self] _ in
            self?.performCancelNodeImageAuthorization()
        })
        present(alert, animated: true)
    }

    private func performCancelNodeImageAuthorization() {
        nodeImageAPIKeyStore.clear()
        tableView.reloadSections(IndexSet(integer: Section.features.rawValue), with: .none)
        showAlert(title: "已取消 NodeImage 授权", message: "之后上传图片时需要重新授权。")
    }

    private func presentNodeImageAuthorization() {
        nodeImageAuthorizationPresenter.presentAuthorization(from: self) { [weak self] apiKey in
            guard let self else { return }
            nodeImageAPIKeyStore.save(apiKey: apiKey)
            tableView.reloadSections(IndexSet(integer: Section.features.rawValue), with: .none)
        }
    }

    private func confirmLogout() {
        guard !isLoggingOut else { return }
        guard !confirmsActionsImmediately else {
            performLogout()
            return
        }

        let alert = UIAlertController(
            title: "退出登录",
            message: "将清除 NodeSeek 登录 Cookie 和本地账号状态。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "退出登录", style: .destructive) { [weak self] _ in
            self?.performLogout()
        })
        present(alert, animated: true)
    }

    @objc private func peerUnreadSwitchChanged(_ sender: UISwitch) {
        peerReadSettings.setShowsPeerUnread(sender.isOn)
    }

    @objc private func signatureDisplaySwitchChanged(_ sender: UISwitch) {
        signatureDisplaySettings.setShowsSignatures(sender.isOn)
    }

    @objc private func replyPaginationSwitchChanged(_ sender: UISwitch) {
        replyPaginationSettings.setShowsInlineBar(sender.isOn)
    }

    @objc private func homeSearchEntrySwitchChanged(_ sender: UISwitch) {
        searchEntrySettings.setShowsTopSearchEntry(sender.isOn)
    }

    @objc private func specialFollowKeywordsDidChange(_ notification: Notification) {
        tableView.reloadSections(IndexSet(integer: Section.features.rawValue), with: .none)
    }

    @objc private func postCategoryPreferencesDidChange(_ notification: Notification) {
        let indexPath = IndexPath(row: ReadingRow.categoryPreferences.rawValue, section: Section.reading.rawValue)
        tableView.reloadRows(at: [indexPath], with: .none)
    }

    private func performLogout() {
        isLoggingOut = true
        tableView.reloadRows(at: [IndexPath(row: 0, section: Section.account.rawValue)], with: .none)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await sessionManager.logout()
            isLoggingOut = false
            isLoggedIn = false
            tableView.reloadSections(IndexSet(integer: Section.account.rawValue), with: .none)
            onLogout()
            navigationController?.popViewController(animated: true)
        }
    }

    private func showAlert(title: String, message: String) {
        guard !confirmsActionsImmediately else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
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
        title = "字体大小"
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
        title = "关于"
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
            cell.textLabel?.text = "版本"
            cell.detailTextLabel?.text = buildInfo.appVersion
            cell.accessibilityIdentifier = "settings-version-cell"
        case .whatsNew:
            cell.textLabel?.text = "新功能"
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
            cell.textLabel?.text = "仓库"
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
            cell.detailTextLabel?.text = buildInfo.githubRunURL?.absoluteString ?? "未注入"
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
        title = "调试"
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
            cell.textLabel?.text = "记录日志"
            let loggingSwitch = UISwitch()
            loggingSwitch.isOn = NodeSeekDebugConfig.enableFileLogging
            loggingSwitch.accessibilityIdentifier = "settings-file-logging-switch"
            loggingSwitch.addTarget(self, action: #selector(fileLoggingSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = loggingSwitch
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "settings-file-logging-cell"
            return cell
        case .logFile:
            cell.textLabel?.text = "日志文件"
            cell.imageView?.image = UIImage(systemName: "doc.text")
            cell.accessibilityIdentifier = "settings-log-file-cell"
        case .detailTest:
            cell.textLabel?.text = "详情测试"
            cell.imageView?.image = UIImage(systemName: "doc.text.magnifyingglass")
            cell.accessibilityIdentifier = "settings-detail-test-cell"
        #if DEBUG
        case .fiveFloorImage:
            cell.textLabel?.text = DetailListStrings.text("debug-five-floor-image")
            cell.imageView?.image = UIImage(systemName: "photo")
            cell.accessibilityIdentifier = "settings-five-floor-image-cell"
        case .debugLinks:
            cell.textLabel?.text = "调试链接"
            cell.imageView?.image = UIImage(systemName: "link")
            cell.accessibilityIdentifier = "settings-debug-links-cell"
        case .cloneAccountForTesting:
            cell.textLabel?.text = "克隆当前账号为测试分身"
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
        title = "调试链接"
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
