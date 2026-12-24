import Foundation

final class ClipboardLinkSettings {
    static let shared = ClipboardLinkSettings()
    static let didDisableNotification = Notification.Name("ClipboardLinkSettings.didDisable")

    private let defaults: UserDefaults
    private let enabledKey = "clipboardLink.isEnabled"
    private let promptedKey = "clipboardLink.lastPromptedChangeCount"

    init(userDefaults: UserDefaults = .standard) {
        defaults = userDefaults
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: enabledKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: enabledKey)
            if !newValue {
                defaults.removeObject(forKey: promptedKey)
                NotificationCenter.default.post(name: Self.didDisableNotification, object: self)
            }
        }
    }

    // 只记录系统剪贴板的变更序号，不保存内容。
    var lastPromptedChangeCount: Int? {
        get { defaults.object(forKey: promptedKey) as? Int }
        set { defaults.set(newValue, forKey: promptedKey) }
    }
}
