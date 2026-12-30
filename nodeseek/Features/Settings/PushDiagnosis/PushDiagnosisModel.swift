import UIKit
import UserNotifications

extension Notification.Name {
    /// 本机收到或点开了推送诊断发出的测试推送，object 为测试编号。
    static let pushTestDidArrive = Notification.Name("PushDiagnosis.testDidArrive")
}

/// 系统通知设置中与“能不能看到推送”有关的部分。
struct PushNotificationSettingsSnapshot: Equatable {
    enum Surface: CaseIterable, Equatable {
        case banner, lockScreen, notificationCenter, sound
    }

    var authorization: UNAuthorizationStatus
    var disabledSurfaces: [Surface] = []
    var usesScheduledSummary = false

    static func current() async -> Self {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        var disabled: [Surface] = []
        if settings.alertSetting == .disabled || settings.alertStyle == .none { disabled.append(.banner) }
        if settings.lockScreenSetting == .disabled { disabled.append(.lockScreen) }
        if settings.notificationCenterSetting == .disabled { disabled.append(.notificationCenter) }
        if settings.soundSetting == .disabled { disabled.append(.sound) }
        return Self(authorization: settings.authorizationStatus,
                    disabledSurfaces: disabled,
                    usesScheduledSummary: settings.scheduledDeliverySetting == .enabled)
    }

    var canDeliver: Bool {
        switch authorization {
        case .notDetermined, .denied: return false
        default: return true
        }
    }

    /// 通知虽然允许，但没有任何地方会显示。
    var isInvisible: Bool {
        canDeliver && [.banner, .lockScreen, .notificationCenter].allSatisfy(disabledSurfaces.contains)
    }
}

/// 推送诊断的状态与流程。结论只来自本次检测；拿不准时保持“未确认”，不判为失败。
@MainActor
final class PushDiagnosisModel {
    enum Signature: Equatable { case unchecked, checking, checked(PushSignatureVerdict) }
    enum Settings: Equatable { case unchecked, checking, checked(PushNotificationSettingsSnapshot) }
    enum Registration: Equatable { case unchecked, registering, registered, failed(String), noResponse }
    enum TestPush: Equatable {
        case idle, sending, waiting, received
        case rejected(PushTestRejection)
        case unreachable, notArrived
    }
    struct Environment {
        var signature: () -> PushSignature
        var settings: () async -> PushNotificationSettingsSnapshot
        var register: () -> Void
        var requestAuthorization: () async -> Void
        var send: (_ token: String, _ testID: String, _ environment: APNsEnvironment) async throws -> APNsPushResult
        var isDelivered: (_ testID: String) async -> Bool
        /// 每一步结果之间的停顿，让时间轴逐项延伸；开启“减弱动态效果”时为 0。
        var stepPause: TimeInterval
        var registrationTimeout: TimeInterval = 20
        var arrivalTimeout: TimeInterval = 30
    }

    private(set) var signature: Signature = .unchecked
    private(set) var settings: Settings = .unchecked
    private(set) var registration: Registration = .unchecked
    private(set) var testPush: TestPush = .idle
    private(set) var copiedToken: String?
    var onChange: (() -> Void)?

