import CoreGraphics
import CoreText
import Foundation
import SwiftDraw

/// 终端报告的文字按固定列定位。用 Core Text 直接画文字，避免逐字转轮廓。
/// 格式判断见 `SVGTerminalReportFormat`。这里还要求样式和字体列表完全吻合，
/// 任何不认识的元素或样式都放弃快速路径，交给通用渲染器，所以对方改了字体只会变慢、不会画错。
nonisolated struct SVGTerminalReport {
    let background: SVG
    private let viewBox: CGRect?
    private let spans: [Span]

    init?(data: Data) {
        guard let source = String(data: data, encoding: .utf8),
              SVGTerminalReportFormat.matches(source),
              let firstRow = source.range(of: #"<text(?=\s)"#, options: .regularExpression) else { return nil }

        let document = Document()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = document
        guard parser.parse(), document.isComplete,
              var style = TextStyle(css: document.css),
              let background = SVG(xml: String(source[..<firstRow.lowerBound]) + "</svg>") else { return nil }

        var attributesByClass = [String: TextStyle.Attributes]()
        var spans = [Span]()
        for row in document.rows {
            for span in row.spans {
                guard !span.text.isEmpty else { continue }
                // SVG 的 preserve 保留空格，并把换行和制表符映射为空格。
                let text = span.text
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                if text.utf8.allSatisfy({ $0 == 32 }) { continue }
                guard let attributes = attributesByClass[span.classes] ?? style.attributes(for: span.classes) else { return nil }
                attributesByClass[span.classes] = attributes
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes.values))
                let baseline = row.y.points(fontSize: style.fontSize) + attributes.baselineOffset
                spans.append(Span(position: CGPoint(x: span.x.points(fontSize: style.fontSize), y: baseline), line: line))
            }
        }
        self.background = background
        self.viewBox = document.viewBox
        self.spans = spans
    }

    func draw(in context: CGContext, rect: CGRect) {
        context.draw(background, in: rect)
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / background.size.width, y: rect.height / background.size.height)
        if let viewBox {
            // SVG 缺省的 preserveAspectRatio 是 xMidYMid meet。
            let scale = min(background.size.width / viewBox.width, background.size.height / viewBox.height)
            context.translateBy(
                x: (background.size.width - viewBox.width * scale) / 2 - viewBox.minX * scale,
                y: (background.size.height - viewBox.height * scale) / 2 - viewBox.minY * scale
            )
            context.scaleBy(x: scale, y: scale)
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for span in spans {
            context.textPosition = span.position
            CTLineDraw(span.line, context)
        }
        context.restoreGState()
    }

    fileprivate static func length(_ value: String?) -> CGFloat? {
        guard let value, let number = Double(value.hasSuffix("px") ? String(value.dropLast(2)) : value),
              number.isFinite else { return nil }
        return CGFloat(number)
    }

    /// 行列坐标可能写成 em（预处理只换算 ch，em 交给渲染器按字号算），读完样式表才知道字号。
    fileprivate struct Length {
        let number: CGFloat
        let isEm: Bool

        init?(_ value: String?) {
            guard let value else { return nil }
            isEm = value.hasSuffix("em")
            guard let number = SVGTerminalReport.length(isEm ? String(value.dropLast(2)) : value) else { return nil }
            self.number = number
        }

        func points(fontSize: CGFloat) -> CGFloat {
            isEm ? number * fontSize : number
        }
    }

    private struct Span {
        let position: CGPoint
        let line: CTLine
    }

    private final class Document: NSObject, XMLParserDelegate {
        struct SourceSpan {
            let x: Length
            let classes: String
            var text = ""
        }
        struct SourceRow {
            let y: Length
            var spans = [SourceSpan]()
        }

        private var stack = [String]()
        private var row: SourceRow?
        private var span: SourceSpan?
        private var hasStyle = false
        private var hasRows = false
        private(set) var css = ""
        private(set) var viewBox: CGRect?
        private(set) var rows = [SourceRow]()
        var isComplete: Bool { stack.isEmpty && hasStyle && !rows.isEmpty }

        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            guard namespaceURI == "http://www.w3.org/2000/svg",
                  qualifiedName == nil || qualifiedName == element else { parser.abortParsing(); return }
            let accepted: Bool
            switch (stack.last, element) {
            case (nil, "svg"):
                accepted = readRoot(attributes)
            case ("svg", "style") where !hasStyle && !hasRows:
                hasStyle = true
                accepted = attributes.isEmpty
            case ("svg", "rect"), ("svg", "g"), ("g", "rect"):
                accepted = !hasRows
            case ("svg", "text"):
                hasRows = true
                accepted = readRow(attributes)
            case ("text", "tspan"):
                accepted = readSpan(attributes)
            default:
                accepted = false
            }
            guard accepted else { parser.abortParsing(); return }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            switch stack.last {
            case "style": css += string
            case "tspan": span?.text += string
            default:
                if !string.allSatisfy(\.isWhitespace) { parser.abortParsing() }
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "tspan", let span {
                row?.spans.append(span)
                self.span = nil
            } else if element == "text", let row {
                guard !row.spans.isEmpty else { parser.abortParsing(); return }
                rows.append(row)
                self.row = nil
            }
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            parser.abortParsing()
        }

        private func readRoot(_ attributes: [String: String]) -> Bool {
            guard Set(attributes.keys).isSubset(of: ["width", "height", "viewBox", "xml:space"]),
                  attributes["xml:space"] == "preserve",
                  let width = Length(attributes["width"]), width.number > 0,
                  let height = Length(attributes["height"]), height.number > 0 else { return false }
            if let value = attributes["viewBox"] {
                let parts = value.split { $0.isWhitespace || $0 == "," }
                let numbers = parts.compactMap { SVGTerminalReport.length(String($0)) }
                guard parts.count == 4, numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return false }
                viewBox = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            }
            return true
        }

        private func readRow(_ attributes: [String: String]) -> Bool {
            guard Set(attributes.keys) == ["x", "y", "xml:space"],
                  attributes["xml:space"] == "preserve",
                  Length(attributes["x"])?.number == 0,
                  let y = Length(attributes["y"]) else { return false }
            row = SourceRow(y: y)
            return true
        }

        private func readSpan(_ attributes: [String: String]) -> Bool {
            guard Set(attributes.keys).isSubset(of: ["x", "class"]),
                  let x = Length(attributes["x"]) else { return false }
            span = SourceSpan(x: x, classes: attributes["class"] ?? "")
            return true
        }

    }
}

