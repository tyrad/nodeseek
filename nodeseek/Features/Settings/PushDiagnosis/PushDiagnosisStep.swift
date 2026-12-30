import Foundation
import UserNotifications

/// 时间轴上的一项。
struct PushDiagnosisStep: Equatable {
    enum ID: CaseIterable { case signature, settings, registration, test, service, token }

    enum Mark: Equatable {
        case ok, bad, busy
        /// 尚未检测、无法确认，或需要用户自己核对。
        case none
    }

    enum Action: Equatable {
        case enableNotifications, openSystemSettings, sendTest, resendTest, copyToken, openGuide

        var titleKey: String {
            switch self {
            case .enableNotifications: return "push.settings.permission.enable"
            case .openSystemSettings: return "push.diagnosis.action.openSettings"
            case .sendTest: return "push.diagnosis.action.send"
            case .resendTest: return "push.diagnosis.action.resend"
            case .copyToken: return "push.diagnosis.action.copy"
            case .openGuide: return "push.diagnosis.action.guide"
            }
        }
    }

    let id: ID
    var mark: Mark = .none
    var title: String
    var text: String
    var token: String?
    var actions: [Action] = []
    var actionsEnabled = true
    var caption: String?
}

/// 把诊断状态转成时间轴内容。
@MainActor
enum PushDiagnosisPresentation {
    static func steps(for model: PushDiagnosisModel) -> [PushDiagnosisStep] {
        [signature(model), settings(model), registration(model), test(model), service, token(model)]
    }

    private static func signature(_ model: PushDiagnosisModel) -> PushDiagnosisStep {
        var step = PushDiagnosisStep(id: .signature, title: text("signature.title"), text: text("signature.idle"))
        switch model.signature {
        case .unchecked: break
        case .checking: step.mark = .busy
        case .checked(.noIssue): step.mark = .ok; step.text = text("signature.ok")
        case .checked(.mismatched), .checked(.missingPushEntitlement):
            step.mark = .bad
            step.text = text("signature.mismatched")
        }
        return step
    }

    private static func settings(_ model: PushDiagnosisModel) -> PushDiagnosisStep {
        var step = PushDiagnosisStep(id: .settings, title: text("settings.title"), text: text("settings.idle"))
        switch model.settings {
        case .unchecked: break
        case .checking: step.mark = .busy
        case let .checked(snapshot):
            switch snapshot.authorization {
            case .notDetermined:
                step.mark = .bad
                step.text = text("settings.notDetermined")
                step.actions = [.enableNotifications]
            case .denied:
                step.mark = .bad
                step.text = text("settings.denied")
                step.actions = [.openSystemSettings]
            default:
                if snapshot.isInvisible {
                    step.mark = .bad
                    step.text = text("settings.invisible")
                    step.actions = [.openSystemSettings]
                } else {
                    step.mark = .ok
                    let notes = settingsNotes(snapshot)
                    step.text = notes.isEmpty ? text("settings.on") : notes.joined(separator: "\n")
                    step.actions = notes.isEmpty ? [] : [.openSystemSettings]
                }
            }
        }
        return step
    }

    /// 用户主动关掉的展示方式只提醒，不算异常。
    private static func settingsNotes(_ snapshot: PushNotificationSettingsSnapshot) -> [String] {
        if snapshot.authorization == .provisional { return [text("settings.provisional")] }
        var notes: [String] = []
        if !snapshot.disabledSurfaces.isEmpty {
            let names = snapshot.disabledSurfaces.map { surface -> String in
                switch surface {
                case .banner: return text("surface.banner")
                case .lockScreen: return text("surface.lockScreen")
                case .notificationCenter: return text("surface.notificationCenter")
                case .sound: return text("surface.sound")
                }
            }
            notes.append(PushNotificationL10n.format("push.diagnosis.settings.partlyOffFormat", ListFormatter.localizedString(byJoining: names)))
        }
        if snapshot.usesScheduledSummary { notes.append(text("settings.summary")) }
        return notes
    }

    private static func registration(_ model: PushDiagnosisModel) -> PushDiagnosisStep {
        var step = PushDiagnosisStep(id: .registration, title: text("registration.title"), text: text("registration.idle"))
        switch model.registration {
        case .unchecked: break
        case .registering: step.mark = .busy; step.text = text("registration.busy")
        case .registered: step.mark = .ok; step.text = text("registration.ok")
        case let .failed(message):
            step.mark = .bad
            step.text = PushNotificationL10n.format("push.diagnosis.registration.failedFormat", message)
        case .noResponse: step.text = text("registration.noResponse")
        }
        return step
    }

    private static func test(_ model: PushDiagnosisModel) -> PushDiagnosisStep {
        var step = PushDiagnosisStep(id: .test, title: text("test.title"), text: text("test.idle"),
                                     actions: [], actionsEnabled: model.canSendTest)
        switch model.testPush {
        case .idle:
            if model.canSendTest { step.actions = [.sendTest] }
            if case let .checked(snapshot) = model.settings, !snapshot.canDeliver { step.text = text("test.needsNotifications") }
            return step
        case .sending: step.mark = .busy; step.text = text("test.sending"); return step
        case .waiting: step.mark = .busy; step.text = text("test.waiting"); return step
        case .received: step.mark = .ok; step.text = text("test.received")
        case .unreachable: step.text = text("test.unreachable")
        case .notArrived: step.text = text("test.notArrived")
        case .rejected(.serviceBusy): step.text = text("test.serviceBusy")
        case let .rejected(rejection): step.mark = .bad; step.text = rejectionText(rejection)
        }
        step.actions = [.resendTest]
        return step
    }

    private static func rejectionText(_ rejection: PushTestRejection) -> String {
        switch rejection {
        case .badToken: return text("test.badToken")
        case .signatureMismatch: return text("test.signatureMismatch")
        case .clockWrong: return text("test.clockWrong")
        case .credentialInvalid: return text("test.credentialInvalid")
        case .serviceBusy: return text("test.serviceBusy")
        case let .other(reason): return PushNotificationL10n.format("push.diagnosis.test.rejectedFormat", reason)
        }
    }

    /// App 无法得知用户自建服务的状态，这一项始终不打勾。
    private static var service: PushDiagnosisStep {
        PushDiagnosisStep(id: .service, title: text("service.title"), text: text("service.text"), caption: text("manual.caption"))
    }

    private static func token(_ model: PushDiagnosisModel) -> PushDiagnosisStep {
        guard let token = model.deviceToken else {
            return PushDiagnosisStep(id: .token, title: "Device Token", text: text("token.empty"), actions: [.openGuide])
        }
        let hint = model.copiedToken == token ? PushNotificationL10n.text("push.settings.toast.copied") : text("token.idle")
        return PushDiagnosisStep(id: .token, title: "Device Token", text: hint, token: token,
                                 actions: [.copyToken, .openGuide])
    }

    private static func text(_ key: String) -> String {
        PushNotificationL10n.text("push.diagnosis.\(key)")
    }
}
