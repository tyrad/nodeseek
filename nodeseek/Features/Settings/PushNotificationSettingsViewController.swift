import UIKit
import UserNotifications

enum PushNotificationSettingsCopy {
    static let nsApnsRepositoryURL = URL(string: "https://github.com/tyrad/ns-apns")!
    static let setupSteps = """
    1. 使用 Telegram，并已绑定官方 Bot 接收通知
    2. 在本 App 开启推送通知
    3. 自行私有部署 ns-apns，步骤见下方仓库文档
    """

    static func listSummary(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "未开启"
        case .denied:
            return "系统已关闭"
        case .authorized, .provisional, .ephemeral:
            return "已开启"
        @unknown default:
            return "未开启"
        }
    }

    static func statusText(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "尚未开启"
        case .denied:
            return "已关闭"
        case .authorized:
            return "已开启"
        case .provisional, .ephemeral:
            return "临时开启"
        @unknown default:
            return "未知"
        }
    }
}

/// 设置里的推送入口：点开才申请权限，并提供复制 device token。
final class PushNotificationSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case steps
        case permission
        case token
        case nsApns
    }

    private enum PermissionRow: Int, CaseIterable {
        case status
        case enable
        case systemSettings
    }

    private enum TokenRow: Int, CaseIterable {
        case value
        case fetch
        case copy
    }

    private enum NsApnsRow: Int, CaseIterable {
        case github
    }

    private let tokenStore: PushNotificationTokenStore
    private let notificationCenter: UNUserNotificationCenter
    private let application: UIApplication
    private let authorizationStatusProvider: @MainActor () async -> UNAuthorizationStatus
    private let registerRemoteNotificationsAction: @MainActor () -> Void
    private var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var isFetchingToken = false
    private var tokenBeforeFetch: String?
    private weak var progressToastView: UIView?
    private var fetchTimeoutWorkItem: DispatchWorkItem?
    private(set) var lastToastMessageForTesting: String?

    init(
        tokenStore: PushNotificationTokenStore = .shared,
        notificationCenter: UNUserNotificationCenter = .current(),
        application: UIApplication = .shared,
        authorizationStatusProvider: @escaping @MainActor () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        registerRemoteNotificationsAction: (@MainActor () -> Void)? = nil
    ) {
        self.tokenStore = tokenStore
        self.notificationCenter = notificationCenter
        self.application = application
        self.authorizationStatusProvider = authorizationStatusProvider
        self.registerRemoteNotificationsAction = registerRemoteNotificationsAction ?? {
            application.registerForRemoteNotifications()
        }
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = "推送通知"
        // 黑白主题：图标等跟随 tableView 着色，不用系统蓝
        tableView.tintColor = .label
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 88
        tableView.accessibilityIdentifier = "push-notification-settings-table-view"
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(tokenDidChange),
            name: PushNotificationTokenStore.didChangeNotification,
            object: tokenStore
        )
        refreshAuthorizationStatus()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAuthorizationStatus()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dismissProgressToast()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .steps:
            return 1
        case .permission:
            return visiblePermissionRows().count
        case .token:
            return TokenRow.allCases.count
        case .nsApns:
            return NsApnsRow.allCases.count
        case .none:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .steps:
            return "使用步骤"
        case .permission:
            return "系统权限"
        case .token:
            return "Device Token"
        case .nsApns:
            return "ns-apns"
        case .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .steps:
            return nil
        case .permission:
            return "不会在打开本页时弹窗，只有点「开启通知」才会向系统申请。"
        case .token:
            return "复制后粘贴到 ns-apns 设置页的 Device Token。换机或重装后需要重新获取。"
        case .nsApns:
            return "本 App 不托管推送。部署完成后，把上方 Token 填进 ns-apns 设置页。"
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
        case .steps:
            return stepsCell()
        case .permission:
            return permissionCell(for: visiblePermissionRows()[indexPath.row])
        case .token:
            return tokenCell(for: TokenRow(rawValue: indexPath.row))
        case .nsApns:
            return nsApnsCell(for: NsApnsRow(rawValue: indexPath.row))
        case .none:
            return UITableViewCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .steps:
            break
        case .permission:
            switch visiblePermissionRows()[indexPath.row] {
            case .enable:
                requestAuthorizationThenRegister()
            case .systemSettings:
                openSystemSettings()
            case .status:
                break
            }
        case .token:
            switch TokenRow(rawValue: indexPath.row) {
            case .fetch:
                fetchToken()
            case .copy:
                copyToken()
            case .value, .none:
                break
            }
        case .nsApns:
            switch NsApnsRow(rawValue: indexPath.row) {
            case .github:
                openNsApnsRepository()
            case .none:
                break
            }
        case .none:
            break
        }
    }

    private func visiblePermissionRows() -> [PermissionRow] {
        var rows: [PermissionRow] = [.status]
        switch authorizationStatus {
        case .denied:
            rows.append(.systemSettings)
        case .authorized, .provisional, .ephemeral:
            break
        default:
            rows.append(.enable)
        }
        return rows
    }

    private func stepsCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = PushNotificationSettingsCopy.setupSteps
        cell.textLabel?.numberOfLines = 0
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "push-notification-setup-steps-cell"

        return cell
    }

    private func permissionCell(for row: PermissionRow) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 0
        switch row {
        case .status:
            cell.textLabel?.text = "当前状态"
            cell.detailTextLabel?.text = statusText
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "push-notification-status-cell"
        case .enable:
            cell.textLabel?.text = "开启通知"
            cell.detailTextLabel?.text = "允许显示横幅、声音和标记"
            cell.imageView?.image = UIImage(systemName: "bell.badge")
            cell.accessibilityIdentifier = "push-notification-enable-cell"
        case .systemSettings:
            cell.textLabel?.text = "前往系统设置"
            cell.detailTextLabel?.text = "通知已被关闭，需要在系统设置中重新打开"
            cell.imageView?.image = UIImage(systemName: "gear")
            cell.accessibilityIdentifier = "push-notification-system-settings-cell"
        }

        return cell
    }

    private func tokenCell(for row: TokenRow?) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 0
        switch row {
        case .value:
            cell.textLabel?.text = "当前 Token"
            if isFetchingToken && tokenStore.deviceTokenHex == nil {
                cell.detailTextLabel?.text = "正在向系统获取，首次可能需要十几秒…"
            } else if let hex = tokenStore.deviceTokenHex {
                cell.detailTextLabel?.text = hex
                cell.detailTextLabel?.font = AppTypography.monospacedFont(basePointSize: 12)
            } else if let error = tokenStore.lastError {
                cell.detailTextLabel?.text = "获取失败：\(error)"
            } else {
                cell.detailTextLabel?.text = emptyTokenPlaceholderText()
            }
            if tokenStore.deviceTokenHex == nil {
                cell.detailTextLabel?.font = AppTypography.font(.footnote)
            }
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "push-notification-token-value-cell"
        case .fetch:
            cell.textLabel?.text = isFetchingToken ? "正在获取 Token…" : "获取 Token"
            cell.detailTextLabel?.text = isFetchingToken
                ? "等待苹果推送服务返回，首次可能需要十几秒"
                : "注册本机，成功后显示在上方"
            cell.imageView?.image = UIImage(systemName: "arrow.down.circle")
            if isFetchingToken {
                let indicator = UIActivityIndicatorView(style: .medium)
                indicator.startAnimating()
                cell.accessoryView = indicator
            } else {
                cell.accessoryView = nil
            }
            cell.accessibilityIdentifier = "push-notification-fetch-token-cell"
        case .copy:
            let hasToken = tokenStore.deviceTokenHex != nil
            cell.textLabel?.text = "复制 Token"
            cell.detailTextLabel?.text = hasToken ? "复制到剪贴板" : "还没有可复制的内容"
            cell.imageView?.image = UIImage(systemName: "doc.on.doc")
            cell.selectionStyle = hasToken ? .default : .none
            cell.isUserInteractionEnabled = hasToken
            cell.accessibilityIdentifier = "push-notification-copy-token-cell"
        case .none:
            break
        }

        return cell
    }

    private func nsApnsCell(for row: NsApnsRow?) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        switch row {
        case .github:
            cell.textLabel?.text = "GitHub"
            cell.detailTextLabel?.text = PushNotificationSettingsCopy.nsApnsRepositoryURL.absoluteString
            cell.imageView?.image = UIImage(systemName: "link")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "push-notification-ns-apns-github-cell"
        case .none:
            break
        }

        return cell
    }

    private var statusText: String {
        PushNotificationSettingsCopy.statusText(for: authorizationStatus)
    }

    private func emptyTokenPlaceholderText() -> String {
        switch authorizationStatus {
        case .notDetermined:
            return "还没有，请先开启通知"
        case .denied:
            return "系统通知已关闭，请先在系统设置中开启"
        case .authorized, .provisional, .ephemeral:
            return "通知已开启，点击下方「获取 Token」向系统获取"
        @unknown default:
            return "还没有，请先开启通知"
        }
    }

    private func refreshAuthorizationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            authorizationStatus = await authorizationStatusProvider()
            tableView.reloadData()
        }
    }

    private func requestAuthorizationThenRegister() {
        notificationCenter.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.handleAuthorizationRequestResult(granted: granted, error: error)
            }
        }
    }

    private func handleAuthorizationRequestResult(granted: Bool, error: Error?) {
        refreshAuthorizationStatus()
        if granted {
            authorizationStatus = .authorized
            beginFetchingToken()
        } else if let error {
            showToast("通知权限申请失败：\(error.localizedDescription)", style: .failure, duration: 3)
        } else {
            showToast("未开启通知权限，可在系统设置中重新打开", style: .info, duration: 2.5)
        }
    }

    private func fetchToken() {
        switch authorizationStatus {
        case .notDetermined:
            requestAuthorizationThenRegister()
        case .denied:
            showToast("系统通知已关闭，正在前往系统设置", style: .info)
            openSystemSettings()
        default:
            if isFetchingToken {
                showToast("正在向系统获取 Token，首次可能需要十几秒，请稍候", style: .progress, duration: 4)
                return
            }
            beginFetchingToken()
        }
    }

    private func beginFetchingToken() {
        isFetchingToken = true
        tokenBeforeFetch = tokenStore.deviceTokenHex
        reloadTokenSection()
        dismissProgressToast()
        progressToastView = showToast("正在获取 Token，首次可能需要十几秒…", style: .progress, duration: 15)

        fetchTimeoutWorkItem?.cancel()
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self, self.isFetchingToken else { return }
            self.isFetchingToken = false
            self.dismissProgressToast()
            self.reloadTokenSection()
            self.showToast("系统暂未返回 Token，请检查网络后稍候或重试", style: .info, duration: 3.5)
        }
        fetchTimeoutWorkItem = timeoutWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 40, execute: timeoutWork)

        registerRemoteNotificationsAction()
    }

    private func dismissProgressToast() {
        if let toast = progressToastView {
            BottomToast.dismiss(toast)
            progressToastView = nil
        }
    }

    @discardableResult
    private func showToast(_ message: String, style: BottomToast.Style, duration: TimeInterval = 2) -> UIView {
        lastToastMessageForTesting = message
        return BottomToast.show(message, style: style, in: view, duration: duration)
    }

    private func reloadTokenSection() {
        guard isViewLoaded else { return }
        // 权限状态可能刚发生行数变化（如隐藏「开启通知」行），整表刷新避免 UITableView 局部更新行数不一致崩溃。
        tableView.reloadData()
    }

    private func copyToken() {
        guard let token = tokenStore.deviceTokenHex else { return }
        UIPasteboard.general.string = token
        showToast("已复制 Token，去 ns-apns 设置页粘贴即可", style: .success)
    }

    private func openNsApnsRepository() {
        application.open(PushNotificationSettingsCopy.nsApnsRepositoryURL)
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        application.open(url)
    }

    @objc private func tokenDidChange() {
        let wasFetching = isFetchingToken
        isFetchingToken = false
        fetchTimeoutWorkItem?.cancel()
        fetchTimeoutWorkItem = nil
        dismissProgressToast()
        reloadTokenSection()

        guard wasFetching else { return }
        if let error = tokenStore.lastError {
            showToast("获取 Token 失败：\(error)", style: .failure, duration: 3.5)
        } else if let hex = tokenStore.deviceTokenHex {
            if tokenBeforeFetch == hex {
                showToast("Token 已刷新（与当前一致）", style: .info)
            } else {
                showToast("已获取最新 Token", style: .success)
            }
        }
        tokenBeforeFetch = nil
    }

    func applyAuthorizationStatusForTesting(_ status: UNAuthorizationStatus) {
        authorizationStatus = status
        tableView.reloadData()
    }

    func triggerFetchTokenForTesting() {
        fetchToken()
    }

    func handleAuthorizationRequestResultForTesting(granted: Bool, error: Error? = nil) {
        handleAuthorizationRequestResult(granted: granted, error: error)
    }
}
