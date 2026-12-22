import Foundation

/// App 界面语言。直接读写系统「App 单独语言」使用的 AppleLanguages，
/// 和「系统设置 › NS Connect › 语言」始终是同一份选择，重新打开 App 后生效。
nonisolated enum AppLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"

    private static let storageKey = "AppleLanguages"
    private static let supportedCodes = allCases.filter { $0 != .system }.map(\.rawValue)

    /// 当前这次运行实际使用的语言。
    static var running: AppLanguage {
        Bundle.main.preferredLocalizations.first.flatMap(AppLanguage.init(rawValue:)) ?? .english
    }

    /// 只看 App 自己的设置，不含系统全局语言；domain 必须是 defaults 对应的存储域。
    static func saved(in defaults: UserDefaults = .standard, domain: String = mainDomain) -> AppLanguage {
        guard let languages = defaults.persistentDomain(forName: domain)?[storageKey] as? [String],
              let first = languages.first else { return .system }
        return matching([first])
    }

    func save(in defaults: UserDefaults = .standard, domain: String = AppLanguage.mainDomain) {
        // 先移除旧选择，读到的就是系统语言列表
        defaults.removeObject(forKey: Self.storageKey)
        guard self != .system else { return }
        let systemLanguages = defaults.stringArray(forKey: Self.storageKey) ?? []
        // 和系统的 App 语言设置一样，把所选语言放最前，其余保持原顺序
        defaults.set([rawValue] + systemLanguages.filter { $0 != rawValue }, forKey: Self.storageKey)
    }

    /// 重新打开后会使用的语言；跟随系统时按系统语言列表匹配。
    static func effective(in defaults: UserDefaults = .standard) -> AppLanguage {
        matching(defaults.stringArray(forKey: storageKey) ?? [])
    }

    static func matching(_ preferences: [String]) -> AppLanguage {
        Bundle.preferredLocalizations(from: supportedCodes, forPreferences: preferences)
            .first.flatMap(AppLanguage.init(rawValue:)) ?? .english
    }

    static var mainDomain: String { Bundle.main.bundleIdentifier ?? "" }

    /// 语言名称用各自的文字显示，选错语言时也能认出来。
    var title: String {
        switch self {
        case .system: return SettingsL10n.text("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        }
    }

    /// 该语言自己的资源包，用于在重新打开前就用目标语言提示。
    var bundle: Bundle {
        Bundle.main.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }
}
