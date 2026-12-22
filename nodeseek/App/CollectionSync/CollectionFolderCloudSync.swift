import CloudKit
import UIKit

@MainActor
final class CollectionFolderCloudSync: NSObject {
    enum SigningStatus: String, Equatable {
        case unsignedBuild = "unsigned_build"
        case bundleIDMismatch = "bundle_id_mismatch"
        case invalidEmbeddedProfile = "invalid_embedded_profile"
        case missingCloudKitService = "missing_cloudkit_service"
        case missingContainerID = "missing_container_id"
        case missingCloudEnvironment = "missing_cloud_environment"
        case appGroupUnavailable = "app_group_unavailable"
        case profileReady = "profile_ready"
        case appStoreReady = "app_store_ready"
    }

    struct SigningAssessment: Equatable {
        let status: SigningStatus
        let hasEmbeddedProfile: Bool
        let environmentValues: [String]

        var isAllowed: Bool {
            status == .profileReady || status == .appStoreReady
        }
    }

    static let shared = CollectionFolderCloudSync()
    static let statusChanged = Notification.Name("CollectionFolderCloudSync.status")
    static let recordsChanged = Notification.Name("CollectionFolderCloudSync.records")
    static let officialBundleIdentifier = "com.mistj.nodeseek"
    static let containerIdentifier = "iCloud.com.mistj.nodeseek"
    private static let preference = "CollectionFolders.iCloudEnabled"

    static var signedForCloud: Bool { currentSigningAssessment().isAllowed }

    let store: CollectionFolderStore
    private let userDefaults: UserDefaults
    private let signingAssessmentProvider: @MainActor () -> SigningAssessment
    private lazy var cachedSigningAssessment: SigningAssessment = signingAssessmentProvider()
    private var checkedLegacyCloudOwner = false
    private let diagnosticsRecorder: @MainActor (Bool, SigningAssessment) -> Void
    private lazy var container = CKContainer(identifier: Self.containerIdentifier)
    private(set) var driver: FolderCloudDriver?
    private var needsAnotherPass = false
    private var retry: Task<Void, Never>?
    private var retryDelay: TimeInterval = 2
    private var requestedPushRegistration = false
    private var pushAppliedChanges = false
    private var pushCompletions: [(UIBackgroundFetchResult) -> Void] = []
    private var generation = UUID()
    private var connection: Task<Void, Never>?
    private(set) var status: String? {
        didSet { if oldValue != status { NotificationCenter.default.post(name: Self.statusChanged, object: self) } }
    }

    init(
        store: CollectionFolderStore = CollectionFolderStore(directory: CollectionFolderStore.defaultDirectory()),
        userDefaults: UserDefaults = .standard,
        signingAssessmentProvider: @escaping @MainActor () -> SigningAssessment = { CollectionFolderCloudSync.currentSigningAssessment() },
        diagnosticsRecorder: @escaping @MainActor (Bool, SigningAssessment) -> Void = { enabled, assessment in
            CrashReportService.setCloudSyncDiagnostics(
                enabled: enabled,
                status: assessment.status.rawValue,
                hasEmbeddedProfile: assessment.hasEmbeddedProfile,
                environments: assessment.environmentValues
            )
        }
    ) {
        self.store = store
        self.userDefaults = userDefaults
        self.signingAssessmentProvider = signingAssessmentProvider
        self.diagnosticsRecorder = diagnosticsRecorder
        super.init()
    }

    var signingAssessment: SigningAssessment {
        cachedSigningAssessment
    }

    var isCloudSupported: Bool {
        signingAssessment.isAllowed
    }

    var enabled: Bool {
        let assessment = signingAssessment
        guard assessment.isAllowed else { return false }
        if let stored = userDefaults.object(forKey: Self.preference) as? Bool {
            return stored
        }
        // 新装和未同步过的用户默认关闭；仅保留已成功绑定过 iCloud 账号的老用户同步状态，且只读盘检测一次。
        if !checkedLegacyCloudOwner {
            checkedLegacyCloudOwner = true
            if hasPreviouslySyncedCloudAccount {
                userDefaults.set(true, forKey: Self.preference)
                return true
            }
        }
        return false
    }

    private var hasPreviouslySyncedCloudAccount: Bool {
        guard let owner = try? store.snapshot().cloud?.owner else { return false }
        return !owner.isEmpty
    }

