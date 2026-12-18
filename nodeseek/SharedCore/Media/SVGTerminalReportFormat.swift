//
//  SVGTerminalReportFormat.swift
//  nodeseek
//

import Foundation

/// 终端报告（如 Check.Place 体检报告）：根节点 `xml:space="preserve"`，每行 `<text>` 由按列排布的 `<tspan>` 组成。
/// 预处理时的列对齐和 `SVGTerminalReport` 的快速绘制共用这里的判断，报告格式变化时只改这一处。
nonisolated enum SVGTerminalReportFormat {
    static func matches(_ text: String) -> Bool {
        guard text.contains("xml:space"), text.contains("<tspan"),
              let root = text.range(of: #"<svg\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) else { return false }
        return text[root].range(of: #"\bxml:space\s*=\s*['"]preserve['"]"#, options: .regularExpression) != nil
    }

    /// 终端报告用 ch 定位背景格。中文回退字体通常不足两个等宽字符，
    /// 逐段固定起始列，避免同一行越往右偏差越大。不覆盖原有的文字定位。
    static func aligningRows(in text: String) -> String {
        guard matches(text) else { return text }

        var output = text
        for row in terminalRowRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let rowRange = Range(row.range, in: output),
                  let tag = Range(row.range(at: 1), in: output),
                  let body = Range(row.range(at: 2), in: output) else { continue }
            let spans = String(output[body])
            let matches = terminalSpanRegex.matches(in: spans, range: NSRange(spans.startIndex..., in: spans))
            guard !matches.isEmpty, matches.reduce(0, { $0 + $1.range.length }) == spans.utf16.count else { continue }

            var line = "<text xml:space=\"preserve\"\(output[tag])>"
            var column = 0
            for match in matches {
                guard let span = Range(match.range(at: 1), in: spans),
                      let value = Range(match.range(at: 2), in: spans) else { continue }
                line += "<tspan x=\"\(column)ch\"\(spans[span])"
                let raw = String(spans[value])
                let characters = raw.contains("&") ? raw.replacingOccurrences(
                    of: #"&(?:#\d+|#x[\da-fA-F]+|amp|lt|gt|quot|apos);"#, with: " ", options: .regularExpression
                ) : raw
                column += characters.count + wideCharacterRegex.numberOfMatches(
                    in: characters, range: NSRange(characters.startIndex..., in: characters)
                )
            }
            output.replaceSubrange(rowRange, with: line + "</text>")
        }
        return output
    }

    private static let terminalRowRegex = try! NSRegularExpression(
        pattern: #"<text(\s+x=["']0ch["']\s+y=["'][\d.]+em["'])>([\s\S]*?)</text>"#
    )
    private static let terminalSpanRegex = try! NSRegularExpression(
        pattern: #"<tspan((?:\s+class=["'][^"']*["'])?>([^<]*)</tspan>)"#
    )
    private static let wideCharacterRegex = try! NSRegularExpression(pattern: #"[\p{ea=W}\p{ea=F}]"#)
}
