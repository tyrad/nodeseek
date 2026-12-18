//
//  SVGImageNormalizer.swift
//  nodeseek
//

import Foundation

/// 绘制前修正 SwiftDraw 无法解析或会画错的写法。
/// 每一步都对应一个 SwiftDraw 的实际限制，新增或删除步骤前用真实样本对比画面。
nonisolated enum SVGImageNormalizer {
    static func normalizedData(from data: Data) -> Data {
        guard var svgText = String(data: data, encoding: .utf8) else {
            return data
        }

        svgText = normalizedText(from: svgText)
        return Data(svgText.utf8)
    }

    static func normalizedText(from svgText: String) -> String {
        var normalizedText = svgText

        normalizedText = removingInvalidControlCharacters(in: normalizedText)
        normalizedText = removingDownloadedImages(in: normalizedText)
        normalizedText = removingStyleComments(in: normalizedText)
        normalizedText = removingInlineFontFaces(in: normalizedText)
        normalizedText = rewritingMarkupValues(
            in: normalizedText,
            when: templateNumericExpressionRegex,
            // 算式自带花括号，按声明块拆分会把它当成块体；算式模式足够具体，整段样式直接替换。
            stylesheet: replacingTemplateNumericExpressions,
            lengthAttribute: replacingTemplateNumericExpressions
        )
        normalizedText = rewritingMarkupValues(
            in: normalizedText,
            when: quotedCSSLengthRegex,
            stylesheet: replacingQuotedCSSLengths
        )
        normalizedText = SVGTerminalReportFormat.aligningRows(in: normalizedText)
        let chWidth = baseFontSize(in: normalizedText) * 0.6
        let replacingWidths = { (value: String) in replacingCharacterWidths(in: value, chWidth: chWidth) }
        normalizedText = rewritingMarkupValues(
            in: normalizedText,
            when: characterWidthUnitRegex,
            stylesheet: { rewritingDeclarationValues(in: $0, replacingWidths) },
            lengthAttribute: replacingWidths
        )

        return normalizedText
    }

    /// XML 不允许 Tab、换行、回车以外的控制字符，Check.Place 硬件报告里混有退格符，整张图会解析失败。
    private static func removingInvalidControlCharacters(in svgText: String) -> String {
        guard svgText.unicodeScalars.contains(where: isInvalidControlCharacter) else { return svgText }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: svgText.unicodeScalars.lazy.filter { !isInvalidControlCharacter($0) })
        return String(scalars)
    }

    private static func isInvalidControlCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 && scalar != "\t" && scalar != "\n" && scalar != "\r"
    }

    /// 绘制只使用当前文档内嵌的图片，不额外加载外部资源。
    private static func removingDownloadedImages(in svgText: String) -> String {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return downloadedImageRegex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: ""
        )
    }

    /// SwiftDraw 遇到样式块里的 `/* */` 或 `<!-- -->` 注释会整张图解析失败。
    private static func removingStyleComments(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        for match in styleBlockRegex.matches(in: normalizedText, options: [], range: fullRange).reversed() {
            guard let bodyRange = Range(match.range(at: 1), in: normalizedText) else { continue }
            let css = String(normalizedText[bodyRange])
            let stripped = cssCommentRegex.stringByReplacingMatches(
                in: css,
                options: [],
                range: NSRange(css.startIndex ..< css.endIndex, in: css),
                withTemplate: ""
            )
            normalizedText.replaceSubrange(bodyRange, with: stripped)
        }
        return normalizedText
    }

    /// SwiftDraw 每个文本都会重新解码一次内嵌字体，几百个文本的测评报告要画好几秒；去掉后改用系统字体。
    private static func removingInlineFontFaces(in svgText: String) -> String {
        guard svgText.contains("@font-face") else { return svgText }
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return inlineFontFaceRegex.stringByReplacingMatches(in: svgText, options: [], range: fullRange, withTemplate: "")
    }

    /// 只改尺寸属性和样式（`<style>` 内容、`style` 属性），正文、注释、CDATA、脚本和其他属性保持原样。
    private static func rewritingMarkupValues(
        in svgText: String,
        when trigger: NSRegularExpression,
        stylesheet rewriteStyle: @escaping (String) -> String,
        lengthAttribute rewriteLength: ((String) -> String)? = nil
    ) -> String {
        let source = svgText as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        guard trigger.firstMatch(in: svgText, range: fullRange) != nil else { return svgText }

        var edits = [(range: NSRange, rewrite: (String) -> String)]()
        func add(_ range: NSRange, _ rewrite: @escaping (String) -> String) {
            guard trigger.firstMatch(in: svgText, range: range) != nil else { return }
            edits.append((range, rewrite))
        }
        for markup in markupRegex.matches(in: svgText, range: fullRange) {
            if markup.range(at: 1).location != NSNotFound {
                add(markup.range(at: 1), rewriteStyle)
                continue
            }
            guard markup.range(at: 2).location != NSNotFound else { continue }
            for attribute in attributeRegex.matches(in: svgText, range: markup.range(at: 2)) {
                let name = source.substring(with: attribute.range(at: 1))
                if name == "style" {
                    add(attribute.range(at: 3), rewriteStyle)
                } else if let rewriteLength, lengthAttributes.contains(name) {
                    add(attribute.range(at: 3), rewriteLength)
                }
            }
        }
        guard !edits.isEmpty else { return svgText }

        // 正则返回 UTF-16 位置。沿原文拼接一次，避免每改一处就重新扫描含中文的长串。
        var output = ""
        output.reserveCapacity(svgText.utf8.count)
        var offset = 0
        for edit in edits {
            output += source.substring(with: NSRange(location: offset, length: edit.range.location - offset))
            output += edit.rewrite(source.substring(with: edit.range))
            offset = NSMaxRange(edit.range)
        }
        output += source.substring(from: offset)
        return output
    }

    /// 样式表只改花括号里的声明值；`style` 属性本身就是声明列表。选择器、`url(...)` 和引号里的文字不动。
    private static func rewritingDeclarationValues(in css: String, _ rewrite: (String) -> String) -> String {
        guard css.contains("{") else { return rewritingDeclarationList(css, rewrite) }
        return splicing(css, ranges: blockBodyRegex.matches(in: css, range: NSRange(location: 0, length: (css as NSString).length)).map { $0.range(at: 1) }) {
            rewritingDeclarationList($0, rewrite)
        }
    }

    private static func rewritingDeclarationList(_ declarations: String, _ rewrite: (String) -> String) -> String {
        let fullRange = NSRange(location: 0, length: (declarations as NSString).length)
        return splicing(declarations, ranges: declarationValueRegex.matches(in: declarations, range: fullRange).map { $0.range(at: 1) }) { value in
            // 引号和 url(...) 原样保留，其余片段交给 rewrite。
            let length = (value as NSString).length
            var gaps = [NSRange]()
            var offset = 0
            for literal in cssLiteralRegex.matches(in: value, range: NSRange(location: 0, length: length)) {
                gaps.append(NSRange(location: offset, length: literal.range.location - offset))
                offset = NSMaxRange(literal.range)
            }
            gaps.append(NSRange(location: offset, length: length - offset))
            return splicing(value, ranges: gaps, rewrite)
        }
    }

    /// 把 `ranges`（UTF-16 位置，升序且不重叠）里的文字交给 transform，其余原样拼回。
    private static func splicing(_ text: String, ranges: [NSRange], _ transform: (String) -> String) -> String {
        guard !ranges.isEmpty else { return text }
        let source = text as NSString
        var output = ""
        var offset = 0
        for range in ranges {
            output += source.substring(with: NSRange(location: offset, length: range.location - offset))
            output += transform(source.substring(with: range))
            offset = NSMaxRange(range)
        }
        output += source.substring(from: offset)
        return output
    }

    /// 取值是长度的属性。其他属性（引用、描述文字等）里的「2ch」不是长度。
    private static let lengthAttributes: Set<String> = [
        "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy", "fr", "dx", "dy",
        "width", "height", "textLength", "startOffset", "refX", "refY", "markerWidth", "markerHeight",
        "font-size", "stroke-width", "stroke-dasharray", "stroke-dashoffset", "letter-spacing", "word-spacing",
        "baseline-shift",
    ]

    /// 未渲染完的模板会留下 `width="{440 * 1}"` 这样的属性，SwiftDraw 会拒绝整张图，这里先算出数值。
    private static func replacingTemplateNumericExpressions(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = templateNumericExpressionRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let lhsRange = Range(match.range(at: 1), in: normalizedText),
                  let operatorRange = Range(match.range(at: 2), in: normalizedText),
                  let rhsRange = Range(match.range(at: 3), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText),
                  let lhs = Double(normalizedText[lhsRange]),
                  let rhs = Double(normalizedText[rhsRange])
            else {
                continue
            }

            let value: Double?
            switch normalizedText[operatorRange] {
            case "+":
                value = lhs + rhs
            case "-":
                value = lhs - rhs
            case "*":
                value = lhs * rhs
            case "/":
                value = rhs == 0 ? nil : lhs / rhs
            default:
                value = nil
            }

            guard let value, value.isFinite else { continue }
            normalizedText.replaceSubrange(replaceRange, with: numberString(value))
        }

        return normalizedText
    }

    /// 报告样式里有 `stroke-width: "0.5px"` 这种带引号的长度，按无效声明处理会变成默认线宽，这里去掉引号保留作者本意。
    private static func replacingQuotedCSSLengths(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = quotedCSSLengthRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let prefixRange = Range(match.range(at: 1), in: normalizedText),
                  let valueRange = Range(match.range(at: 2), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText)
            else {
                continue
            }
            normalizedText.replaceSubrange(
                replaceRange,
                with: "\(normalizedText[prefixRange])\(normalizedText[valueRange])"
            )
        }

        return normalizedText
    }

    /// SwiftDraw 不支持 `ch` 单位，报告用它定位会整张图解析失败，这里按基础字号换算成像素。
    /// `em` 由 SwiftDraw 按元素实际继承的字号计算，统一按基础字号换算反而会算错。
    private static func replacingCharacterWidths(in value: String, chWidth: Double) -> String {
        let source = value as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        var output = ""
        var offset = 0
        for match in characterWidthLengthRegex.matches(in: value, options: [], range: fullRange) {
            guard let number = Double(source.substring(with: match.range(at: 1))) else { continue }
            let pixels = number * chWidth
            guard pixels.isFinite, abs(pixels) < Double(Int.max) / 1000 else { continue }
            output += source.substring(with: NSRange(location: offset, length: match.range.location - offset))
            output += "\(numberString(pixels))px"
            offset = NSMaxRange(match.range)
        }
        output += source.substring(from: offset)
        return output
    }

    private static func baseFontSize(in svgText: String) -> Double {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        guard let match = fontSizeRegex.firstMatch(in: svgText, options: [], range: fullRange),
              let valueRange = Range(match.range(at: 1), in: svgText),
              let fontSize = Double(svgText[valueRange]),
              fontSize.isFinite,
              fontSize > 0
        else {
            return 14
        }
        return fontSize
    }

    private static func numberString(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded.rounded() == rounded {
            return String(Int(rounded))
        }
        return String(rounded)
    }

    // MARK: - Regexes

    private static let downloadedImageRegex = try! NSRegularExpression(
        pattern: #"<image\b(?=[^>]*\bhref\s*=\s*(["'])\s*(?!data:)[^"']*\1)[^>]*?(?:/>|>[\s\S]*?</image\s*>)"#,
        options: [.caseInsensitive]
    )

    private static let styleBlockRegex = try! NSRegularExpression(
        pattern: #"<style\b[^>]*>([\s\S]*?)</style>"#,
        options: [.caseInsensitive]
    )

    private static let inlineFontFaceRegex = try! NSRegularExpression(
        pattern: #"@font-face\s*\{[^}]*data:[^}]*\}"#,
        options: [.caseInsensitive]
    )

    private static let cssCommentRegex = try! NSRegularExpression(
        pattern: #"/\*[\s\S]*?\*/|<!--[\s\S]*?-->"#,
        options: []
    )

    private static let templateNumericExpressionRegex = try! NSRegularExpression(
        pattern: #"\{\s*(-?\d+(?:\.\d+)?)\s*([+\-*/])\s*(-?\d+(?:\.\d+)?)\s*\}"#,
        options: []
    )

    private static let quotedCSSLengthRegex = try! NSRegularExpression(
        pattern: #"(:\s*)"(-?\d+(?:\.\d+)?(?:px|pt|em|ch|%)?)""#,
        options: [.caseInsensitive]
    )

    /// 注释、CDATA 和脚本整体匹配后跳过；第 1 组是样式表，第 2 组是开始标签。
    private static let markupRegex = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<script\b[^>]*>[\s\S]*?</script\s*>|<style\b[^>]*>([\s\S]*?)</style\s*>|(<[A-Za-z][^>]*>)"#,
        options: [.caseInsensitive]
    )

    private static let attributeRegex = try! NSRegularExpression(
        pattern: #"([A-Za-z_][\w:.-]*)\s*=\s*(["'])([\s\S]*?)\2"#,
        options: []
    )

    private static let blockBodyRegex = try! NSRegularExpression(pattern: #"\{([^{}]*)\}"#)

    private static let declarationValueRegex = try! NSRegularExpression(pattern: #"(?:^|;)\s*[-\w]+\s*:([^;]*)"#)

    private static let cssLiteralRegex = try! NSRegularExpression(
        pattern: #"url\([^)]*\)|"[^"]*"|'[^']*'"#,
        options: [.caseInsensitive]
    )

    /// 先用以字母开头的模式判断有没有 ch：以数字开头的模式在几百 KB 的路径数字上逐位尝试，慢一到两个数量级。
    private static let characterWidthUnitRegex = try! NSRegularExpression(
        pattern: #"ch\b"#,
        options: [.caseInsensitive]
    )

    private static let characterWidthLengthRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(-?\d+(?:\.\d+)?)ch\b"#,
        options: [.caseInsensitive]
    )

    private static let fontSizeRegex = try! NSRegularExpression(
        pattern: #"font-size\s*:\s*(\d+(?:\.\d+)?)px\b"#,
        options: [.caseInsensitive]
    )
}