    func start() {
        let assessment = signingAssessment
        let active = enabled
        diagnosticsRecorder(active, assessment)
        guard assessment.isAllowed else {
            status = UserContentL10n.text("此构建未启用 iCloud")
            return
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(accountDidChange), name: .CKAccountChanged, object: nil)
        center.addObserver(self, selector: #selector(connectIfNeeded), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(localEdit(_:)), name: CollectionFolderStore.didEdit, object: nil)
        connectIfNeeded()
    }

    func setEnabled(_ enabled: Bool) {
        let assessment = signingAssessment
        guard !enabled || assessment.isAllowed else {
            userDefaults.set(false, forKey: Self.preference)
            disconnect()
            status = UserContentL10n.text("此构建未启用 iCloud")
            diagnosticsRecorder(false, assessment)
            return
        }
        userDefaults.set(enabled, forKey: Self.preference)
        disconnect()
        diagnosticsRecorder(enabled, assessment)
        do {
            try store.transaction { $0.cloud = nil }
            status = nil
            connectIfNeeded()
        } catch { fail(error) }
    }

    @objc nonisolated private func accountDidChange() {
        Task { @MainActor in reconnect() }
    }

    func reconnect() {
        disconnect()
        connectIfNeeded()
    }

    private func disconnect() {
        generation = UUID()
        connection?.cancel()
        connection = nil
        retry?.cancel()
        retry = nil
        needsAnotherPass = false
        if #available(iOS 17, *) { (driver as? ModernCollectionFolderCloudDriver)?.stop() }
        driver = nil
        finishPushes(.failed)
    }

    @objc private func connectIfNeeded() {
        let assessment = signingAssessment
        let active = enabled
        diagnosticsRecorder(active, assessment)
        guard assessment.isAllowed else {
            status = UserContentL10n.text("此构建未启用 iCloud")
            return
        }
        guard active else { return }
        if #available(iOS 17, *), driver != nil { return }
        if connection != nil {
            needsAnotherPass = true
            return
        }
        // 服务端要求的重试间隔内，本机编辑仍正常入队。
        guard retry == nil else { return }
        let session = generation
        connection = Task {
            defer {
                if generation == session {
                    connection = nil
                    if needsAnotherPass {
                        needsAnotherPass = false
                        connectIfNeeded()
                    }
                }
            }
            do {
                let account = try await container.accountStatus()
                guard generation == session else { return }
                guard account == .available else {
                    status = UserContentL10n.text(account == .noAccount ? "未登录 iCloud" : "iCloud 暂不可用")
                    finishPushes(.noData)
                    return
                }
                let owner = try await container.userRecordID().recordName
                guard generation == session else { return }
                let db = container.privateCloudDatabase
                if try store.snapshot().cloud?.owner != owner {
                    try store.transaction { $0.bindCloud(owner: owner) }
                }
                let current: FolderCloudDriver
                if #available(iOS 17, *) {
                    current = ModernCollectionFolderCloudDriver(service: self)
                } else {
                    current = LegacyCollectionFolderCloudDriver(store: store)
                }
                driver = current
                if !requestedPushRegistration {
                    requestedPushRegistration = true
                    UIApplication.shared.registerForRemoteNotifications()
                }
                try await current.synchronize(database: db)
                guard driver === current else { return }
                if let legacy = current as? LegacyCollectionFolderCloudDriver {
                    if !pushCompletions.isEmpty && legacy.appliedChanges { pushAppliedChanges = true }
                    try recordSyncDate()
                    driver = nil
                }
                retryDelay = 2
                showLastSync(try store.snapshot().cloud?.lastSync)
                if !needsAnotherPass { finishPushes(pushAppliedChanges ? .newData : .noData) }
            } catch {
                if generation == session { fail(error) }
            }
        }
    }

    func fail(_ error: Error) {
        let failure = error as NSError
        AppLog.warning(.service, "收藏分类 iCloud 同步失败 [\(failure.domain) \(failure.code)] \(failure.localizedDescription)")
        disconnect()
        status = error.localizedDescription
        guard let ck = error as? CKError,
              [.networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy].contains(ck.code) else { return }
        let delay = max(retryDelay, ck.retryAfterSeconds ?? 0)
        retryDelay = min(retryDelay * 2, 120)
        retry = Task {
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            retry = nil
            connectIfNeeded()
        }
    }

    private func showLastSync(_ date: Date?) {
        status = date.map { String(format: UserContentL10n.text("上次同步：%@"), Self.shortSyncTime($0)) }
    }

    /// 设置行右侧有开关，用「12/22 18:05」这样的短格式避免换行；不是今年才带年份。
    /// 文案会一直留到下次同步，所以当天也保留日期，隔天看不会误解。
    static func shortSyncTime(_ date: Date, now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current) -> String {
        let isThisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(isThisYear ? "Mdjm" : "yMdjm")
        return formatter.string(from: date)
    }