    private let environment: Environment
    private let tokenStore: PushNotificationTokenStore
    private let notifications: NotificationCenter
    private var preferredEnvironment: APNsEnvironment = .production
    /// 本次检测收到的注册结果。先于界面走到这一步时暂存。
    private var registrationResult: Registration?
    private var awaitsRegistration = false
    private var testID: String?
    private var checkTask: Task<Void, Never>?
    private var registrationTimeoutTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(tokenStore: PushNotificationTokenStore? = nil,
         notifications: NotificationCenter = .default,
         environment: Environment? = nil) {
        let tokenStore = tokenStore ?? .shared
        self.tokenStore = tokenStore
        self.notifications = notifications
        self.environment = environment ?? .live
        observers = [
            notifications.addObserver(forName: PushNotificationTokenStore.didChangeNotification, object: tokenStore, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tokenStoreDidChange() }
            },
            notifications.addObserver(forName: .pushTestDidArrive, object: nil, queue: .main) { [weak self] note in
                let id = note.object as? String
                MainActor.assumeIsolated { self?.testDidArrive(id: id) }
            }
        ]
    }

    deinit {
        observers.forEach(notifications.removeObserver)
        checkTask?.cancel()
        registrationTimeoutTask?.cancel()
        testTask?.cancel()
    }

    var deviceToken: String? { tokenStore.deviceTokenHex }

    var isChecking: Bool {
        signature == .checking || settings == .checking || registration == .registering || isTesting
    }

    var isTesting: Bool { testPush == .sending || testPush == .waiting }

    var canSendTest: Bool {
        guard !isChecking, registration == .registered, deviceToken != nil,
              case let .checked(snapshot) = settings else { return false }
        return snapshot.canDeliver
    }

    // MARK: - 一键检测

    func runCheck() {
        guard !isChecking else { return }
        testTask?.cancel()
        testID = nil
        testPush = .idle
        settings = .unchecked
        registration = .unchecked
        signature = .checking
        // 注册最慢，先发起，走到第三步时往往已经有结果。
        registrationResult = nil
        awaitsRegistration = true
        registrationTimeoutTask?.cancel()
        environment.register()
        onChange?()

        checkTask = Task { [weak self] in
            await self?.pause()
            guard let self, !Task.isCancelled else { return }
            let result = environment.signature()
            preferredEnvironment = result.environment
            signature = .checked(result.verdict)
            settings = .checking
            onChange?()

            let snapshot = await environment.settings()
            await pause()
            guard !Task.isCancelled else { return }
            settings = .checked(snapshot)
            if let registrationResult {
                finishRegistration(registrationResult)
            } else {
                registration = .registering
                startRegistrationTimeout()
                onChange?()
            }
        }
    }

    private func pause() async {
        guard environment.stepPause > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(environment.stepPause * 1_000_000_000))
    }

    /// 注册回调可能比通知设置更早到达。两项齐备后只在本轮检测中自动发送一次。
    private func finishRegistration(_ result: Registration) {
        registrationTimeoutTask?.cancel()
        registration = result
        if canSendTest {
            sendTest()
        } else {
            onChange?()
        }
    }

    private func startRegistrationTimeout() {
        let timeout = environment.registrationTimeout
        registrationTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard let self, !Task.isCancelled, registration == .registering else { return }
            registration = .noResponse
            onChange?()
        }
    }

    private func tokenStoreDidChange() {
        if copiedToken != deviceToken { copiedToken = nil }
        if awaitsRegistration {
            // 注册失败时仓库里仍留着旧 Token，只看这次有没有报错。
            awaitsRegistration = false
            let result: Registration = tokenStore.lastError.map { .failed($0) } ?? .registered
            switch registration {
            case .unchecked: registrationResult = result
            case .registering:
                finishRegistration(result)
                return
            case .noResponse:
                // 这轮已超时，迟到的结果只更新状态，避免意外发送。
                registration = result
            default: break
            }
        }
        onChange?()
    }

    // MARK: - 通知设置

    func requestAuthorization() {
        Task { [weak self] in
            await self?.environment.requestAuthorization()
            await self?.refreshSettings()
        }
    }

    /// 从系统设置或通知中心回来后，重新读取通知设置，并补查后台期间到达的测试推送。
    func appDidBecomeActive() {
        Task { [weak self] in
            await self?.refreshSettings()
            await self?.refreshArrival()
        }
    }

    private func refreshSettings() async {
        guard case .checked = settings else { return }
        let snapshot = await environment.settings()
        // 等待期间可能重新开始了检测，以新的流程为准。
        guard case .checked = settings, settings != .checked(snapshot) else { return }
        settings = .checked(snapshot)
        onChange?()
    }

    // MARK: - 测试推送

    func sendTest() {
        guard canSendTest, let token = deviceToken else { return }
        let id = UUID().uuidString
        testID = id
        testPush = .sending
        onChange?()
        let preferred = preferredEnvironment
        testTask = Task { [weak self, environment] in
            let next: TestPush
            do {
                switch try await environment.send(token, id, preferred) {
                case .accepted:
                    next = .waiting
                case let .rejected(reason, status):
                    next = .rejected(PushTestRejection(reason: reason, status: status))
                }
            } catch {
                next = .unreachable
            }
            // 推送可能先于请求响应到达，已经收到就不再改动。
            guard let self, !Task.isCancelled, testID == id, testPush == .sending else { return }
            testPush = next
            onChange?()
            guard next == .waiting else { return }
            try? await Task.sleep(nanoseconds: UInt64(environment.arrivalTimeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await refreshArrival()
            guard testID == id, testPush == .waiting else { return }
            testPush = .notArrived
            onChange?()
        }
    }

    private func refreshArrival() async {
        guard let id = testID, testPush != .received, testPush != .idle else { return }
        if await environment.isDelivered(id) { testDidArrive(id: id) }
    }

    private func testDidArrive(id: String?) {
        // 超时后才到的也算收到。
        guard let id, id == testID, testPush != .received else { return }
        testPush = .received
        onChange?()
    }

    func copyToken() {
        guard let deviceToken else { return }
        UIPasteboard.general.string = deviceToken
        copiedToken = deviceToken
        onChange?()
    }
}

extension PushDiagnosisModel.Environment {
    static var live: Self {
        Self(
            signature: {
                let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
                    .flatMap { try? Data(contentsOf: $0) }
                return PushSignature(bundleID: Bundle.main.bundleIdentifier, provisioningProfile: profile)
            },
            settings: { await PushNotificationSettingsSnapshot.current() },
            register: { UIApplication.shared.registerForRemoteNotifications() },
            requestAuthorization: {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            },
            send: { token, id, environment in
                let payload = try PushTestMessage.payload(
                    id: id,
                    title: PushNotificationL10n.text("push.diagnosis.test.title"),
                    body: PushNotificationL10n.text("push.diagnosis.test.messageBody")
                )
                return try await APNsDirectClient.shared.send(payload: payload, to: token, preferring: environment)
            },
            isDelivered: { id in
                await UNUserNotificationCenter.current().deliveredNotifications()
                    .contains { PushTestMessage.id(in: $0.request.content.userInfo) == id }
            },
            stepPause: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3
        )
    }
}
