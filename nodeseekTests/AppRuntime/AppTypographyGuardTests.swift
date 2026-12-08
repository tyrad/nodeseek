import Foundation
import Testing

/// 字号只跟随 App 设置：页面代码通过 AppTypography 取字体，不直接接触系统字号档。
/// 新页面漏写时这里直接失败，并给出改法。
struct AppTypographyGuardTests {
    private static let rules: [(pattern: String, fix: String)] = [
        (#"UIFontMetrics"#, "App 已固定系统字号档，按 App 字号算尺寸用 AppTextSizeSettings.adjustedPointSize"),
        (#"adjustsFontForContentSizeCategory"#, "App 已固定系统字号档，不需要设置"),
        (#"isAccessibilityCategory|preferredContentSizeCategory|UITraitPreferredContentSizeCategory|UIContentSizeCategory\.didChangeNotification"#,
         "App 已固定系统字号档，字号变化改为监听 AppTextSizeSettings.didChangeNotification"),
        (#"@ScaledMetric"#, "App 已固定系统字号档，按 App 字号算尺寸用 AppTextSizeSettings.adjustedPointSize"),
        (#"titleTextAttributesTransformer"#, "按钮标题字体用 configuration.setTitleFont(_:)"),
        (#"(?<!\w)\.font\(\.(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\b|(?<!\w)Font\.system\(|\.system\(size:"#,
         "SwiftUI 跟随 App 字号用 .app(basePointSize:)，保持固定用 .fixed(_:) 或 .fixed(size:)")
    ]

    /// 扫描完整文件以支持跨行调用。只有最后一组是违规调用，注释、字符串和允许的同名接口直接跳过。
    private static let uiKitFontCalls = #"""
    (?x)
      // [^\n]*
    | /\* [\s\S]*? \*/
    | " (?: \\. | [^"\\\n] )* "
    | \bAppTypography \s* \. \s* preferredFont \s* \(
    | ( \. \s* (?: systemFont | boldSystemFont | italicSystemFont | monospacedSystemFont
                  | monospacedDigitSystemFont | preferredFont ) \s* \( )
    """#

    private static func directFontCallLines(in source: String, regex: NSRegularExpression) -> [Int] {
        regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            guard let call = Range(match.range(at: 1), in: source) else { return nil }
            return 1 + source[..<call.lowerBound].filter { $0.isNewline }.count
        }
    }

    @Test func recognizesQualifiedAndShorthandUIKitFonts() throws {
        let regex = try NSRegularExpression(pattern: Self.uiKitFontCalls)
        for method in ["systemFont", "boldSystemFont", "italicSystemFont", "monospacedSystemFont",
                       "monospacedDigitSystemFont", "preferredFont"] {
            let source = """
            label.font = UIFont.\(method)(
                argument)
            use(.\(method)(argument))
            label.font =
                .\(method)(
                    argument)
            """
            #expect(Self.directFontCallLines(in: source, regex: regex) == [1, 3, 5])
        }

        let allowed = """
        label.font = AppTypography.font(basePointSize: 14)
        label.font = AppTypography
            .preferredFont(forTextStyle: .body)
        // .systemFont(ofSize: 17)
        let example = ".systemFont(ofSize: 17)"
        """
        #expect(Self.directFontCallLines(in: allowed, regex: regex).isEmpty)
    }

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
        let uiKitFontRegex = try NSRegularExpression(pattern: Self.uiKitFontCalls)
        let rules = try Self.rules.map { (try NSRegularExpression(pattern: $0.pattern), $0.fix) }
        var violations: [String] = []
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let path = String(url.path.dropFirst(source.path.count + 1))
            guard !Self.exemptFiles.contains(path) else { continue }
            scanned += 1
            let contents = try String(contentsOf: url, encoding: .utf8)
            for line in Self.directFontCallLines(in: contents, regex: uiKitFontRegex) {
                violations.append("\(path):\(line)：请通过 AppTypography 取字体")
            }
            let lines = contents.components(separatedBy: .newlines)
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
