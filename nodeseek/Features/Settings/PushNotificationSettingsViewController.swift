import UIKit
import UserNotifications

enum PushNotificationL10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, comment: "Push notification settings")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: arguments)
    }
}

enum PushNotificationSettingsCopy {
    static let nsApnsRepositoryURL = URL(string: "https://github.com/tyrad/ns-apns")!
    static var title: String { PushNotificationL10n.text("push.settings.title") }
    static let nsApnsGuideURL = nsApnsRepositoryURL.appendingPathComponent("blob/main/docs/deploy.md")
    static var setupSteps: String { PushNotificationL10n.text("push.settings.steps.body") }

    static func listSummary(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return PushNotificationL10n.text("push.settings.summary.notDetermined")
        case .denied:
            return PushNotificationL10n.text("push.settings.summary.denied")
        case .authorized, .provisional, .ephemeral:
            return PushNotificationL10n.text("push.settings.summary.enabled")
        @unknown default:
            return PushNotificationL10n.text("push.settings.summary.notDetermined")
        }
    }

    static func statusText(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return PushNotificationL10n.text("push.settings.status.notDetermined")
        case .denied:
            return PushNotificationL10n.text("push.settings.status.denied")
        case .authorized:
            return PushNotificationL10n.text("push.settings.status.authorized")
        case .provisional, .ephemeral:
            return PushNotificationL10n.text("push.settings.status.provisional")
        @unknown default:
            return PushNotificationL10n.text("push.settings.status.unknown")
        }
    }
}

