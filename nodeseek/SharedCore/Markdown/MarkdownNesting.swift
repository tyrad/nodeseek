import Foundation
import Markdown

/// 深层嵌套防护。swift-markdown 0.7.3 和本项目都按层递归处理语法树，后台线程只有约 0.5 MB 栈，
/// 约 60 层引用就会栈溢出闪退，且无法用 try/catch 拦住。
/// 上游已改为循环（swift-markdown #276），尚未进入正式版；升级后这里的上限仍要保留。
///
/// 解析前的扫描只负责让 swift-markdown 不溢出，宁可高估；实际层数由各处递归自行检查。
nonisolated enum MarkdownNesting {
    /// 再深时缩进会占满手机宽度，文字完全显示不出来。
    static let maxQuoteDepth = 10
    /// 引用和列表合计的层数。网页的 markdown-it 最多输出 50 层列表，更深的内容网页也不显示。
    static let maxBlockDepth = maxQuoteDepth + 50
    /// 签名等 HTML 标签的递归层数。
    static let maxTagDepth = 64

    /// 解析前允许的列表和行内嵌套，按每层约 9 KB 计算，合计不超过 stackSize 的三分之二。
    private static let maxScannedListDepth = 500
    private static let maxScannedInlineDepth = 1000
    /// 只占地址空间，用到才分配内存。
    private static let stackSize = 32 << 20

    /// 语法树只在大栈线程内使用和释放。分片重解析直接调用 checkedDocument，不重复调度。
    static func parse<T: Sendable>(_ markdown: String, options: ParseOptions = [.disableSmartOpts],
                                   _ body: @escaping @Sendable (Parsed) -> T) -> T? {
        let result = Result<T>()
        let thread = Thread { [rawOptions = options.rawValue] in
            if let parsed = checkedDocument(markdown, options: ParseOptions(rawValue: rawOptions)) {
                result.value = body(parsed)
            }
            result.done.signal()
        }
        thread.stackSize = stackSize
        thread.qualityOfService = Thread.isMainThread ? .userInteractive : .userInitiated
        thread.start()
        result.done.wait()
        return result.value
    }

    struct Parsed {
        let text: String
        let document: Document
    }

    /// quotedLines 使用从零开始的行号，表示分栏外部已有一层引用。
    static func checkedDocument(_ source: String, options: ParseOptions = [.disableSmartOpts],
                                quotedLines: IndexSet = []) -> Parsed? {
        let quotes = CollapsedQuotes(source, quotedLines: quotedLines)
        func checked(_ text: String) -> Parsed? {
            guard !exceedsListLimit(text), !exceedsInlineLimit(text) else { return nil }
            return Parsed(text: text, document: Document(parsing: text, options: options))
        }
        guard let initial = checked(quotes.text) else { return nil }
        guard let restored = quotes.restoringCode(in: initial.document),
              let final = checked(restored), validQuotes(in: final.document, quotedLines: quotedLines) else { return initial }
        return final
    }

    private static func validQuotes(in document: Document, quotedLines: IndexSet) -> Bool {
        var pending: [(Markup, Int)] = [(document, 0)]
        while let (node, depth) = pending.popLast() {
            var next = depth
            if node is BlockQuote {
                guard let range = node.range, range.lowerBound.line > 0,
                      range.upperBound.line >= range.lowerBound.line else { return false }
                let lines = (range.lowerBound.line - 1)..<range.upperBound.line
                next += 1
                guard next + (quotedLines.intersects(integersIn: lines) ? 1 : 0) <= maxQuoteDepth else { return false }
            }
            if !(node is InlineMarkup) {
                for child in node.children { pending.append((child, next)) }
            }
        }
        return true
    }

    private final class Result<T>: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var value: T?
    }

    // MARK: - 行首标记，规则与 cmark 一致

    private static func isIndent(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }

    /// 按 cmark 的规则分行，返回不含换行符的范围。`\r\n` 算一个换行。
    private static func lineRanges(of source: [UInt8]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var index = 0
        while index < source.count {
            let byte = source[index]
            index += 1
            guard byte == 0x0A || byte == 0x0D else { continue }
            ranges.append(start..<(index - 1))
            if byte == 0x0D, index < source.count, source[index] == 0x0A { index += 1 }
            start = index
        }
        ranges.append(start..<source.count)
        return ranges
    }

    /// cmark 会跳过文档开头的 BOM。正文可能被拆开分别解析，任何一行都可能成为开头。
    private static func contentStart(of line: Range<Int>, in source: [UInt8]) -> Int {
        source[line].starts(with: [0xEF, 0xBB, 0xBF]) ? line.lowerBound + 3 : line.lowerBound
    }

    /// 识别 `-`、`1.` 这类后面跟空白的列表标记，返回其结束位置。引用可以写在这些标记之后；任务标记 `[x]` 之后则是普通文字。
    private static func markerEnd(in source: [UInt8], at start: Int, limit: Int) -> Int? {
        var end = start
        switch source[start] {
        case UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+"):
            end += 1
        case 0x30...0x39:
            while end < limit, (0x30...0x39).contains(source[end]) { end += 1 }
            guard end < limit, source[end] == UInt8(ascii: ".") || source[end] == UInt8(ascii: ")") else { return nil }
            end += 1
        default:
            return nil
        }
        return end == limit || isIndent(source[end]) ? end : nil
    }

    // MARK: - 引用

    /// 每行行首的引用标记超过上限时去掉多出的部分，文字留在最深一层，行数不变。
    private struct CollapsedQuotes: Sendable {
        /// 超过这个数量的行不再还原，避免代码块范围判断有误时重新带来深层引用。
        private static let maxRestoredMarkers = 200

        private(set) var text: String
        private var originals: [Int: [UInt8]] = [:]

        init(_ markdown: String, quotedLines: IndexSet) {
            text = markdown
            guard markdown.utf8.lazy.filter({ $0 == UInt8(ascii: ">") }).count > (quotedLines.isEmpty ? maxQuoteDepth : maxQuoteDepth - 1) else { return }
            let source = Array(markdown.utf8)
            var output: [UInt8] = []
            output.reserveCapacity(source.count)
            var cursor = 0
            for (number, line) in lineRanges(of: source).enumerated() {
                guard let (collapsed, markers) = Self.collapse(line, in: source, limit: maxQuoteDepth - (quotedLines.contains(number) ? 1 : 0)) else { continue }
                if markers <= Self.maxRestoredMarkers { originals[number] = Array(source[line]) }
                output += source[cursor..<line.lowerBound]
                output += collapsed
                cursor = line.upperBound
            }
            guard cursor > 0 else { return }
            text = String(decoding: output + source[cursor...], as: UTF8.self)
        }

        private static func collapse(_ line: Range<Int>, in source: [UInt8], limit: Int) -> (line: [UInt8], markers: Int)? {
            var output = Array(source[line.lowerBound..<contentStart(of: line, in: source)])
            // 最后一个保留的标记之后只有空白；丢弃标记时一并清掉，避免空白累积成缩进代码块。
            var spacing: [UInt8] = []
            var markers = 0
            var index = line.lowerBound + output.count
            while index < line.upperBound {
                if isIndent(source[index]) {
                    spacing.append(source[index])
                    index += 1
                } else if source[index] == UInt8(ascii: ">") {
                    markers += 1
                    index += 1
                    if markers > limit {
                        spacing = [0x20]
                        if index < line.upperBound, isIndent(source[index]) { index += 1 }
                    } else {
                        output += spacing + [UInt8(ascii: ">")]
                        spacing.removeAll(keepingCapacity: true)
                    }
                } else if let end = markerEnd(in: source, at: index, limit: line.upperBound) {
                    output += spacing + source[index..<end]
                    spacing.removeAll(keepingCapacity: true)
                    index = end
                } else {
                    break
                }
            }
            guard markers > limit else { return nil }
            return (output + spacing + source[index..<line.upperBound], markers)
        }

        /// 代码块里的大于号是原文，不是引用。先用合并后的安全版本找出代码块，再还原其中被改动的行。
        /// 须在大栈线程上调用。
        func restoringCode(in document: Document) -> String? {
            guard !originals.isEmpty else { return nil }
            let source = Array(text.utf8)
            let lines = lineRanges(of: source)
            var restored = IndexSet()
            var excluded = IndexSet()
            var pending: [Markup] = [document]
            while let node = pending.popLast() {
                if let range = node.range {
                    let start = range.lowerBound.line - 1
                    guard lines.indices.contains(start) else { return nil }
                    if let code = node as? CodeBlock {
                        // 未闭合围栏的范围可能包含退出容器的下一行。只还原与代码正文匹配的行。
                        let body = code.code.utf8.split(separator: 10, omittingEmptySubsequences: false)
                        let first = source[lines[start]]
                        let offset = max(0, range.lowerBound.column - 1)
                        let prefix = first.dropFirst(offset)
                        let fence = prefix.starts(with: "```".utf8) || prefix.starts(with: "~~~".utf8)
                        let indent = first.prefix(while: isIndent)
                        let indented = indent.count >= 4 || indent.contains(0x09)
                        let skip = fence && !indented ? 1 : 0
                        for (index, bytes) in body.enumerated() where !bytes.isEmpty {
                            let line = start + skip + index
                            guard line < range.upperBound.line, lines.indices.contains(line),
                                  originals[line] != nil, bytes.contains(UInt8(ascii: ">")) else { continue }
                            if source[lines[line]].suffix(bytes.count).elementsEqual(bytes) { restored.insert(line) }
                        }
                        continue
                    }
                    if node is BlockQuote || node is Paragraph || node is Heading || node is HTMLBlock {
                        excluded.insert(start)
                    }
                }
                if !(node is InlineMarkup) { pending.append(contentsOf: node.children) }
            }
            restored.subtract(excluded)
            guard !restored.isEmpty else { return nil }
            var output: [UInt8] = []
            var cursor = 0
            for (number, line) in lines.enumerated() where restored.contains(number) {
                guard let original = originals[number] else { continue }
                output += source[cursor..<line.lowerBound]
                output += original
                cursor = line.upperBound
            }
            return cursor == 0 ? nil : String(decoding: output + source[cursor...], as: UTF8.self)
        }
    }

    // MARK: - 列表

    /// 每一层列表至少占两列缩进或标记，以列表项行首的宽度作为深度上界。
    /// cmark 的 100 层限制只针对同一行，逐行缩进可以无限加深。
    static func exceedsListLimit(_ markdown: String) -> Bool {
        let limit = maxScannedListDepth * 2
        guard markdown.utf8.count > limit / 4 else { return false }
        let source = Array(markdown.utf8)
        for line in lineRanges(of: source) where line.count > limit / 4 {
            var width = 0
            var index = contentStart(of: line, in: source)
            while index < line.upperBound {
                if isIndent(source[index]) {
                    width += source[index] == 0x09 ? 4 : 1
                    index += 1
                } else if source[index] == UInt8(ascii: ">") {
                    index += 1
                } else if let end = markerEnd(in: source, at: index, limit: line.upperBound) {
                    width += end - index
                    if width > limit { return true }
                    index = end
                } else {
                    break
                }
            }
        }
        return false
    }

    // MARK: - 行内

    /// 每一层强调都要各用掉一个开始和结束标记，以同一段内两者的较小值作为深度上界。
    static func exceedsInlineLimit(_ markdown: String) -> Bool {
        guard markdown.utf8.count > maxScannedInlineDepth * 2 else { return false }
        let source = Array(markdown.utf8)
        // 与 cmark 判断强调标记时的空白一致，不含垂直制表符。
        func isSpace(_ position: Int) -> Bool {
            guard source.indices.contains(position) else { return true }
            return [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(source[position])
        }
        func isWord(_ position: Int) -> Bool {
            guard source.indices.contains(position) else { return false }
            switch source[position] {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
            default: return false
            }
        }
        var opening = 0, closing = 0, openBrackets = 0, closers = 0
        for line in lineRanges(of: source) {
            if startsNewBlock(line, in: source) { (opening, closing, openBrackets, closers) = (0, 0, 0, 0) }
            var index = line.lowerBound
            while index < line.upperBound {
                let byte = source[index]
                var end = index + 1
                switch byte {
                case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"):
                    while end < line.upperBound, source[end] == byte { end += 1 }
                    // snake_case 中间的下划线既不能开始也不能结束强调。
                    if byte != UInt8(ascii: "_") || !isWord(index - 1) || !isWord(end) {
                        if !isSpace(end) { opening += end - index }
                        if !isSpace(index - 1) { closing += end - index }
                    }
                case UInt8(ascii: "["):
                    // 普通链接、图片与行内属性都可能嵌套。
                    openBrackets += 1
                case UInt8(ascii: "]"):
                    if end < line.upperBound, source[end] == UInt8(ascii: "(") || source[end] == UInt8(ascii: "[") { closers += 1 }
                default:
                    break
                }
                index = end
            }
            if min(opening, closing) + min(openBrackets, closers) > maxScannedInlineDepth { return true }
        }
        return false
    }

    /// 空行和有内容的无序列表项必定结束上一段，强调不会跨过它们。拿不准的情况一律算作同一段。
    private static func startsNewBlock(_ line: Range<Int>, in source: [UInt8]) -> Bool {
        var rest = source[line]
        var quotes = 0
        while true {
            let content = rest.drop(while: isIndent)
            guard let first = content.first else { return true }
            let indent = rest[..<content.startIndex]
            guard indent.count <= 3, !indent.contains(0x09) else { return false }
            rest = content.dropFirst()
            if first == UInt8(ascii: ">") {
                quotes += 1
                guard quotes <= maxQuoteDepth else { return false }
                if rest.first == 0x20 { rest = rest.dropFirst() }
                continue
            }
            guard [UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+")].contains(first),
                  let separator = rest.first, isIndent(separator) else { return false }
            return rest.contains { !isIndent($0) }
        }
    }

    // MARK: - HTML

    /// 去掉后不影响内容的标签。段落、列表和表格不在其中，避免破坏结构。
    private static let removableTags: Set<String> = [
        "blockquote", "strong", "b", "em", "i", "del", "s", "strike", "span", "font", "small", "big", "u", "ins", "mark",
        "sup", "sub", "label", "abbr", "code", "a", "div", "center", "section", "article", "header", "footer"
    ]
    private static let maxKeptTagDepth = 32

    /// 网页正文和签名同样按层递归渲染。去掉过深的引用和其他可移除标签，保留其中的内容。
    static func flatteningHTML(_ html: String) -> String {
        guard html.utf8.lazy.filter({ $0 == UInt8(ascii: "<") }).count > maxQuoteDepth else { return html }
        let source = Array(html.utf8)
        // 未闭合的标签及其是否保留，结束标签跟随对应的开始标签。
        var open: [(name: String, keeps: Bool)] = []
        var quotes = 0
        var output: [UInt8] = []
        var copied = 0
        var cursor = 0
        while let tag = nextTag(in: source, from: cursor) {
            cursor = tag.range.upperBound
            guard removableTags.contains(tag.name) else { continue }
            let isQuote = tag.name == "blockquote"
            var keeps = true
            if tag.isClosing {
                // 找不到开始标签的多余结束标签原样保留，交给 HTML 解析器处理。
                guard let index = open.lastIndex(where: { $0.name == tag.name }) else { continue }
                keeps = open[index].keeps
                quotes -= open[index...].count { $0.name == "blockquote" }
                open.removeSubrange(index...)
            } else {
                keeps = isQuote ? quotes < maxQuoteDepth : open.count - quotes < maxKeptTagDepth
                open.append((tag.name, keeps))
                if isQuote { quotes += 1 }
            }
            if !keeps {
                output += source[copied..<tag.range.lowerBound]
                copied = tag.range.upperBound
            }
        }
        return copied == 0 ? html : String(decoding: output + source[copied...], as: UTF8.self)
    }

    /// 从指定位置找下一个标签，跳过注释；带引号的属性值里的尖括号不算标签。
    private static func nextTag(in source: [UInt8], from start: Int) -> (name: String, isClosing: Bool, range: Range<Int>)? {
        func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
        var index = start
        while let lower = source[index...].firstIndex(of: UInt8(ascii: "<")) {
            index = lower + 1
            if source[index...].starts(with: Array("!--".utf8)) {
                index += 3
                while index < source.count, !source[index...].starts(with: Array("-->".utf8)) { index += 1 }
                continue
            }
            let isClosing = index < source.count && source[index] == UInt8(ascii: "/")
            if isClosing { index += 1 }
            guard index < source.count, isLetter(source[index]) else { continue }
            let name = source[index...].prefix { isLetter($0) || (0x30...0x39).contains($0) }
            index = name.endIndex
            var quote: UInt8?
            // 只有等号后面的引号才包住属性值。
            var followsEquals = false
            while index < source.count {
                let byte = source[index]
                index += 1
                if let current = quote {
                    if byte == current { quote = nil }
                } else if byte == UInt8(ascii: ">") {
                    return (String(decoding: name, as: UTF8.self).lowercased(), isClosing, lower..<index)
                } else if followsEquals, byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                    followsEquals = false
                } else if ![0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(byte) {
                    followsEquals = byte == UInt8(ascii: "=")
                }
            }
        }
        return nil
    }
}
