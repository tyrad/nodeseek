import Foundation
import Testing

/// 字号只跟随 App 设置：页面代码通过 AppTypography 取字体，不直接接触系统字号档。
/// 新页面漏写时这里直接失败，并给出改法。
struct AppTypographyGuardTests {
    private static let rules: [(pattern: String, fix: String)] = [
        (#"UIFont\.(systemFont|boldSystemFont|italicSystemFont|monospacedSystemFont|monospacedDigitSystemFont)\("#,
         "跟随 App 字号用 AppTypography.font(basePointSize:) 等；字号已算好或刻意固定用 font(exactPointSize:)"),
        (#"UIFont\.preferredFont\("#,
         "跟随 App 字号用 AppTypography.font(_:)；保持系统默认字号用 AppTypography.preferredFont(forTextStyle:)"),
        (#"UIFontMetrics"#, "App 已固定系统字号档，按 App 字号算尺寸用 AppTextSizeSettings.adjustedPointSize"),
        (#"adjustsFontForContentSizeCategory"#, "App 已固定系统字号档，不需要设置"),
        (#"isAccessibilityCategory|preferredContentSizeCategory|UITraitPreferredContentSizeCategory|UIContentSizeCategory\.didChangeNotification"#,
         "App 已固定系统字号档，字号变化改为监听 AppTextSizeSettings.didChangeNotification"),
        (#"@ScaledMetric"#, "App 已固定系统字号档，按 App 字号算尺寸用 AppTextSizeSettings.adjustedPointSize"),
        (#"titleTextAttributesTransformer"#, "按钮标题字体用 configuration.setTitleFont(_:)"),
        (#"(?<!\w)\.font\(\.(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|(?<!\w)Font\.system\(|\.system\(size:"#,
         "SwiftUI 跟随 App 字号用 .app(basePointSize:)，保持固定用 .fixed(_:) 或 .fixed(size:)")
    ]

    /// 字体入口本身，以及固定系统字号档的位置。
    private static let exemptFiles: Set<String> = [
        "AppRuntime/UI/AppTextSizeSettings.swift",
        "AppRuntime/UI/AppTypography+SystemList.swift",
        "AppRuntime/UI/AppTypography+Button.swift",
        "AppRuntime/UI/AppTypography+SwiftUI.swift",
        "App/main.swift"
    ]

    @Test func pagesGetFontsOnlyFromAppTypography() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("nodeseek")
        let enumerator = try #require(FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil))
        let rules = try Self.rules.map { (try NSRegularExpression(pattern: $0.pattern), $0.fix) }
        var violations: [String] = []
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let path = String(url.path.dropFirst(source.path.count + 1))
            guard !Self.exemptFiles.contains(path) else { continue }
            scanned += 1
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                let range = NSRange(line.startIndex..., in: line)
                for (regex, fix) in rules where regex.firstMatch(in: line, range: range) != nil {
                    violations.append("\(path):\(index + 1)：\(fix)")
                }
            }
        }
        #expect(scanned > 100, "没有扫描到源码目录：\(source.path)")
        #expect(violations.isEmpty, "\n\(violations.joined(separator: "\n"))")
    }
}
