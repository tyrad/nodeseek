import Testing
import UIKit
import UserNotifications
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct PushDiagnosisViewControllerTests {
    @MainActor private final class Harness {
        let store: PushNotificationTokenStore
        var signature = PushSignature(bundleID: "com.mistj.nodeseek", provisioningProfile: nil)
        var settings = PushNotificationSettingsSnapshot(authorization: .authorized)
        var registerCount = 0
        var onRegister: () -> Void = {}
        var sentIDs: [String] = []
        var sendResult: Result<APNsPushResult, Error> = .success(.accepted)
        var delivered: Set<String> = []
        var registrationTimeout: TimeInterval = 5
        var arrivalTimeout: TimeInterval = 5

        init() {
            let suite = "push-diagnosis-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            store = PushNotificationTokenStore(defaults: defaults)
            onRegister = { [store] in store.update(deviceToken: Data(repeating: 0xAB, count: 32)) }
        }

        func makeModel() -> PushDiagnosisModel {
            // Token 仓库固定通过默认通知中心发布变化。
            PushDiagnosisModel(tokenStore: store, environment: .init(
                signature: { self.signature },
                settings: { self.settings },
                register: { self.registerCount += 1; self.onRegister() },
                requestAuthorization: { self.settings.authorization = .authorized },
                send: { _, id, _ in self.sentIDs.append(id); return try self.sendResult.get() },
                isDelivered: { self.delivered.contains($0) },
                stepPause: 0,
                registrationTimeout: registrationTimeout,
                arrivalTimeout: arrivalTimeout
            ))
        }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(condition())
    }

    private func marks(_ model: PushDiagnosisModel) -> [PushDiagnosisStep.Mark] {
        PushDiagnosisPresentation.steps(for: model).map(\.mark)
    }

    private func step(_ id: PushDiagnosisStep.ID, _ model: PushDiagnosisModel) throws -> PushDiagnosisStep {
        try #require(PushDiagnosisPresentation.steps(for: model).first { $0.id == id })
    }

    private func text(_ key: String) -> String { PushNotificationL10n.text("push.diagnosis.\(key)") }

    @Test func nothingIsMarkedBeforeCheck() throws {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(marks(model) == Array(repeating: .none, count: 6))
        #expect(harness.registerCount == 0)
        #expect(try !step(.test, model).actionsEnabled)
        #expect(try step(.token, model).actions == [.openGuide])
        #expect(try step(.token, model).actionsEnabled)
        #expect(PushNotificationSettingsCopy.nsApnsGuideURL.absoluteString == "https://github.com/tyrad/ns-apns/blob/main/docs/deploy.md")
    }

    @Test func passingCheckAutomaticallySendsOneTest() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.testPush == .waiting }
        #expect(model.isChecking)
        #expect(marks(model) == [.ok, .ok, .ok, .busy, .none, .none])
        #expect(try step(.token, model).token == String(repeating: "ab", count: 32))

        model.runCheck()
        model.sendTest()
        #expect(harness.registerCount == 1)
        #expect(harness.sentIDs.count == 1)
        #expect(try !step(.test, model).actionsEnabled)
        // 其他推送不能算作测试成功。
        NotificationCenter.default.post(name: .pushTestDidArrive, object: "someone-else")
        #expect(model.testPush == .waiting)
        NotificationCenter.default.post(name: .pushTestDidArrive, object: harness.sentIDs.last)
        #expect(model.testPush == .received)
        #expect(!model.isChecking)
        #expect(try step(.test, model).actions == [.resendTest])
        #expect(try step(.service, model).mark == .none)
    }

    @Test func registrationAfterSettingsTriggersOnlyOneAutomaticPush() async throws {
        let harness = Harness()
        harness.onRegister = {}
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .registering }
        #expect(harness.sentIDs.isEmpty)
        let token = Data(repeating: 0xAB, count: 32)
        harness.store.update(deviceToken: token)
        try await wait { model.testPush == .waiting }
        NotificationCenter.default.post(name: .pushTestDidArrive, object: harness.sentIDs.last)
        harness.store.update(deviceToken: token)
        model.appDidBecomeActive()
        #expect(model.testPush == .received)
        #expect(harness.sentIDs.count == 1)
        model.runCheck()
        try await wait { model.registration == .registering }
        harness.store.update(deviceToken: token)
        try await wait { model.testPush == .waiting }
        #expect(Set(harness.sentIDs).count == 2)
    }

    @Test func deniedNotificationsBlockTestButLaterStepsStillRun() async throws {
        let harness = Harness()
        harness.settings.authorization = .denied
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .registered }
        #expect(marks(model) == [.ok, .bad, .ok, .none, .none, .none])
        #expect(try step(.settings, model).actions == [.openSystemSettings])
        #expect(!model.canSendTest)
        #expect(harness.sentIDs.isEmpty)
        #expect(try step(.test, model).text == text("test.needsNotifications"))

        // 从系统设置打开通知后回来，自动更新。
        harness.settings.authorization = .authorized
        model.appDidBecomeActive()
        try await wait { model.canSendTest }
        #expect(try step(.settings, model).mark == .ok)
    }

    @Test func notDeterminedOffersPermissionWithoutPromptingDuringCheck() async throws {
        let harness = Harness()
        harness.settings.authorization = .notDetermined
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .registered }
        #expect(harness.settings.authorization == .notDetermined)
        #expect(try step(.settings, model).actions == [.enableNotifications])
        model.requestAuthorization()
        try await wait { model.canSendTest }
    }

    @Test func partlyDisabledSettingsAreNotesAndInvisibleIsProblem() async throws {
        let harness = Harness()
        harness.settings.disabledSurfaces = [.banner]
        harness.settings.usesScheduledSummary = true
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .registered }
        let noted = try step(.settings, model)
        #expect(noted.mark == .ok)
        #expect(noted.text.contains(text("surface.banner")))
        #expect(noted.text.contains(text("settings.summary")))

        harness.settings.disabledSurfaces = [.banner, .lockScreen, .notificationCenter]
        model.appDidBecomeActive()
        try await wait { (try? step(.settings, model).mark) == .bad }
    }

    @Test func staleTokenDoesNotHideRegistrationFailure() async throws {
        let harness = Harness()
        harness.store.update(deviceToken: Data(repeating: 0xCD, count: 32))
        harness.onRegister = { [store = harness.store] in
            store.updateRegistrationError(NSError(domain: "test", code: 3000, userInfo: [NSLocalizedDescriptionKey: "没有推送权限"]))
        }
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .failed("没有推送权限") }
        #expect(try step(.registration, model).mark == .bad)
        #expect(!model.canSendTest)
        #expect(harness.sentIDs.isEmpty)
    }

    @Test func registrationTimeoutStaysUnconfirmedAndAcceptsLateToken() async throws {
        let harness = Harness()
        harness.onRegister = {}
        harness.registrationTimeout = 0.05
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .noResponse }
        #expect(try step(.registration, model).mark == .none)
        #expect(!model.isChecking)
        harness.store.update(deviceToken: Data(repeating: 0xAB, count: 32))
        #expect(model.registration == .registered)
        #expect(model.testPush == .idle)
        #expect(model.canSendTest)
    }

    @Test func missingArrivalIsUnconfirmedAndLateArrivalStillCounts() async throws {
        let harness = Harness()
        harness.arrivalTimeout = 0.05
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.testPush == .notArrived }
        #expect(try step(.test, model).mark == .none)

        // 切到后台期间送达的推送，回来后从通知中心补查。
        harness.delivered = Set(harness.sentIDs)
        model.appDidBecomeActive()
        try await wait { model.testPush == .received }
    }

    @Test func rejectionIsProblemButNetworkFailureIsNot() async throws {
        let harness = Harness()
        harness.sendResult = .success(.rejected(reason: "DeviceTokenNotForTopic", status: 400))
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.testPush == .rejected(.signatureMismatch) }
        #expect(try step(.test, model).mark == .bad)
        #expect(try step(.test, model).text == text("test.signatureMismatch"))

        harness.sendResult = .failure(URLError(.notConnectedToInternet))
        model.sendTest()
        try await wait { model.testPush == .unreachable }
        #expect(try step(.test, model).mark == .none)
    }

    @Test func tokenCopyAndGuideRemainAvailableAfterRegistration() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        model.runCheck()
        try await wait { model.registration == .registered }
        let token = try #require(model.deviceToken)
        let previous = UIPasteboard.general.string
        defer { UIPasteboard.general.string = previous }

        #expect(try step(.token, model).actions == [.copyToken, .openGuide])
        model.copyToken()
        #expect(UIPasteboard.general.string == token)
        #expect(try step(.token, model).text == PushNotificationL10n.text("push.settings.toast.copied"))
        #expect(try step(.token, model).mark == .none)
        harness.store.update(deviceToken: Data(repeating: 0xEF, count: 32))
        #expect(try step(.token, model).text == text("token.idle"))
    }

    @Test func nodesAlignWithTitlesOnFirstLayout() {
        let timeline = PushDiagnosisTimelineView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        timeline.update(PushDiagnosisPresentation.steps(for: Harness().makeModel()))
        timeline.frame.size.height = timeline.systemLayoutSizeFitting(
            CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        timeline.layoutIfNeeded()
        let titles = timeline.stepViews.map { $0.titleLabel.convert(CGPoint(x: 0, y: $0.titleLabel.bounds.midY), to: timeline).y }
        #expect(timeline.stepViews.allSatisfy { $0.titleLabel.bounds.height > 15 })
        #expect(timeline.nodeCenters == titles)
    }

    @Test func longButtonTitlesStayOnOneLineAndStackWhenNarrow() {
        let original = AppTextSizeSettings.shared.pointOffset
        AppTextSizeSettings.shared.setPointOffset(AppTextSizeSettings.defaultPointOffset)
        defer { AppTextSizeSettings.shared.setPointOffset(original) }
        var step = PushDiagnosisStep(id: .token, title: "Device Token", text: "")
        step.actions = [.copyToken, .openGuide]
        for (width, axisIsHorizontal) in [(CGFloat(390), true), (CGFloat(200), false)] {
            let view = PushDiagnosisStepView()
            view.configure(step)
            for button in view.buttons { button.configuration?.title = button === view.buttons[0] ? "Copy" : "Deployment Guide" }
            view.frame = CGRect(x: 0, y: 0, width: width, height: 200)
            view.setNeedsLayout()
            view.layoutIfNeeded()
            let frames = view.buttons.map { $0.convert($0.bounds, to: view) }
            #expect((frames[0].minY == frames[1].minY) == axisIsHorizontal)
            if axisIsHorizontal { #expect(view.buttons.allSatisfy { $0.bounds.width >= $0.intrinsicContentSize.width - 0.5 }) }
        }
    }

    @Test func contentFitsAtLargestTextSize() async throws {
        let original = AppTextSizeSettings.shared.pointOffset
        defer { AppTextSizeSettings.shared.setPointOffset(original) }
        let harness = Harness()
        harness.settings.authorization = .denied
        let model = harness.makeModel()
        let controller = PushDiagnosisViewController(model: model)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 700))
        defer { window.isHidden = true }
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        model.runCheck()
        try await wait { model.registration == .registered }

        for offset in [AppTextSizeSettings.defaultPointOffset, AppTextSizeSettings.maximumPointOffset] {
            AppTextSizeSettings.shared.setPointOffset(offset)
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            let views = controller.timeline.stepViews
            #expect(views.count == 6)
            let scroll = try #require(controller.timeline.superview as? UIScrollView)
            let check = controller.checkButton
            #expect(scroll.frame.maxY < check.frame.minY)
            #expect(check.bounds.height >= 48)
            let token = try #require(views.last?.tokenLabel)
            #expect(token.text == model.deviceToken)
            #expect(token.bounds.height >= token.sizeThatFits(CGSize(width: token.bounds.width, height: .greatestFiniteMagnitude)).height - 1)
            for view in views {
                #expect(view.titleLabel.font.pointSize == 17 + offset)
                for button in view.buttons {
                    #expect(button.bounds.width >= button.intrinsicContentSize.width - 0.5)
                    #expect(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(button.convert(button.bounds, to: view)))
                }
            }
            for (upper, lower) in zip(views, views.dropFirst()) { #expect(upper.frame.maxY < lower.frame.minY) }
        }
    }

    @Test func allKeysExistInEveryLanguage() throws {
        var reference: Set<String>?
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let path = try #require(Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
            let entries = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
            let diagnosis = entries.filter { $0.key.hasPrefix("push.diagnosis.") }
            #expect(diagnosis.count > 50)
            #expect(diagnosis.values.allSatisfy { !$0.isEmpty })
            for (key, value) in diagnosis { #expect(value.contains("%@") == key.hasSuffix("Format"), "\(language) \(key)") }
            if let reference { #expect(Set(diagnosis.keys) == reference) }
            reference = Set(diagnosis.keys)
        }
    }
}
