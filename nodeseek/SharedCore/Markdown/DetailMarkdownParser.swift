import Foundation
import Kanna
import Markdown

nonisolated struct DetailMarkdownParser: Sendable {
    typealias Block = DetailDocument.Block
    typealias Inline = DetailDocument.Inline
    typealias Style = DetailDocument.Style
    let baseURL: URL
    var mediaURLs: [URL: URL] = [:]
    var rendersTaskListMarkers = true
    /// 网页 linkify 生成的无协议域名链接，按显示文字索引。
    private var fuzzyLinks: [String: URL] = [:]

    private var sourceLines: [Substring] = []
    /// 当前节点外层的引用和列表层数。
    private var depth = 0
    private var quoteDepth = 0

    nonisolated private enum ParseError: Error { case unsupported }

    func render(_ source: DetailFloorSource) -> DetailDocumentResult {
        guard let markdown = source.visibleMarkdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .webpage(html: source.html)
        }
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let containers = normalized.contains(":::")
        let parsed = MarkdownNesting.parse(normalized, options: containers ? [] : [.disableSmartOpts]) { input in
            let parser = withFuzzyLinks(from: source.html)
            if containers { return try? parser.parseContainers(input, html: source.html) }
            return try? parser.ordinary(input)
        }
        guard let parsed, let blocks = parsed, !blocks.isEmpty else { return .webpage(html: source.html) }
        return .native(DetailDocument(blocks: blocks))
    }

    // 网页 linkify 还会把 ping.nodeseek.com 这类不带协议的域名转成链接，判定依赖顶级域名表。
    // 直接沿用本楼网页已生成的这些链接，不自行猜测，避免把 README.md 之类误判为链接。
    private static let fuzzyAnchor = try! NSRegularExpression(pattern: #"<a href="/jump\?to=([^"]+)"[^>]*>([^<&]+)</a>"#)

    private func withFuzzyLinks(from html: String) -> Self {
        guard html.contains("/jump?to=") else { return self }
        var parser = self
        let string = html as NSString
        for match in Self.fuzzyAnchor.matches(in: html, range: NSRange(location: 0, length: string.length)) {
            let label = string.substring(with: match.range(at: 2))
            // 只认显示文字就是去掉协议后的地址的链接；[地址](https://…) 这类自定义文字不算。
            guard let target = string.substring(with: match.range(at: 1)).removingPercentEncoding,
                  let scheme = target.range(of: "://"), target[scheme.upperBound...] == label,
                  let url = destination(target) else { continue }
            parser.fuzzyLinks[label] = url
        }
        return parser
    }

    private indirect enum ContainerPart {
        case markdown(Int)
        case quote([ContainerPart])
        case nestedTitle(String)
        case details(Int, String, [ContainerPart])
        case tabs(Int, [(String, [ContainerPart])])

        func blocks(using fragments: [[Block]]) -> [Block] {
            switch self {
            case .markdown(let index): return fragments[index]
            case .quote(let children): return [.quote(children.flatMap { $0.blocks(using: fragments) })]
            case .nestedTitle(let title): return [.paragraph([.text(title, [], nil)])]
            case let .details(line, title, children):
                return [.details(line: line, title: title, blocks: children.flatMap { $0.blocks(using: fragments) })]
            case let .tabs(line, tabs):
                return [.tabs(line: line, sections: tabs.map { title, children in
                    .init(title: title, blocks: children.flatMap { $0.blocks(using: fragments) })
                })]
            }
        }
    }

    private struct WebTab {
        let title: String
        var nestedTitle: String?
        var literalPrefixes: [String] = []
    }

    // 仅在独立行识别站点容器。围栏内的冒号（包括与结束符相同的整行）属于代码。
    // 容器外出现站点未识别的 ::: 行（例如外部博客搬运的 :::note）时，以网页正文是否原样保留为依据决定按普通文字解析还是回退网页。
    private struct Chunk {
        let lines: [String]
        let outerQuoteDepth: Int
    }

    private func parseContainers(_ input: MarkdownNesting.Parsed, html: String) throws -> [Block] {
        let originalLines = input.text.components(separatedBy: "\n")
        var lines = originalLines
        var chunks: [Chunk] = []
        var index = 0
        var plainHTMLText: String?
        var tabGroups: [[WebTab]] = []
        var quotedGroups: Set<Int> = []
        var needsTabValidation = false
        lazy var hasWebTabs = html.contains("nsk-magic-tabs")
        lazy var webTabs: [Kanna.XMLElement] = {
            guard hasWebTabs, let document = try? HTML(html: html, encoding: .utf8) else { return [] }
            return Array(document.css(".nsk-magic-tabs"))
        }()
        let sourceDocument = input.document
        // 分栏只从引用的段落中识别，引用边界和代码示例交给 CommonMark 判断。
        lazy var quotedTabEnds: [Int: Int] = {
            var ends: [Int: Int] = [:]
            for quote in sourceDocument.children where quote is BlockQuote {
                guard let range = quote.range, quote.children.contains(where: { child in
                    guard child is Paragraph, let range = child.range else { return false }
                    return originalLines[(range.lowerBound.line - 1)..<range.upperBound.line].contains { line in
                        guard let text = Self.unquotedLine(line) else { return false }
                        return Self.tabMarker(text.trimmingCharacters(in: .whitespaces))?.name == "tabs"
                    }
                }) else { continue }
                ends[range.lowerBound.line - 1] = range.upperBound.line
            }
            return ends
        }()
        // 当折叠结束行与代码围栏冲突时，网页代码块的实际行数可区分正文和代码示例。
        lazy var webCode = Dictionary(grouping:
            (try? HTML(html: html, encoding: .utf8))?.xpath("//details//pre/code").compactMap(\.text) ?? [],
            by: { $0.filter { $0 == "\n" }.count })

        // 列表标记和围栏可以同处一行。由 CommonMark 判定代码结束行，保留列表缩进和内部的容器示例。
        lazy var listCodeEnds: [Int: Int] = {
            var ends: [Int: Int] = [:]
            func visit(_ node: Markup) {
                for child in node.children {
                    if child is OrderedList || child is UnorderedList || child is ListItem {
                        visit(child)
                    } else if node is ListItem, child is CodeBlock, let range = child.range {
                        ends[range.lowerBound.line - 1] = range.upperBound.line
                    }
                }
            }
            visit(sourceDocument)
            return ends
        }()

        func matchesWebCode(from start: Int, to boundary: Int) throws -> Bool {
            guard let candidates = webCode[boundary - start - 1] else { return false }
            let slice = lines[start..<boundary].joined(separator: "\n")
            guard let parsed = MarkdownNesting.checkedDocument(slice, options: []) else { throw ParseError.unsupported }
            guard let code = parsed.document.child(at: 0) as? CodeBlock else { return false }
            return candidates.contains(code.code)
        }

        func section(depth: Int, until endIndex: Int, outerQuoteDepth: Int = 0, insideDetails: Bool = false,
                     tab: (group: Int, index: Int, outer: Int, item: Int)? = nil) throws -> [ContainerPart] {
            guard depth <= 32 else { throw ParseError.unsupported }
            var result: [ContainerPart] = []
            var buffer: [String] = []
            func flush() {
                guard !buffer.isEmpty else { return }
                result.append(.markdown(chunks.count))
                chunks.append(Chunk(lines: buffer, outerQuoteDepth: outerQuoteDepth))
                buffer.removeAll(keepingCapacity: true)
            }
            while index < endIndex {
                let start = index
                let line = lines[index]
                index += 1
                let marker = line.trimmingCharacters(in: .whitespaces)
                guard Self.containerBoundary(line) else { buffer.append(line); continue }

                if depth == 0, marker.hasPrefix(">"), hasWebTabs, let end = quotedTabEnds[start] {
                    flush()
                    for i in start..<end {
                        guard let text = Self.unquotedLine(lines[i]) else { throw ParseError.unsupported }
                        lines[i] = text
                    }
                    index = start
                    let firstGroup = tabGroups.count
                    result.append(.quote(try section(depth: depth + 1, until: end, outerQuoteDepth: 1)))
                    quotedGroups.formUnion(firstGroup..<tabGroups.count)
                    needsTabValidation = true
                    continue
                }
                if let char = marker.first, char == "`" || char == "~" {
                    let count = marker.prefix(while: { $0 == char }).count
                    if count >= 3 && (char != "`" || !marker.dropFirst(count).contains("`")) {
                        // 已闭合的代码围栏保留整段；未闭合的围栏可随容器结束。
                        let end = lines[index..<endIndex].firstIndex { Self.closesFence($0, char: char, count: count) }
                        let limit = end ?? endIndex
                        index = end.map { $0 + 1 } ?? limit
                        var truncatedAt: Int?
                        // 网页先划分容器再解析代码。未闭合的围栏不能吞掉分栏之后的正文。
                        if let tab, end == nil {
                            truncatedAt = lines[(start + 1)..<endIndex].firstIndex { line in
                                Self.closesFence(line, char: ":", count: min(tab.outer, tab.item))
                            }
                            if truncatedAt != nil { needsTabValidation = true }
                        }
                        if insideDetails {
                            let boundaries = ((start + 1)..<limit).filter {
                                Self.containerBoundary(lines[$0]) && lines[$0].trimmingCharacters(in: .whitespaces) == ":::"
                            }
                            if !boundaries.isEmpty {
                                if html.isEmpty {
                                    truncatedAt = Self.siblingBoundary(lines, boundaries: boundaries, firstClose: end, char: char)
                                } else if try end.map({ try matchesWebCode(from: start, to: $0) }) != true {
                                    truncatedAt = try boundaries.first { try matchesWebCode(from: start, to: $0) }
                                }
                                if truncatedAt == nil, end == nil { truncatedAt = boundaries.first }
                            }
                        }
                        if let truncatedAt { index = truncatedAt }
                        buffer.append(contentsOf: lines[start..<index])
                        if truncatedAt != nil { buffer.append(String(repeating: char, count: count)) }
                        continue
                    }
                }
                if marker.contains("```") || marker.contains("~~~"), let end = listCodeEnds[start] {
                    buffer.append(contentsOf: lines[start..<end])
                    index = end
                    continue
                }
                if insideDetails, marker == ":::" { break }
                if let tab, marker.hasPrefix(":::"), marker.allSatisfy({ $0 == ":" }) {
                    if marker.count >= tab.outer {
                        // 外层先结束，交还这一行给外层消费。
                        needsTabValidation = true
                        index -= 1
                        break
                    }
                    if marker.count >= tab.item { break }
                }
                if let title = Self.detailsTitle(marker) {
                    flush()
                    result.append(.details(start, title, try section(depth: depth + 1, until: endIndex, outerQuoteDepth: outerQuoteDepth, insideDetails: true)))
                } else if let outer = Self.tabMarker(marker), outer.name == "tabs",
                          marker == ":::: tabs" || hasWebTabs {
                    flush()
                    if marker != ":::: tabs" { needsTabValidation = true }
                    let group = tabGroups.count
                    tabGroups.append([])
                    // 网页先划定外层折叠范围，首个结束行之后的冒号可能是可见正文。
                    var detailsEnd: Int?
                    if insideDetails, webTabs.indices.contains(group), webTabs[group].at_xpath("parent::details") != nil {
                        detailsEnd = lines[index..<endIndex].firstIndex { Self.closesFence($0, char: ":", count: 3) }
                    }
                    let tabEnd = detailsEnd ?? endIndex
                    var tabs: [(String, [ContainerPart])] = []
                    var closed = false
                    while index < tabEnd {
                        let header = lines[index]
                        let token = header.trimmingCharacters(in: .whitespaces)
                        index += 1
                        if token.isEmpty { continue }
                        guard Self.containerBoundary(header) else { throw ParseError.unsupported }
                        guard let item = Self.tabMarker(token) else { throw ParseError.unsupported }
                        if item.name.isEmpty, item.width >= outer.width {
                            if token != "::::" { needsTabValidation = true }
                            closed = true
                            break
                        }
                        guard let title = item.title else { throw ParseError.unsupported }
                        if token != "::: tab-item " + title { needsTabValidation = true }
                        tabGroups[group].append(WebTab(title: title))
                        let context = (group, tabs.count, outer.width, item.width)
                        tabs.append((title, try section(depth: depth + 1, until: tabEnd, outerQuoteDepth: outerQuoteDepth, tab: context)))
                    }
                    guard !tabs.isEmpty else { throw ParseError.unsupported }
                    if !closed { needsTabValidation = true }
                    result.append(.tabs(start, tabs))
                    if let detailsEnd {
                        index = detailsEnd + 1
                        break
                    }
                } else if let tab, let title = Self.tabMarker(marker)?.title {
                    // 中间漏写结束符时，网页只让直属标题切换，嵌套标题作为所在栏的纯文字显示。
                    guard tabGroups[tab.group][tab.index].nestedTitle == nil else { throw ParseError.unsupported }
                    needsTabValidation = true
                    tabGroups[tab.group][tab.index].nestedTitle = title
                    flush()
                    result.append(.nestedTitle(title))
                } else {
                    if marker.hasPrefix(":::") {
                        if let tab {
                            needsTabValidation = true
                            tabGroups[tab.group][tab.index].literalPrefixes.append(Self.containerLiteralPrefix(of: marker))
                        } else if !isLiteralContainerLine(marker, in: html, cachedPlainText: &plainHTMLText) {
                            throw ParseError.unsupported
                        }
                    }
                    buffer.append(line)
                }
            }
            flush()
            return result
        }
        let structure = try section(depth: 0, until: lines.count)
        if needsTabValidation, !Self.matchesWebTabs(tabGroups, quoted: quotedGroups, groups: webTabs) {
            throw ParseError.unsupported
        }
        let fragments = try parseFragments(chunks)
        return structure.flatMap { $0.blocks(using: fragments) }
    }

    private static func unquotedLine(_ line: String) -> String? {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.first == ">" else { return nil }
        let rest = trimmed.dropFirst()
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    // 网页按起始行的冒号数量判定结束符，容器名前的空格可省略。
    private static func tabMarker(_ marker: String) -> (width: Int, name: Substring, title: String?)? {
        guard marker.hasPrefix(":::") else { return nil }
        let width = marker.prefix(while: { $0 == ":" }).count
        let name = marker.dropFirst(width).drop(while: \.isWhitespace)
        let parts = name.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let title = parts.count == 2 && parts[0] == "tab-item" ? String(parts[1]) : nil
        return (width, name, title)
    }

    // 仅在容错时核对网页里的各组标题及对应正文，避免把示例或其他分栏误当成当前组。
    private static func matchesWebTabs(_ expectedGroups: [[WebTab]], quoted: Set<Int>, groups: [Kanna.XMLElement]) -> Bool {
        guard groups.count == expectedGroups.count else { return false }
        func matchesPair(_ header: Kanna.XMLElement, _ body: Kanna.XMLElement, title: String) -> Bool {
            header["class"]?.split(whereSeparator: \.isWhitespace).contains("nsk-magic-tab-title") == true &&
            header.text?.trimmingCharacters(in: .whitespacesAndNewlines) == title &&
            body["class"]?.split(whereSeparator: \.isWhitespace).contains("nsk-magic-tab-body") == true
        }
        for (groupIndex, group) in groups.enumerated() {
            guard group.xpath("ancestor::blockquote").count == (quoted.contains(groupIndex) ? 1 : 0) else { return false }
            let expected = expectedGroups[groupIndex]
            let children = Array(group.xpath("./*"))
            guard children.count == expected.count * 2 else { return false }
            for (index, tab) in expected.enumerated() {
                let header = children[index * 2]
                let body = children[index * 2 + 1]
                guard matchesPair(header, body, title: tab.title) else { return false }
                if let title = tab.nestedTitle {
                    let pair = Array(body.xpath("./*").suffix(2))
                    guard pair.count == 2, matchesPair(pair[0], pair[1], title: title) else { return false }
                }
                if !tab.literalPrefixes.isEmpty {
                    let text = body.xpath("./p//text()[not(ancestor::code)]").compactMap(\.text)
                    guard tab.literalPrefixes.allSatisfy({ prefix in text.contains { $0.contains(prefix) } }) else { return false }
                }
            }
        }
        return true
    }

    /// 各容器共用一个 CommonMark 文档，使前后向引用、重复定义均由同一张引用表解析。
    private func parseFragments(_ chunks: [Chunk]) throws -> [[Block]] {
        guard !chunks.isEmpty else { return [] }
        var source: [String] = []
        var separators: Set<Int> = []
        var quotedLines = IndexSet()
        for chunk in chunks {
            if !source.isEmpty {
                separators.insert(source.count + 2)
                source.append(contentsOf: ["", "<!-- -->", ""])
            }
            if chunk.outerQuoteDepth > 0 {
                quotedLines.insert(integersIn: source.count..<(source.count + chunk.lines.count))
            }
            source.append(contentsOf: chunk.lines)
        }
        var parser = self
        guard let parsed = MarkdownNesting.checkedDocument(source.joined(separator: "\n"), quotedLines: quotedLines) else {
            throw ParseError.unsupported
        }
        parser.sourceLines = parsed.text.split(separator: "\n", omittingEmptySubsequences: false)
        guard parser.sourceLines.count == source.count else { throw ParseError.unsupported }
        var fragments: [[Block]] = [[]]
        for node in parsed.document.children {
            if node is HTMLBlock, let line = node.range?.lowerBound.line, separators.contains(line) {
                guard fragments.count < chunks.count else { throw ParseError.unsupported }
                fragments.append([])
            } else {
                parser.depth = chunks[fragments.count - 1].outerQuoteDepth
                parser.quoteDepth = parser.depth
                fragments[fragments.count - 1] += try parser.blocks(node)
            }
        }
        guard fragments.count == chunks.count else { throw ParseError.unsupported }
        return fragments
    }

    // 纯 Markdown 没有网页用于消歧。只有下一个折叠区有独立的代码围栏时才提前截断。
    private static func siblingBoundary(_ lines: [String], boundaries: [Int], firstClose: Int?, char: Character) -> Int? {
        let limit = firstClose ?? lines.endIndex
        guard let first = boundaries.first,
              let sibling = lines[(first + 1)..<limit].firstIndex(where: {
                  let token = $0.trimmingCharacters(in: .whitespaces)
                  return containerBoundary($0) && detailsTitle(token) != nil
              }), let boundary = boundaries.last(where: { $0 < sibling }) else { return nil }
        guard let firstClose else { return boundary }
        let length = lines[firstClose].trimmingCharacters(in: .whitespaces).count
        for line in lines[(sibling + 1)..<firstClose] where containerBoundary(line) {
            let token = line.trimmingCharacters(in: .whitespaces)
            let fence = token.prefix { $0 == char }
            let info = token.dropFirst(fence.count)
            if (3...length).contains(fence.count), !info.isEmpty, char != "`" || !info.contains("`") { return boundary }
        }
        // 无语言名的开启行也可能是前一个围栏的结束行，看下一个容器结束前能否配成一对。
        for line in lines[(firstClose + 1)...] where containerBoundary(line) {
            if line.trimmingCharacters(in: .whitespaces) == ":::" { break }
            if closesFence(line, char: char, count: length) { return boundary }
        }
        return nil
    }

    private static func detailsTitle(_ marker: String) -> String? {
        guard marker.hasPrefix(":::") else { return nil }
        let body = marker.dropFirst(3).drop(while: { $0 == " " })
        guard body == "details" || body.hasPrefix("details ") else { return nil }
        return body.dropFirst("details".count).trimmingCharacters(in: .whitespaces)
    }

    private static func containerBoundary(_ line: String) -> Bool {
        line.prefix(while: { $0 == " " }).count <= 3 && !line.drop(while: { $0 == " " }).hasPrefix("\t")
    }

    private static func closesFence(_ line: String, char: Character, count: Int) -> Bool {
        let token = line.trimmingCharacters(in: .whitespaces)
        return containerBoundary(line) && token.count >= count && token.allSatisfy { $0 == char }
    }

    /// 网页未把该 `:::` 行当作容器消费时，其非代码正文里会保留开头的字面标记。
    private func isLiteralContainerLine(_ marker: String, in html: String, cachedPlainText: inout String?) -> Bool {
        if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        let plainText: String
        if let cached = cachedPlainText {
            plainText = cached
        } else {
            let extracted = Self.nonCodeText(from: html)
            cachedPlainText = extracted
            plainText = extracted
        }
        return plainText.contains(Self.containerLiteralPrefix(of: marker))
    }

    private static func nonCodeText(from html: String) -> String {
        guard let document = try? HTML(html: "<body>\(html)</body>", encoding: .utf8),
              let body = document.body else { return "" }
        for element in body.xpath(".//pre | .//code | .//script | .//style").reversed() {
            element.parent?.removeChild(element)
        }
        return body.text ?? ""
    }

    /// 提取连续冒号及紧随其后的容器名（如 `:::note[关于协议]` → `:::note`），避免行内样式或实体转义影响比对。
    private static func containerLiteralPrefix(of marker: String) -> String {
        let colons = marker.prefix(while: { $0 == ":" })
        let afterColons = marker.dropFirst(colons.count)
        let spaces = afterColons.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = afterColons.dropFirst(spaces.count)
        let name = rest.prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        return name.isEmpty ? String(colons) : String(colons) + String(spaces) + String(name)
    }

    private func ordinary(_ input: MarkdownNesting.Parsed) throws -> [Block] {
        let markdown = input.text
        var parser = self
        if markdown.contains("[!") || (rendersTaskListMarkers && markdown.contains("[")) {
            parser.sourceLines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        }
        return try input.document.children.flatMap(parser.blocks)
    }

    /// 进入下一层引用或列表。层数过深时后续排版和释放也会栈溢出，整楼改走网页渲染。
    private func nested() throws -> Self {
        guard depth < MarkdownNesting.maxBlockDepth else { throw ParseError.unsupported }
        var parser = self
        parser.depth += 1
        return parser
    }

    private func blocks(_ node: Markup) throws -> [Block] {
        switch node {
        case is Paragraph:
            return try inlineBlocks(node)
        case let heading as Heading:
            return [.heading(min(6, heading.level + 1), try inlineOnly(node))]
        case is BlockQuote:
            guard quoteDepth < MarkdownNesting.maxQuoteDepth else { throw ParseError.unsupported }
            var inner = try nested()
            inner.quoteDepth += 1
            if let first = node.child(at: 0) as? Paragraph, let callout = calloutHeader(first, in: node) {
                let body = try inlineBlocks(first, skippingHeader: true) + node.children.dropFirst().flatMap(inner.blocks)
                return [.callout(callout, body)]
            }
            return [.quote(try node.children.flatMap(inner.blocks))]
        case is UnorderedList, is OrderedList:
            let items = try node.children.map(nested().listItemBlocks)
            return [.list(start: (node as? OrderedList).map { Int($0.startIndex) }, items: items)]
        case let table as Table:
            let rows = [table.head as Markup] + Array(table.body.children)
            return [.table(rows: try rows.map { try $0.children.map(tableCell) })]
        case let code as CodeBlock:
            return code.language?.lowercased() == "ansi" ? [.terminal(code.code)] : [.code(language: code.language, text: code.code)]
        case let html as HTMLBlock:
            let raw = html.rawHTML.trimmingCharacters(in: .newlines)
            guard isLiteralHTML(raw) else { throw ParseError.unsupported }
            return [.paragraph([.text(raw, [], nil)])]
        case is ThematicBreak: return [.divider]
        default: throw ParseError.unsupported
        }
    }

    private func listItemBlocks(_ node: Markup) throws -> [Block] {
        guard let item = node as? ListItem else { throw ParseError.unsupported }
        guard item.checkbox != nil else { return try item.children.flatMap(blocks) }

        // 站点把任务标记显示为普通文字；从原文取回被 CommonMark 消费的标记，保留大小写。
        guard rendersTaskListMarkers, let start = item.range?.lowerBound, sourceLines.indices.contains(start.line - 1),
              let paragraph = item.child(at: 0) as? Paragraph else { throw ParseError.unsupported }
        let line = String(decoding: sourceLines[start.line - 1].utf8.dropFirst(start.column - 1), as: UTF8.self)
        guard let bracket = line.firstIndex(of: "[") else { throw ParseError.unsupported }
        let marker = String(line[bracket...].prefix(3))
        guard ["[x]", "[X]", "[ ]"].contains(marker) else { throw ParseError.unsupported }
        return try inlineBlocks(paragraph, prefix: [.text(marker + " ", [], nil)]) + item.children.dropFirst().flatMap(blocks)
    }

    // 从引用首行的原文识别标记，保留转义、行内代码及普通引用的语义。
    // 标题按原文显示，与网页一致：站点把标记后的整行原样放进标题，不再解析其中的 Markdown。
    private func calloutHeader(_ paragraph: Paragraph, in quote: Markup) -> DetailDocument.Callout? {
        guard let start = paragraph.range?.lowerBound, start.line == quote.range?.lowerBound.line,
              sourceLines.indices.contains(start.line - 1) else { return nil }
        let bytes = sourceLines[start.line - 1].utf8.dropFirst(start.column - 1)
        let line = String(decoding: bytes, as: UTF8.self)
        guard line.hasPrefix("[!"), let end = line.firstIndex(of: "]"),
              let kind = DetailDocument.Callout.Kind(rawValue: line[line.index(line.startIndex, offsetBy: 2)..<end].lowercased()) else { return nil }
        let suffix = line[line.index(after: end)...]
        guard suffix.first?.isWhitespace != false else { return nil }
        return .init(kind: kind, title: suffix.trimmingCharacters(in: .whitespaces))
    }

    nonisolated private enum Piece {
        case inline(Inline)
        case block(Block)
    }

    private func tableCell(_ cell: Markup) throws -> DetailDocument.TableCell {
        let content = try inlineChildren(cell).flatMap { try pieces($0) }
        if content.count == 1, case .block(.image(_, let url)) = content[0] {
            return .image(url)
        }
        let runs = try content.map { piece in
            guard case .inline(let run) = piece else { throw ParseError.unsupported }
            if case .sticker = run, content.count > 1 { throw ParseError.unsupported }
            return run
        }
        return .inline(runs)
    }

    private func inlineOnly(_ parent: Markup) throws -> [Inline] {
        try inlineChildren(parent).flatMap { try pieces($0) }.map {
            guard case .inline(let value) = $0 else { throw ParseError.unsupported }
            return value
        }
    }

    private func inlineBlocks(_ parent: Markup, skippingHeader: Bool = false, prefix: [Inline] = []) throws -> [Block] {
        var result: [Block] = []
        var run = prefix
        // 图片等块把段落切开后，切口处的换行不再有意义；保留会形成只有换行的空段，图片之间多出一大段空白。
        func flush() {
            while case let .text(text, style, link)? = run.first, text.first == "\n" {
                let rest = String(text.drop { $0 == "\n" })
                if rest.isEmpty { run.removeFirst() } else { run[0] = .text(rest, style, link) }
            }
            while case let .text(text, style, link)? = run.last, text.last == "\n" {
                var rest = text
                while rest.last == "\n" { rest.removeLast() }
                if rest.isEmpty { run.removeLast() } else { run[run.count - 1] = .text(rest, style, link) }
            }
            if !run.isEmpty { result.append(.paragraph(run)) }
            run.removeAll(keepingCapacity: true)
        }
        var children = try inlineChildren(parent)[...]
        if skippingHeader {
            if let lineEnd = children.firstIndex(where: { $0 is SoftBreak || $0 is LineBreak }) {
                children = children[children.index(after: lineEnd)...]
            } else {
                // 段落跨行却找不到顶层换行，说明换行落在加粗等行内元素里，无法只去掉标题行；交给网页正文，避免吞掉正文。
                guard let range = parent.range, range.lowerBound.line == range.upperBound.line else { throw ParseError.unsupported }
                children = []
            }
        }
        for child in children {
            for piece in try pieces(child) {
                switch piece {
                case .inline(let inline): run.append(inline)
                case .block(let block):
                    flush()
                    result.append(block)
                }
            }
        }
        flush()
        return result
    }

    // cmark-gfm 也把单波浪号当删除线，网页只认 ~~文字~~。单波浪号展开回原文并与相邻文字合并，
    // 让分享口令、裸链接和表情代码保持完整，后续按同一段文字识别。
    private func inlineChildren(_ parent: Markup) throws -> [Markup] {
        var result: [Markup] = []
        func append(_ node: Markup) {
            if let text = node as? Markdown.Text, let last = result.last as? Markdown.Text {
                result[result.count - 1] = Markdown.Text(last.string + text.string)
            } else {
                result.append(node)
            }
        }
        for child in parent.children {
            guard let strike = child as? Strikethrough, try isSingleTilde(strike) else { append(child); continue }
            append(Markdown.Text("~"))
            try inlineChildren(strike).forEach(append)
            append(Markdown.Text("~"))
        }
        return result
    }

    // 开始标记到首个子节点的列差就是波浪号个数。
    private func isSingleTilde(_ strike: Strikethrough) throws -> Bool {
        guard let opener = strike.range?.lowerBound, let content = strike.child(at: 0)?.range?.lowerBound,
              opener.line == content.line else { throw ParseError.unsupported }
        return content.column - opener.column == 1
    }

    private func pieces(_ node: Markup, style: Style = [], link: URL? = nil) throws -> [Piece] {
        var style = style
        var link = link
        switch node {
        case let text as Markdown.Text: return try tokenize(text.string, style: style, link: link)
        case is SoftBreak, is LineBreak: return [.inline(.text("\n", style, link))]
        case let code as InlineCode: return [.inline(.text(code.code, style.union(.code), link))]
        case is Strong: style.insert(.bold)
        case is Emphasis: style.insert(.italic)
        case is Strikethrough: style.insert(.strike)
        case let image as Markdown.Image:
            guard link == nil else { throw ParseError.unsupported }
            // 网页对无效地址同样显示加载失败，不必为此整楼退回网页渲染。
            guard let url = destination(image.source) else { return [.block(.brokenImage(alt: image.plainText))] }
            return [.block(.image(alt: image.plainText, url: mediaURLs[url] ?? url))]
        case let anchor as Markdown.Link:
            if let raw = anchor.destination, let block = Self.siteWidget(raw) {
                return [.block(block)]
            }
            guard let url = destination(anchor.destination) else { throw ParseError.unsupported }
            link = url
        case let html as InlineHTML where isLiteralHTML(html.rawHTML):
            return [.inline(.text(html.rawHTML, style, link))]
        default: throw ParseError.unsupported
        }
        return try inlineChildren(node).flatMap { try pieces($0, style: style, link: link) }
    }

    // 网页在正文及表格中把这些标记转义为可见文字。
    private func isLiteralHTML(_ raw: String) -> Bool {
        raw.lowercased() == "<br>" || (raw.hasPrefix("<!--") && raw.hasSuffix("-->"))
    }

    private func destination(_ raw: String?) -> URL? {
        // UTF-8 字节初始化保留已有的 %XX，同时转义裸字符，避免混合输入被二次编码。
        guard let raw, !raw.isEmpty,
              let url = URL(dataRepresentation: Data(raw.utf8), relativeTo: baseURL)?.absoluteURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty else { return nil }
        // 重新设置解码后的主机名，使无效主机不能借由百分号编码成为跳转目标。
        components.host = host
        return components.url
    }

    private static let token = try! NSRegularExpression(pattern: #"https?://[^\s<>]+|nsapp://[^\s<>]+|:[A-Za-z][A-Za-z0-9]+:|(?<![\p{L}\p{N}_])@[\p{L}\p{N}_-]+"#)

    /// 与网页 linkify 一致：主机名遇到标点（含全角）即结束；路径末尾的句读和不成对的右括号不算链接。
    private static func linkifiedLength(_ token: String) -> Int {
        let units = Array(token.utf16)
        let schemeEnd = (token as NSString).range(of: "://").upperBound
        let punctuation: Set<Unicode.GeneralCategory> = [.connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                                                         .initialPunctuation, .finalPunctuation, .otherPunctuation]
        var end = units.count
        var position = 0
        for scalar in token.unicodeScalars {
            defer { position += UTF16.width(scalar) }
            guard position >= schemeEnd else { continue }
            if "/?#".unicodeScalars.contains(scalar) { break }
            if scalar.value > 0x7F, punctuation.contains(scalar.properties.generalCategory) { end = position; break }
        }
        let closing: [UInt16: UInt16] = [41: 40, 93: 91, 125: 123]
        while end > schemeEnd {
            let last = units[end - 1]
            if ".,;:!?'\"-".utf16.contains(last) { end -= 1; continue }
            if let open = closing[last], units[..<end].filter({ $0 == open }).count < units[..<end].filter({ $0 == last }).count { end -= 1; continue }
            break
        }
        return end
    }

    private static func siteWidget(_ raw: String) -> Block? {
        guard let url = URL(string: raw) else { return nil }
        if let receipt = StardustReceipt(url: url) { return .stardust(receipt) }
        return NodeSeekVoteParser.voteID(in: url).map(Block.vote)
    }

    private func tokenize(_ text: String, style: Style, link: URL?) throws -> [Piece] {
        guard link == nil else { return [.inline(.text(text, style, link))] }
        let string = text as NSString
        var result: [Piece] = []
        var offset = 0
        // 逐个查找：裸链接截掉的尾部要重新参与匹配，里面可能还有 @ 或表情。
        while let match = Self.token.firstMatch(in: text, range: NSRange(location: offset, length: string.length - offset)) {
            if match.range.location > offset {
                result += plain(string.substring(with: NSRange(location: offset, length: match.range.location-offset)), style: style)
            }
            var range = match.range
            if string.substring(with: range).hasPrefix("http") { range.length = Self.linkifiedLength(string.substring(with: range)) }
            let token = string.substring(with: range)
            if token.hasPrefix("nsapp://") {
                guard let block = Self.siteWidget(token) else { throw ParseError.unsupported }
                result.append(.block(block))
            } else if token.first == ":", let url = NodeSeekStickerLibrary.urlsByToken[String(token.dropFirst().dropLast())] {
                result.append(.inline(.sticker(token: token, url: mediaURLs[url] ?? url)))
            } else if token.first == "@" {
                var member = URLComponents(url: baseURL.appendingPathComponent("member"), resolvingAgainstBaseURL: true)
                member?.queryItems = [URLQueryItem(name: "t", value: String(token.dropFirst()))]
                result.append(.inline(.text(token, style, member?.url)))
            } else {
                let url = token.hasPrefix("http") ? destination(token) : nil
                result.append(.inline(.text(token, style, url)))
            }
            offset = NSMaxRange(range)
        }
        if offset < string.length { result += plain(string.substring(from: offset), style: style) }
        return result
    }

    /// 普通文字里补上网页已识别的无协议域名链接；前后紧邻字母、数字、点或连字符时不算。
    private func plain(_ text: String, style: Style) -> [Piece] {
        guard !fuzzyLinks.isEmpty, !style.contains(.code) else { return [.inline(.text(text, style, nil))] }
        let labels = fuzzyLinks.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        guard let pattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9.-])(?:" + labels.joined(separator: "|") + ")(?![A-Za-z0-9-])") else {
            return [.inline(.text(text, style, nil))]
        }
        let string = text as NSString
        var result: [Piece] = []
        var offset = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            if match.range.location > offset {
                result.append(.inline(.text(string.substring(with: NSRange(location: offset, length: match.range.location - offset)), style, nil)))
            }
            let label = string.substring(with: match.range)
            result.append(.inline(.text(label, style, fuzzyLinks[label])))
            offset = NSMaxRange(match.range)
        }
        if offset < string.length { result.append(.inline(.text(string.substring(from: offset), style, nil))) }
        return result
    }
}
