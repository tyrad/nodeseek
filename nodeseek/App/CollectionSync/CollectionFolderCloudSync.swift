import CloudKit
import UIKit

@MainActor
final class CollectionFolderCloudSync: NSObject {
    static let shared = CollectionFolderCloudSync()
    static let statusChanged = Notification.Name("CollectionFolderCloudSync.status")
    static let recordsChanged = Notification.Name("CollectionFolderCloudSync.records")
    private static let preference = "CollectionFolders.iCloudEnabled"
    static var signedForCloud: Bool { Bundle.main.object(forInfoDictionaryKey: "CollectionCloudSigningAllowed") as? String == "YES" }
    let store = CollectionFolderStore(directory: CollectionFolderStore.defaultDirectory())
    private lazy var container = CKContainer(identifier: "iCloud.com.mistj.nodeseek")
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

    var enabled: Bool {
        UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? true
    }

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(accountDidChange), name: .CKAccountChanged, object: nil)
        center.addObserver(self, selector: #selector(connectIfNeeded), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(localEdit(_:)), name: CollectionFolderStore.didEdit, object: nil)
        connectIfNeeded()
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.preference)
        disconnect()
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
        guard enabled else { return }
        if #available(iOS 17, *), driver != nil { return }
        if connection != nil {
            needsAnotherPass = true
            return
        }
        // 服务端要求的重试间隔内，本机编辑仍正常入队。
        guard retry == nil else { return }
        guard Self.signedForCloud else {
            status = UserContentL10n.text("此构建未启用 iCloud")
            return
        }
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
        status = date.map { String(format: UserContentL10n.text("上次同步：%@"), $0.formatted(date: .abbreviated, time: .shortened)) }
    }

    @objc nonisolated private func localEdit(_ notification: Notification) {
        guard let directory = notification.object as? URL else { return }
        Task { @MainActor in
            guard store.directory == directory else { return }
            if #available(iOS 17, *), let modern = driver as? ModernCollectionFolderCloudDriver {
                do { try modern.localEdit() } catch { fail(error) }
            } else {
                connectIfNeeded()
            }
        }
    }

    func processLegacyPush(_ completion: @escaping (UIBackgroundFetchResult) -> Void) {
        guard enabled, Self.signedForCloud, retry == nil else { completion(.noData); return }
        pushCompletions.append(completion)
        connectIfNeeded()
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
