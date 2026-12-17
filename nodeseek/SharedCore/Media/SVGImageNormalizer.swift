//
//  SVGImageNormalizer.swift
//  nodeseek
//

import Foundation

nonisolated enum SVGImageNormalizer {
    private enum Limits {
        /// SVGKit 的 `CSSStyleDeclaration` 使用 256 字节定长缓冲，超长值会中断整条规则解析。
        static let maxCSSValueBytes = 220
    }

    static func normalizedData(from data: Data) -> Data {
        guard var svgText = String(data: data, encoding: .utf8) else {
            return data
        }

        svgText = normalizedText(from: svgText)
        return Data(svgText.utf8)
    }

    static func normalizedText(from svgText: String) -> String {
        var normalizedText = svgText
        let rootDescriptor = rootSVGDescriptor(in: normalizedText)

        normalizedText = removingUnsupportedPatterns(in: normalizedText)
        normalizedText = removingNonVisualMetadata(in: normalizedText)
        normalizedText = removingDownloadedImages(in: normalizedText)
        normalizedText = normalizingStyleBlocks(in: normalizedText, root: rootDescriptor)
        normalizedText = replacingRGBAColors(in: normalizedText)
        normalizedText = replacingTemplateNumericExpressions(in: normalizedText)
        normalizedText = replacingQuotedCSSLengths(in: normalizedText)
        normalizedText = replacingFontRelativeLengths(in: normalizedText)

        return normalizedText
    }

    // MARK: - Root SVG Descriptor

    private struct RootSVGDescriptor {
        let id: String?
        let classes: Set<String>
    }

    private static func rootSVGDescriptor(in svgText: String) -> RootSVGDescriptor {
        guard let openingTag = SVGContentInspector.inspect(data: Data(svgText.utf8), mimeType: "image/svg+xml")?.metadata.openingTag else {
            return RootSVGDescriptor(id: nil, classes: [])
        }
        let id = attribute("id", in: openingTag)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let classRaw = attribute("class", in: openingTag) ?? ""
        let classes = Set(
            classRaw
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
                .filter { !$0.isEmpty }
        )
        return RootSVGDescriptor(id: id?.isEmpty == false ? id : nil, classes: classes)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"\b"# + escapedName + #"\s*=\s*['"]([^'"]*)['"]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let source = tag as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        guard let match = regex.firstMatch(in: tag, options: [], range: fullRange),
              match.numberOfRanges >= 2
        else {
            return nil
        }
        return source.substring(with: match.range(at: 1))
    }

    // MARK: - Non-Visual Metadata

    /// SVGKit 的 `SVGTextElement` 直接读取 `DOM textContent`，会把 `<title>` / `<desc>` 拼进可见文本。
    private static func removingNonVisualMetadata(in svgText: String) -> String {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return nonVisualMetadataRegex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: ""
        )
    }

    /// SVGKit 绘制 `<image>` 时会同步读取非 `data:` 地址（含网络下载），而绘制在主线程进行，
    /// 会卡住界面；也不该让 SVG 私下发请求。只保留内嵌数据的图片。
    private static func removingDownloadedImages(in svgText: String) -> String {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return downloadedImageRegex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: ""
        )
    }

    // MARK: - Style Normalization

    /// 规范化 `<style>` 块，弥补 SVGKit 在 `@font-face`、CSS 后代选择器、`font:` 简写与定长缓冲上的缺陷。
    private static func normalizingStyleBlocks(in svgText: String, root: RootSVGDescriptor) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = styleBlockRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let bodyRange = Range(match.range(at: 1), in: normalizedText) else { continue }
            let rawCSS = String(normalizedText[bodyRange])
            let normalizedCSS = normalizeStylesheet(rawCSS, root: root)
            normalizedText.replaceSubrange(bodyRange, with: normalizedCSS)
        }

        return normalizedText
    }

    private static func normalizeStylesheet(_ css: String, root: RootSVGDescriptor) -> String {
        let strippedComments = cssCommentRegex.stringByReplacingMatches(
            in: css,
            options: [],
            range: NSRange(css.startIndex ..< css.endIndex, in: css),
            withTemplate: ""
        )

        var outputRules: [String] = []
        var index = strippedComments.startIndex
        let end = strippedComments.endIndex

        while index < end {
            skipWhitespace(in: strippedComments, index: &index)
            guard index < end else { break }

            if strippedComments[index] == "@" {
                skipAtRule(in: strippedComments, index: &index)
                continue
            }

            let selectorStart = index
            var quote: Character?
            while index < end {
                let ch = strippedComments[index]
                if let activeQuote = quote {
                    if ch == "\\" {
                        strippedComments.formIndex(after: &index)
                    } else if ch == activeQuote {
                        quote = nil
                    }
                } else if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == "{" {
                    break
                }
                if index < end {
                    strippedComments.formIndex(after: &index)
                }
            }

            guard index < end, strippedComments[index] == "{" else { break }
            let rawSelector = String(strippedComments[selectorStart ..< index])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            strippedComments.formIndex(after: &index) // skip '{'
            let bodyStart = index
            var depth = 1
            quote = nil
            while index < end, depth > 0 {
                let ch = strippedComments[index]
                if let activeQuote = quote {
                    if ch == "\\" {
                        strippedComments.formIndex(after: &index)
                    } else if ch == activeQuote {
                        quote = nil
                    }
                } else if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        break
                    }
                }
                if index < end {
                    strippedComments.formIndex(after: &index)
                }
            }

            let rawBody = String(strippedComments[bodyStart ..< index])
            if index < end, strippedComments[index] == "}" {
                strippedComments.formIndex(after: &index)
            }

            let normalizedSelector = normalizeSelectorList(rawSelector, root: root)
            let normalizedDeclarations = normalizeDeclarationBlock(rawBody)
            if !normalizedSelector.isEmpty, !normalizedDeclarations.isEmpty {
                outputRules.append("\(normalizedSelector){\(normalizedDeclarations)}")
            }
        }

        return outputRules.joined(separator: "\n")
    }

    private static func skipWhitespace(in text: String, index: inout String.Index) {
        while index < text.endIndex, text[index].isWhitespace {
            text.formIndex(after: &index)
        }
    }

    private static func skipAtRule(in text: String, index: inout String.Index) {
        var quote: Character?
        var depth = 0
        while index < text.endIndex {
            let ch = text[index]
            if let activeQuote = quote {
                if ch == "\\" {
                    text.formIndex(after: &index)
                } else if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                text.formIndex(after: &index)
                if depth <= 0 {
                    return
                }
                continue
            } else if ch == ";" && depth == 0 {
                text.formIndex(after: &index)
                return
            }
            if index < text.endIndex {
                text.formIndex(after: &index)
            }
        }
    }

    private static func normalizeSelectorList(_ selectorList: String, root: RootSVGDescriptor) -> String {
        let selectors = splitTopLevel(selectorList, separator: ",")
            .map { normalizeSingleSelector($0, root: root) }
            .filter { !$0.isEmpty }
        return selectors.joined(separator: ",")
    }

    private static func normalizeSingleSelector(_ rawSelector: String, root: RootSVGDescriptor) -> String {
        let trimmed = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 将 `>` 子组合符视作层级分隔，避免影响根 `<svg>` 前缀剥离。
        let normalizedCombinators = trimmed.replacingOccurrences(of: ">", with: " ")
        var segments = normalizedCombinators
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }

        while segments.count > 1, matchesRootSVG(segment: segments[0], root: root) {
            segments.removeFirst()
        }

        return segments.joined(separator: " ")
    }

    private static func matchesRootSVG(segment: String, root: RootSVGDescriptor) -> Bool {
        guard !segment.isEmpty,
              !segment.contains(":"),
              !segment.contains("[")
        else {
            return false
        }

        var cursor = segment.startIndex
        let end = segment.endIndex
        var matchedAnyToken = false

        // 可选的标签名（仅允许 `svg`）
        if cursor < end, segment[cursor] != ".", segment[cursor] != "#" {
            let start = cursor
            while cursor < end, segment[cursor] != ".", segment[cursor] != "#" {
                segment.formIndex(after: &cursor)
            }
            let tag = String(segment[start ..< cursor]).lowercased()
            guard tag == "svg" else { return false }
            matchedAnyToken = true
        }

        // 紧跟的 `#id` / `.class`
        while cursor < end {
            let prefix = segment[cursor]
            guard prefix == "." || prefix == "#" else { return false }
            segment.formIndex(after: &cursor)
            let nameStart = cursor
            while cursor < end, segment[cursor] != ".", segment[cursor] != "#" {
                segment.formIndex(after: &cursor)
            }
            let name = String(segment[nameStart ..< cursor])
            guard !name.isEmpty else { return false }

            if prefix == "#" {
                guard let rootID = root.id, rootID == name else { return false }
            } else {
                guard root.classes.contains(name) else { return false }
            }
            matchedAnyToken = true
        }

        return matchedAnyToken
    }

    private static func normalizeDeclarationBlock(_ block: String) -> String {
        let rawDeclarations = splitTopLevel(block, separator: ";")
        var normalizedDeclarations: [String] = []

        for rawDeclaration in rawDeclarations {
            let trimmed = rawDeclaration.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colonIndex = trimmed.firstIndex(of: ":") else { continue }

            let name = trimmed[..<colonIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawValue = trimmed[trimmed.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !rawValue.isEmpty else { continue }

            let value = strippingImportantSuffix(from: rawValue)
            guard !value.isEmpty else { continue }

            if name.lowercased() == "font" {
                let expanded = expandFontShorthand(value)
                if !expanded.isEmpty {
                    normalizedDeclarations.append(contentsOf: expanded)
                    continue
                }
            }

            if name.lowercased() == "font-family" {
                let boundedFamily = boundedFontFamilyList(value)
                if !boundedFamily.isEmpty {
                    normalizedDeclarations.append("font-family:\(boundedFamily)")
                }
                continue
            }

            guard name.utf8.count <= Limits.maxCSSValueBytes,
                  value.utf8.count <= Limits.maxCSSValueBytes
            else {
                continue
            }
            normalizedDeclarations.append("\(name):\(value)")
        }

        return normalizedDeclarations.joined(separator: ";")
    }

    private static func strippingImportantSuffix(from value: String) -> String {
        let range = NSRange(value.startIndex ..< value.endIndex, in: value)
        return importantSuffixRegex
            .stringByReplacingMatches(in: value, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将 CSS `font:` 简写拆解为 SVGKit `SVGTextElement` 可识别的独立属性。
    private static func expandFontShorthand(_ value: String) -> [String] {
        let tokens = tokenizeCSSValues(value)
        guard let sizeIndex = tokens.firstIndex(where: isFontSizeToken) else {
            return []
        }

        var fontStyle: String?
        var fontWeight: String?

        for token in tokens[..<sizeIndex] {
            let lower = token.lowercased()
            if lower == "italic" || lower == "oblique" {
                fontStyle = lower
            } else if lower == "bold" || lower == "bolder" || lower == "lighter" {
                fontWeight = lower
            } else if let weightValue = Double(lower), weightValue >= 1, weightValue <= 1000 {
                fontWeight = token
            }
        }

        let sizeToken = tokens[sizeIndex]
        let fontSize = sizeToken.split(separator: "/", maxSplits: 1).first.map(String.init) ?? sizeToken

        var results: [String] = []
        if let fontStyle {
            results.append("font-style:\(fontStyle)")
        }
        if let fontWeight {
            results.append("font-weight:\(fontWeight)")
        }
        results.append("font-size:\(fontSize)")

        if sizeIndex + 1 < tokens.count {
            let familyRaw = tokens[(sizeIndex + 1)...].joined(separator: " ")
            let boundedFamily = boundedFontFamilyList(familyRaw)
            if !boundedFamily.isEmpty {
                results.append("font-family:\(boundedFamily)")
            }
        }

        return results
    }

    private static func tokenizeCSSValues(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?

        for ch in text {
            if let activeQuote = quote {
                current.append(ch)
                if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func isFontSizeToken(_ token: String) -> Bool {
        let base = token.split(separator: "/", maxSplits: 1).first.map(String.init) ?? token
        let range = NSRange(base.startIndex ..< base.endIndex, in: base)
        return fontSizeTokenRegex.firstMatch(in: base, options: [], range: range) != nil
    }

    private static func boundedFontFamilyList(_ rawFamily: String) -> String {
        let trimmed = rawFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count > Limits.maxCSSValueBytes else { return trimmed }

        let parts = splitTopLevel(trimmed, separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var kept: [String] = []
        var totalBytes = 0
        for part in parts {
            let extraBytes = part.utf8.count + (kept.isEmpty ? 0 : 1)
            guard totalBytes + extraBytes <= Limits.maxCSSValueBytes else { break }
            kept.append(part)
            totalBytes += extraBytes
        }
        return kept.joined(separator: ",")
    }

    private static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var currentStart = text.startIndex
        var index = text.startIndex
        var quote: Character?
        var parenDepth = 0

        while index < text.endIndex {
            let ch = text[index]
            if let activeQuote = quote {
                if ch == "\\" {
                    text.formIndex(after: &index)
                } else if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "(" {
                parenDepth += 1
            } else if ch == ")", parenDepth > 0 {
                parenDepth -= 1
            } else if ch == separator, parenDepth == 0 {
                parts.append(String(text[currentStart ..< index]))
                currentStart = text.index(after: index)
            }
            if index < text.endIndex {
                text.formIndex(after: &index)
            }
        }
        parts.append(String(text[currentStart ..< text.endIndex]))
        return parts
    }

    // MARK: - Existing Normalizations

    private static func removingUnsupportedPatterns(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = patternElementRegex.matches(in: normalizedText, options: [], range: fullRange)
        var patternIDs: [String] = []

        for match in matches.reversed() {
            if let idRange = Range(match.range(at: 1), in: normalizedText) {
                patternIDs.append(String(normalizedText[idRange]))
            }
            if let replaceRange = Range(match.range, in: normalizedText) {
                normalizedText.removeSubrange(replaceRange)
            }
        }

        for patternID in patternIDs {
            normalizedText = replacingPaintServerReferences(
                in: normalizedText,
                id: patternID,
                attribute: "fill"
            )
            normalizedText = replacingPaintServerReferences(
                in: normalizedText,
                id: patternID,
                attribute: "stroke"
            )
        }

        return normalizedText
    }

    private static func replacingPaintServerReferences(
        in svgText: String,
        id: String,
        attribute: String
    ) -> String {
        let escapedAttribute = NSRegularExpression.escapedPattern(for: attribute)
        let escapedPaintServer = NSRegularExpression.escapedPattern(for: "url(#\(id))")
        let pattern = #"\b"# + escapedAttribute + #"\s*=\s*(["'])"# + escapedPaintServer + #"\1"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return svgText
        }
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return regex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: "\(attribute)=\"none\""
        )
    }

    private static func replacingRGBAColors(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = rgbaAttributeRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let attributeRange = Range(match.range(at: 1), in: normalizedText),
                  let quoteRange = Range(match.range(at: 2), in: normalizedText),
                  let redRange = Range(match.range(at: 3), in: normalizedText),
                  let greenRange = Range(match.range(at: 4), in: normalizedText),
                  let blueRange = Range(match.range(at: 5), in: normalizedText),
                  let alphaRange = Range(match.range(at: 6), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText),
                  let red = Double(normalizedText[redRange]),
                  let green = Double(normalizedText[greenRange]),
                  let blue = Double(normalizedText[blueRange]),
                  let alpha = Double(normalizedText[alphaRange])
            else {
                continue
            }

            let attribute = String(normalizedText[attributeRange])
            let quote = String(normalizedText[quoteRange])
            let replacement = replacementColorAttribute(
                name: attribute,
                quote: quote,
                red: red,
                green: green,
                blue: blue,
                alpha: alpha
            )
            normalizedText.replaceSubrange(replaceRange, with: replacement)
        }

        return normalizedText
    }

    private static func replacementColorAttribute(
        name: String,
        quote: String,
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double
    ) -> String {
        let opacityAttribute: String
        switch name.lowercased() {
        case "stroke":
            opacityAttribute = "stroke-opacity"
        case "stop-color":
            opacityAttribute = "stop-opacity"
        default:
            opacityAttribute = "fill-opacity"
        }

        return "\(name)=\(quote)rgb(\(clampedColorComponent(red)),\(clampedColorComponent(green)),\(clampedColorComponent(blue)))\(quote) \(opacityAttribute)=\(quote)\(numberString(clampedAlpha(alpha)))\(quote)"
    }

    private static func replacingFontRelativeLengths(in svgText: String) -> String {
        var normalizedText = svgText
        let fontSize = baseFontSize(in: normalizedText)
        let chWidth = fontSize * 0.6
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = fontRelativeLengthRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let valueRange = Range(match.range(at: 1), in: normalizedText),
                  let unitRange = Range(match.range(at: 2), in: normalizedText),
                  let value = Double(normalizedText[valueRange]),
                  let replaceRange = Range(match.range, in: normalizedText)
            else {
                continue
            }

            let factor = normalizedText[unitRange].lowercased() == "ch" ? chWidth : fontSize
            normalizedText.replaceSubrange(replaceRange, with: "\(numberString(value * factor))px")
        }

        return normalizedText
    }

    private static func clampedColorComponent(_ value: Double) -> Int {
        Int(min(max(value.rounded(), 0), 255))
    }

    private static func clampedAlpha(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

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

    private static let nonVisualMetadataRegex = try! NSRegularExpression(
        pattern: #"<(?:title|desc)\b[^>]*/>|<(?:title|desc)\b[^>]*>[\s\S]*?</(?:title|desc)>"#,
        options: [.caseInsensitive]
    )

    private static let downloadedImageRegex = try! NSRegularExpression(
        pattern: #"<image\b(?=[^>]*\bhref\s*=\s*(["'])\s*(?!data:)[^"']*\1)[^>]*?(?:/>|>[\s\S]*?</image\s*>)"#,
        options: [.caseInsensitive]
    )

    private static let styleBlockRegex = try! NSRegularExpression(
        pattern: #"<style\b[^>]*>([\s\S]*?)</style>"#,
        options: [.caseInsensitive]
    )

    private static let cssCommentRegex = try! NSRegularExpression(
        pattern: #"/\*[\s\S]*?\*/"#,
        options: []
    )

    private static let importantSuffixRegex = try! NSRegularExpression(
        pattern: #"\s*!\s*important\s*$"#,
        options: [.caseInsensitive]
    )

    private static let fontSizeTokenRegex = try! NSRegularExpression(
        pattern: #"^\d+(?:\.\d+)?(?:px|pt|em|rem|ex|ch|%)$"#,
        options: [.caseInsensitive]
    )

    private static let fontRelativeLengthRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(-?\d+(?:\.\d+)?)(ch|em)\b"#,
        options: [.caseInsensitive]
    )

    private static let fontSizeRegex = try! NSRegularExpression(
        pattern: #"font-size\s*:\s*(\d+(?:\.\d+)?)px\b"#,
        options: [.caseInsensitive]
    )

    private static let templateNumericExpressionRegex = try! NSRegularExpression(
        pattern: #"\{\s*(-?\d+(?:\.\d+)?)\s*([+\-*/])\s*(-?\d+(?:\.\d+)?)\s*\}"#,
        options: []
    )

    private static let quotedCSSLengthRegex = try! NSRegularExpression(
        pattern: #"(:\s*)"(-?\d+(?:\.\d+)?(?:px|pt|em|ch|%)?)""#,
        options: [.caseInsensitive]
    )

    private static let patternElementRegex = try! NSRegularExpression(
        pattern: #"<pattern\b[^>]*\bid\s*=\s*['"]([^'"]+)['"][^>]*>[\s\S]*?</pattern>"#,
        options: [.caseInsensitive]
    )

    private static let rgbaAttributeRegex = try! NSRegularExpression(
        pattern: #"\b(fill|stroke|stop-color)\s*=\s*(["'])rgba\(\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d?(?:\.\d+)?)\s*\)\2"#,
        options: [.caseInsensitive]
    )
}