    @objc nonisolated private func localEdit(_ notification: Notification) {
        guard let directory = notification.object as? URL else { return }
        Task { @MainActor in
            guard store.directory == directory else { return }
            guard enabled, isCloudSupported else { return }
            if #available(iOS 17, *), let modern = driver as? ModernCollectionFolderCloudDriver {
                do { try modern.localEdit() } catch { fail(error) }
            } else {
                connectIfNeeded()
            }
        }
    }

    func processLegacyPush(_ completion: @escaping (UIBackgroundFetchResult) -> Void) {
        guard enabled, isCloudSupported, retry == nil else { completion(.noData); return }
        pushCompletions.append(completion)
        connectIfNeeded()
    }

    static func currentSigningAssessment(bundle: Bundle = .main, isAppGroupAvailable: Bool = ProbeSharedStorage.isAvailable) -> SigningAssessment {
        let signingAllowed = bundle.object(forInfoDictionaryKey: "CollectionCloudSigningAllowed") as? String == "YES"
        let profileData = bundle.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        return assessSigning(
            signingAllowed: signingAllowed,
            bundleIdentifier: bundle.bundleIdentifier,
            embeddedProfileData: profileData,
            isAppGroupAvailable: isAppGroupAvailable
        )
    }

    nonisolated static func assessSigning(
        signingAllowed: Bool,
        bundleIdentifier: String?,
        embeddedProfileData: Data?,
        isAppGroupAvailable: Bool
    ) -> SigningAssessment {
        let hasProfile = embeddedProfileData != nil
        guard signingAllowed else {
            return SigningAssessment(status: .unsignedBuild, hasEmbeddedProfile: hasProfile, environmentValues: [])
        }
        guard bundleIdentifier == officialBundleIdentifier else {
            return SigningAssessment(status: .bundleIDMismatch, hasEmbeddedProfile: hasProfile, environmentValues: [])
        }
        if let embeddedProfileData {
            guard let entitlements = parseEmbeddedProfileEntitlements(from: embeddedProfileData) else {
                return SigningAssessment(status: .invalidEmbeddedProfile, hasEmbeddedProfile: true, environmentValues: [])
            }
            let environments = stringValues(forKey: "com.apple.developer.icloud-container-environment", in: entitlements)
            let services = stringValues(forKey: "com.apple.developer.icloud-services", in: entitlements)
            guard services.contains("CloudKit") || services.contains("*") else {
                return SigningAssessment(status: .missingCloudKitService, hasEmbeddedProfile: true, environmentValues: environments)
            }
            let containers = stringValues(forKey: "com.apple.developer.icloud-container-identifiers", in: entitlements)
            guard containers.contains(containerIdentifier) || containers.contains("*") else {
                return SigningAssessment(status: .missingContainerID, hasEmbeddedProfile: true, environmentValues: environments)
            }
            guard !environments.isEmpty else {
                return SigningAssessment(status: .missingCloudEnvironment, hasEmbeddedProfile: true, environmentValues: [])
            }
            guard isAppGroupAvailable else {
                return SigningAssessment(status: .appGroupUnavailable, hasEmbeddedProfile: true, environmentValues: environments)
            }
            return SigningAssessment(status: .profileReady, hasEmbeddedProfile: true, environmentValues: environments)
        }
        guard isAppGroupAvailable else {
            return SigningAssessment(status: .appGroupUnavailable, hasEmbeddedProfile: false, environmentValues: [])
        }
        return SigningAssessment(status: .appStoreReady, hasEmbeddedProfile: false, environmentValues: [])
    }

    nonisolated static func parseEmbeddedProfileEntitlements(from data: Data) -> [String: Any]? {
        let startTag = Data("<plist".utf8)
        let endTag = Data("</plist>".utf8)
        guard let start = data.range(of: startTag)?.lowerBound,
              let end = data.range(of: endTag, options: .backwards, in: start..<data.endIndex)?.upperBound else {
            return nil
        }
        let plistData = data.subdata(in: start..<end)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["Entitlements"] as? [String: Any]
    }

    nonisolated private static func stringValues(forKey key: String, in entitlements: [String: Any]) -> [String] {
        if let value = entitlements[key] as? String {
            return value.isEmpty ? [] : [value]
        }
        if let values = entitlements[key] as? [String] {
            return values.filter { !$0.isEmpty }
        }
        return []
    }

    private func finishPushes(_ result: UIBackgroundFetchResult) {
        let callbacks = pushCompletions
        pushCompletions.removeAll()
        pushAppliedChanges = false
        callbacks.forEach { $0(result) }
    }

    func completeFirstImport() throws {
        try store.transaction { $0.completeFirstImport() }
        NotificationCenter.default.post(name: Self.recordsChanged, object: nil)
    }

    func recordSyncDate() throws {
        let now = Date()
        try store.transaction { $0.cloud?.lastSync = now }
        showLastSync(now)
    }

    func receive(_ records: [CKRecord], deleted: [CKRecord.ID]) throws {
        guard !records.isEmpty || !deleted.isEmpty else { return }
        try store.transaction { device in
            try device.receiveCloudRecords(records, deleted: deleted)
        }
        NotificationCenter.default.post(name: Self.recordsChanged, object: nil)
    }
}

@MainActor
protocol FolderCloudDriver: AnyObject {
    func synchronize(database: CKDatabase) async throws
}
