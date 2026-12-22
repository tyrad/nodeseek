import Foundation

/// App 通用界面文案，键为简体原文，译文在各语言的 App.strings。
/// 只用于显示：写进帖子正文的模板、和网站文字做匹配的内容、日志都保持中文原文，不要走这里。
nonisolated enum AppL10n {
    /// 当前这次运行使用的界面语言，如 zh-Hans、zh-Hant、en。
    static let language = Bundle.main.preferredLocalizations.first ?? "zh-Hans"

    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: "App", bundle: .main, value: key, comment: "")
    }

    /// 参数统一按 %@ 填充，数字不加千分位，和原来的字符串插值显示一致。
    static func format(_ key: String, _ arguments: Any...) -> String {
        String(format: text(key), arguments: arguments.map { "\($0)" })
    }
}