private nonisolated struct TextStyle {
    struct Attributes {
        let values: [NSAttributedString.Key: Any]
        let baselineOffset: CGFloat
    }

    let fontSize: CGFloat
    private let fill: CGColor
    private let classRules: [(name: String, values: [String: String])]
    private let displayFonts: [String]
    private var fontsByTraits = [UInt32: CTFont]()

    init?(css: String) {
        var universal = [String: String]()
        var text = [String: String]()
        var classes = [(String, [String: String])]()
        for rule in css.split(separator: "}") {
            if rule.allSatisfy(\.isWhitespace) { continue }
            let parts = rule.split(separator: "{", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let selector = parts[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ",")
            var values = [String: String]()
            // 规则末尾的分号后只剩空白，不算声明。
            for declaration in parts[1].split(separator: ";") where !declaration.allSatisfy(\.isWhitespace) {
                let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard pair.count == 2 else { return nil }
                values[pair[0]] = pair[1]
            }
            switch selector {
            case "*" where universal.isEmpty: universal = values
            case "text,tspan", "tspan,text": text.merge(values, uniquingKeysWith: { _, last in last })
            default:
                let name = selector.dropFirst()
                guard selector.first == ".", !name.isEmpty,
                      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
                classes.append((String(name), values))
            }
        }
        guard Set(universal.keys) == ["font-family", "font-size"],
              let family = universal["font-family"],
              let size = SVGTerminalReport.length(universal["font-size"]), size > 0,
              Set(text.keys) == ["font-variant-ligatures", "dominant-baseline", "white-space", "fill"],
              text["font-variant-ligatures"] == "none", text["dominant-baseline"] == "central",
              text["white-space"] == "pre", let color = Self.color(text["fill"]) else { return nil }
        let families = family.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard families == ["SimHei", "Consolas", "DejaVu Sans Mono", "SF Mono", "monospace"] else { return nil }
        displayFonts = Array(families.dropLast()) + ["Courier"]
        fontSize = size
        fill = color
        classRules = classes
    }

    mutating func attributes(for classNames: String) -> Attributes? {
        let names = Set(classNames.split(whereSeparator: \.isWhitespace).map(String.init))
        var color = fill
        var traits: CTFontSymbolicTraits = []
        var underline = false
        for rule in classRules where names.contains(rule.name) {
            for (property, value) in rule.values {
                switch (property, value) {
                case ("font-weight", "bold"): traits.insert(.traitBold)
                case ("font-style", "italic"): traits.insert(.traitItalic)
                case ("text-decoration", "underline"): underline = true
                case ("fill", _):
                    guard let fill = Self.color(value) else { return nil }
                    color = fill
                default: return nil
                }
            }
        }
        guard let font = font(for: traits) else { return nil }
        return Attributes(values: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color,
            .init(kCTLigatureAttributeName as String): 0,
            .init(kCTUnderlineStyleAttributeName as String): underline ? 1 : 0
        ], baselineOffset: (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2)
    }

    private mutating func font(for traits: CTFontSymbolicTraits) -> CTFont? {
        if let font = fontsByTraits[traits.rawValue] { return font }
        let fonts = displayFonts.compactMap { name -> CTFont? in
            let base = CTFontCreateWithName(name as CFString, fontSize, nil)
            guard (CTFontCopyFamilyName(base) as String == name ||
                   (CTFontCopyPostScriptName(base) as String).caseInsensitiveCompare(name) == .orderedSame) else { return nil }
            guard !traits.isEmpty else { return base }
            return CTFontCreateCopyWithSymbolicTraits(base, fontSize, nil, traits, traits) ?? base
        }
        guard let font = fonts.first else { return nil }
        let cascade = CTFontDescriptorCreateWithAttributes([
            kCTFontCascadeListAttribute: fonts.dropFirst().map(CTFontCopyFontDescriptor)
        ] as CFDictionary)
        let resolved = CTFontCreateCopyWithAttributes(font, fontSize, nil, cascade)
        fontsByTraits[traits.rawValue] = resolved
        return resolved
    }

    private static func color(_ value: String?) -> CGColor? {
        guard let value, value.count == 7, value.first == "#",
              let hex = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return CGColor(
            srgbRed: CGFloat(hex >> 16) / 255,
            green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }
}