/// 设置里的推送入口：点开才申请权限，并提供复制 device token。
final class PushNotificationSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case steps
        case nsApns
        case permission
        case token
        case diagnosis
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
    private let fetchTimeout: TimeInterval
    private var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var isRequestingAuthorization = false
    private var isFetchingToken = false
    private var awaitingLateFetchResult = false
    private var tokenBeforeFetch: String?
    private weak var progressToastView: UIView?
    private var fetchTimeoutWorkItem: DispatchWorkItem?
    #if DEBUG
    private(set) var lastToastMessageForTesting: String?
    #endif

    init(
        tokenStore: PushNotificationTokenStore = .shared,
        notificationCenter: UNUserNotificationCenter = .current(),
        application: UIApplication = .shared,
        authorizationStatusProvider: @escaping @MainActor () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        registerRemoteNotificationsAction: (@MainActor () -> Void)? = nil,
        fetchTimeout: TimeInterval = 40
    ) {
        self.tokenStore = tokenStore
        self.notificationCenter = notificationCenter
        self.application = application
        self.authorizationStatusProvider = authorizationStatusProvider
        self.registerRemoteNotificationsAction = registerRemoteNotificationsAction ?? {
            application.registerForRemoteNotifications()
        }
        self.fetchTimeout = fetchTimeout
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = UIColor.systemGroupedBackground
        title = PushNotificationSettingsCopy.title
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
        case .diagnosis:
            return 1
        case .none:
            return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .steps:
            return PushNotificationL10n.text("push.settings.section.steps")
        case .permission:
            return PushNotificationL10n.text("push.settings.section.permission")
        case .token:
            return PushNotificationL10n.text("push.settings.section.token")
        case .nsApns:
            return PushNotificationL10n.text("push.settings.section.nsApns")
        case .diagnosis, .none:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .steps:
            return nil
        case .permission:
            return PushNotificationL10n.text("push.settings.footer.permission")
        case .token:
            return PushNotificationL10n.text("push.settings.footer.token")
        case .nsApns:
            return PushNotificationL10n.text("push.settings.footer.nsApns")
        case .diagnosis, .none:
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
        case .diagnosis:
            return diagnosisCell()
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
        case .diagnosis:
            navigationController?.pushViewController(PushDiagnosisViewController(), animated: true)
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
            cell.textLabel?.text = PushNotificationL10n.text("push.settings.permission.status")
            cell.detailTextLabel?.text = statusText
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "push-notification-status-cell"
        case .enable:
            cell.textLabel?.text = PushNotificationL10n.text("push.settings.permission.enable")
            cell.detailTextLabel?.text = PushNotificationL10n.text("push.settings.permission.enable.detail")
            cell.imageView?.image = UIImage(systemName: "bell.badge")
            cell.accessibilityIdentifier = "push-notification-enable-cell"
        case .systemSettings:
            cell.textLabel?.text = PushNotificationL10n.text("push.settings.permission.openSettings")
            cell.detailTextLabel?.text = PushNotificationL10n.text("push.settings.permission.openSettings.detail")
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
            cell.textLabel?.text = PushNotificationL10n.text("push.settings.token.current")
            if isFetchingToken && tokenStore.deviceTokenHex == nil {
                cell.detailTextLabel?.text = PushNotificationL10n.text("push.settings.token.fetchingDetail")
            } else if let hex = tokenStore.deviceTokenHex {
                if let error = tokenStore.lastError {
                    let errorText = PushNotificationL10n.format("push.settings.token.fetchFailedFormat", error)
                    cell.detailTextLabel?.text = "\(hex)\n\(errorText)"
                } else {
                    cell.detailTextLabel?.text = hex
                }
                cell.detailTextLabel?.font = AppTypography.monospacedFont(basePointSize: 12)
            } else if let error = tokenStore.lastError {
                cell.detailTextLabel?.text = PushNotificationL10n.format("push.settings.token.fetchFailedFormat", error)
            } else {
                cell.detailTextLabel?.text = emptyTokenPlaceholderText()
            }
            if tokenStore.deviceTokenHex == nil {
                cell.detailTextLabel?.font = AppTypography.font(.footnote)
            }
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "push-notification-token-value-cell"
        case .fetch:
            cell.textLabel?.text = isFetchingToken
                ? PushNotificationL10n.text("push.settings.token.fetching")
                : PushNotificationL10n.text("push.settings.token.fetch")
            cell.detailTextLabel?.text = isFetchingToken
                ? PushNotificationL10n.text("push.settings.token.fetching.detail")
                : PushNotificationL10n.text("push.settings.token.fetch.detail")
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
            cell.textLabel?.text = PushNotificationL10n.text("push.settings.token.copy")
            cell.detailTextLabel?.text = hasToken
                ? PushNotificationL10n.text("push.settings.token.copy.detail")
                : PushNotificationL10n.text("push.settings.token.copy.empty")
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

    private func diagnosisCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.textColor = ReadingColors.text
        cell.textLabel?.text = PushNotificationL10n.text("push.diagnosis.title")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = PushNotificationL10n.text("push.diagnosis.entry.detail")
        cell.imageView?.image = UIImage(systemName: "stethoscope")
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "push-notification-diagnosis-cell"
        return cell
    }

    private var statusText: String {
        PushNotificationSettingsCopy.statusText(for: authorizationStatus)
    }

    private func emptyTokenPlaceholderText() -> String {
        switch authorizationStatus {
        case .notDetermined:
            return PushNotificationL10n.text("push.settings.token.empty.notDetermined")
        case .denied:
            return PushNotificationL10n.text("push.settings.token.empty.denied")
        case .authorized, .provisional, .ephemeral:
            return PushNotificationL10n.text("push.settings.token.empty.authorized")
        @unknown default:
            return PushNotificationL10n.text("push.settings.token.empty.notDetermined")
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
        guard !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        notificationCenter.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.handleAuthorizationRequestResult(granted: granted, error: error)
            }
        }
    }

    private func handleAuthorizationRequestResult(granted: Bool, error: Error?) {
        isRequestingAuthorization = false
        refreshAuthorizationStatus()
        if granted {
            authorizationStatus = .authorized
            beginFetchingToken()
        } else if let error {
            showToast(
                PushNotificationL10n.format("push.settings.toast.permissionFailedFormat", error.localizedDescription),
                style: .failure,
                duration: 3
            )
        } else {
            showToast(PushNotificationL10n.text("push.settings.toast.permissionDenied"), style: .info, duration: 2.5)
        }
    }

    private func fetchToken() {
        switch authorizationStatus {
        case .notDetermined:
            requestAuthorizationThenRegister()
        case .denied:
            openSystemSettings()
        default:
            if isFetchingToken {
                showToast(PushNotificationL10n.text("push.settings.toast.alreadyFetching"), style: .progress, duration: 4)
                return
            }
            beginFetchingToken()
        }
    }

    private func beginFetchingToken() {
        guard !isFetchingToken else { return }
        isFetchingToken = true
        awaitingLateFetchResult = false
        tokenBeforeFetch = tokenStore.deviceTokenHex
        reloadTokenSection()
        dismissProgressToast()
        progressToastView = showToast(
            PushNotificationL10n.text("push.settings.toast.fetching"),
            style: .progress,
            duration: fetchTimeout
        )

        fetchTimeoutWorkItem?.cancel()
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self, self.isFetchingToken else { return }
            self.isFetchingToken = false
            self.awaitingLateFetchResult = true
            self.dismissProgressToast()
            self.reloadTokenSection()
            self.showToast(PushNotificationL10n.text("push.settings.toast.timeout"), style: .info, duration: 3.5)
        }
        fetchTimeoutWorkItem = timeoutWork
        DispatchQueue.main.asyncAfter(deadline: .now() + fetchTimeout, execute: timeoutWork)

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
        #if DEBUG
        lastToastMessageForTesting = message
        #endif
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
        showToast(PushNotificationL10n.text("push.settings.toast.copied"), style: .success)
    }

    private func openNsApnsRepository() {
        application.open(PushNotificationSettingsCopy.nsApnsRepositoryURL)
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        application.open(url)
    }

    @objc private func tokenDidChange() {
        let shouldNotify = isFetchingToken || awaitingLateFetchResult
        isFetchingToken = false
        awaitingLateFetchResult = false
        fetchTimeoutWorkItem?.cancel()
        fetchTimeoutWorkItem = nil
        dismissProgressToast()
        reloadTokenSection()

        guard shouldNotify else { return }
        if let error = tokenStore.lastError {
            showToast(
                PushNotificationL10n.format("push.settings.toast.fetchFailedFormat", error),
                style: .failure,
                duration: 3.5
            )
        } else if let hex = tokenStore.deviceTokenHex {
            if tokenBeforeFetch == hex {
                showToast(PushNotificationL10n.text("push.settings.toast.refreshedSame"), style: .info)
            } else {
                showToast(PushNotificationL10n.text("push.settings.toast.updated"), style: .success)
            }
        }
        tokenBeforeFetch = nil
    }

    #if DEBUG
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
    #endif
}
