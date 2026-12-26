import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct MarkdownNestingTests {
    private let parser = DetailMarkdownParser(baseURL: NodeSeekSite.baseURL)
    private static func repeated(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }

    private static let deepSources: [String: @Sendable (Int) -> String] = [
        "引用": { repeated("> ", $0) + "x" },
        "无空格引用": { repeated(">", $0) + "x" },
        "空引用": { repeated("> ", $0) },
        "BOM 开头的引用": { "\u{FEFF}" + repeated("> ", $0) + "x" },
        "零宽空格开头的引用": { "\u{200B}" + repeated("> ", $0) + "x" },
        "全角空格分隔的引用": { repeated(">\u{3000}", $0) + "x" },
        "提示块": { repeated("> ", $0) + "[!note] 标题" },
        "列表里的引用": { "1. " + repeated("> ", $0) + "x" },
        "任务里的引用": { "- [ ]\n  " + repeated("> ", $0) + "x" },
        "引用列表交替": { repeated("> - ", $0) + "x" },
        "折叠里的引用": { "::: details t\n\u{FEFF}" + repeated("> ", $0) + "x\n:::" },
        "单行列表": { repeated("- ", $0) + "x" },
        "BOM 开头的列表": { "\u{FEFF}" + repeated("- ", $0) + "x" },
        "逐行缩进列表": { count in (0..<count).map { repeated("  ", $0) + "- x" }.joined(separator: "\n") },
        "星号": { repeated("*", $0) + "公告" + repeated("*", $0) },
        "下划线": { repeated("_", $0) + "公告" + repeated("_", $0) },
        "斜体": { repeated("*a ", $0) + "x" + repeated(" a*", $0) },
        "夹垂直制表符的斜体": { repeated("*\u{0B}a ", $0) + "x" + repeated(" a\u{0B}*", $0) },
        "跨行斜体": { repeated("*a\n", $0) + "x" + repeated("\na*", $0) },
        "删除线": { repeated("~~a ", $0) + "x" + repeated(" a~~", $0) },
        "图片": { repeated("![a", $0) + "x" + repeated("](https://a.com/b.png)", $0) }
    ]

    /// 引用层数和引用列表合计层数。
    private static func depths(_ blocks: [DetailDocument.Block]) -> (quotes: Int, total: Int) {
        blocks.reduce((0, 0)) { result, block in
            let inner: (quotes: Int, total: Int)
            switch block {
            case .quote(let children), .callout(_, let children):
                let nested = depths(children)
                inner = (nested.quotes + 1, nested.total + 1)
            case .list(_, let items):
                let nested = items.map(depths)
                inner = (nested.map(\.quotes).max() ?? 0, (nested.map(\.total).max() ?? 0) + 1)
            case .tabs(_, let sections):
                inner = depths(sections.flatMap(\.blocks))
            case .details(_, _, let children):
                inner = depths(children)
            default:
                return result
            }
            return (max(result.0, inner.quotes), max(result.1, inner.total))
        }
    }

    private static func text(_ blocks: [DetailDocument.Block]) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let runs), .heading(_, let runs):
                return runs.map { if case .text(let value, _, _) = $0 { value } else { "" } }.joined()
            case .quote(let children), .callout(_, let children), .details(_, _, let children): return text(children)
            case .list(_, let items): return items.map(text).joined()
            case .tabs(_, let sections): return sections.map { text($0.blocks) }.joined()
            case .code(_, let value): return value
            default: return ""
            }
        }.joined()
    }

    /// 栈溢出会直接结束测试进程。能跑完说明没有崩溃，另外检查层数确实受限。
    @Test(arguments: deepSources.keys.sorted(), [60, 120, 1000, 5000])
    func deepNestingStaysBounded(name: String, count: Int) async throws {
        // 逐行缩进的文本长度随层数平方增长，2000 层已超过扫描上限。
        let count = name == "逐行缩进列表" ? min(count, 2000) : count
        let makeSource = try #require(Self.deepSources[name])
        let markdown = makeSource(count)
        // 与详情页一致，在只有约 0.5 MB 栈的后台线程执行。
        let (result, preview) = await Task.detached { [parser] in
            _ = CommentReplyRelationParser.extractTargets(from: markdown, postID: "1", currentFloor: 9)
            _ = CommentReplyRelationParser.displayMarkdown(from: markdown, parentFloor: 3, postID: "1", currentFloor: 9)
            _ = CommentReplyRelationParser.pureMarkdownDocument(from: markdown)
            return (parser.render(.init(html: "<p>x</p>", visibleMarkdown: markdown)), MarkdownPreviewHTMLRenderer.html(from: markdown))
        }.value
        if case .native(let document) = result {
            let depths = Self.depths(document.blocks)
            #expect(depths.quotes <= MarkdownNesting.maxQuoteDepth)
            #expect(depths.total <= MarkdownNesting.maxBlockDepth)
        }
        #expect(preview.components(separatedBy: "<blockquote>").count - 1 <= MarkdownNesting.maxQuoteDepth)
    }

    @Test(arguments: ["", "\u{FEFF}", "1. ", "- [ ]\n  ", "   "])
    func deepQuotesKeepTextInLastLevel(prefix: String) throws {
        for marker in ["> ", ">", ">\t", ">   "] {
            let markdown = prefix + Self.repeated(marker, 400) + "最里层\n\n结束"
            guard case .native(let document) = parser.render(.init(html: "", visibleMarkdown: markdown)) else {
                Issue.record("深层引用应保持原生渲染")
                continue
            }
            #expect(Self.depths(document.blocks).quotes == MarkdownNesting.maxQuoteDepth)
            #expect(Self.text(document.blocks).hasSuffix("最里层结束"))
        }
    }

    @Test func quoteRelayKeepsEveryReply() throws {
        let count = 60
        var lines = (0..<count).flatMap { [Self.repeated("> ", $0 + 1) + "用户\($0) 说", Self.repeated("> ", $0 + 1)] }
        for floor in (0..<count).reversed() {
            lines += [Self.repeated("> ", floor), Self.repeated("> ", floor) + "回复\(floor)。"]
        }
        let result = parser.render(.init(html: "", visibleMarkdown: lines.joined(separator: "\n")))
        guard case .native(let document) = result else { Issue.record("引用接龙应保持原生渲染"); return }
        #expect(Self.depths(document.blocks).quotes == MarkdownNesting.maxQuoteDepth)
        let expected = (0..<count).map { "用户\($0) 说" } + (0..<count).reversed().map { "回复\($0)。" }
        #expect(Self.text(document.blocks) == expected.joined())
    }

    // MARK: - 不误伤正常内容

    @Test func markdownWithinLimitStaysUntouched() {
        let markdown = Self.repeated("> ", 10) + "x\r\n\r\n> > a >>> b\n\n- [x] " + Self.repeated("> ", 12) + "c\n\na " + Self.repeated(">", 40)
        #expect(MarkdownNesting.parse(markdown) { $0.text } == markdown)
    }

    @Test func codeBlocksKeepLeadingArrows() {
        let arrows = Self.repeated(">", 12) + " 合并冲突"
        for markdown in [
            "```\n\(arrows)\n```",
            "前文\n\n    \(arrows)\n\n后文",
            "> ```\n> \(arrows)\n> ```",
            "- 项目\n\n  ~~~\n  \(arrows)\n  ~~~",
            "```\r\n\(arrows)\r\n```"
        ] {
            #expect(MarkdownNesting.parse(markdown) { $0.text } == markdown)
        }
        // 同一篇里只还原代码块，真正的深层引用仍然合并。
        let quote = Self.repeated("> ", 12) + "x"
        #expect(MarkdownNesting.parse("```\n\(arrows)\n```\n\n" + quote) { $0.text } == "```\n\(arrows)\n```\n\n" + Self.repeated("> ", 10) + "x")
    }

    @Test func longBoldListKeepsReplyRelation() {
        let markdown = "@Mori [#3](/post-1-1#3) 你好\n\n" + (0..<2000).map { "- **项目\($0)**：`a_b_c` 说明" }.joined(separator: "\n")
        guard case .native = parser.render(.init(html: "", visibleMarkdown: markdown)) else {
            Issue.record("长列表应保持原生渲染")
            return
        }
        #expect(CommentReplyRelationParser.extractTargets(from: markdown, postID: "1", currentFloor: 9) == [3])
    }

    @Test func ordinaryShapesStayNative() {
        let dashes = Self.repeated("- ", 200).trimmingCharacters(in: .whitespaces)
        #expect(parser.render(.init(html: "", visibleMarkdown: dashes)) == .native(.init(blocks: [.divider])))
        let ordered = Self.repeated("1. ", 40) + "x"
        guard case .native(let document) = parser.render(.init(html: "", visibleMarkdown: ordered)) else {
            Issue.record("40 层有序列表应保持原生渲染")
            return
        }
        #expect(Self.depths(document.blocks).total == 40)
        for markdown in [Self.repeated("some_long_variable_name ", 2000), Self.repeated("**重点** 和 *强调*\n\n", 2000)] {
            #expect(!MarkdownNesting.exceedsInlineLimit(markdown))
        }
    }

    // MARK: - 超限降级

    @Test func excessiveNestingFallsBack() {
        let reply = "@Mori [#3](/post-1-1#3) 你好\n\n"
        #expect(CommentReplyRelationParser.extractTargets(from: reply, postID: "1", currentFloor: 9) == [3])
        for tail in [Self.repeated("- ", 1200) + "x", Self.repeated("*", 3000) + "x" + Self.repeated("*", 3000)] {
            let markdown = reply + tail
            #expect(parser.render(.init(html: "<p>x</p>", visibleMarkdown: markdown)) == .webpage(html: "<p>x</p>"))
            #expect(CommentReplyRelationParser.extractTargets(from: markdown, postID: "1", currentFloor: 9).isEmpty)
            #expect(CommentReplyRelationParser.displayMarkdown(from: markdown, parentFloor: 3, postID: "1", currentFloor: 9) == markdown)
        }
        // 能安全解析但层数过深的列表，由解析器自己拦下。
        let list = (0..<100).map { Self.repeated("  ", $0) + "- x" }.joined(separator: "\n")
        #expect(parser.render(.init(html: "<p>x</p>", visibleMarkdown: list)) == .webpage(html: "<p>x</p>"))
        #expect(CommentReplyRelationParser.extractTargets(from: reply + list, postID: "1", currentFloor: 9) == [3])
    }

    @Test func bracketBudgetCoversAttributesLinksAndMixedMarkup() {
        let reply = "@Mori [#3](/post-1-1#3) 你好\n\n"
        let limit = Self.repeated("^[", 1000) + "a" + Self.repeated("](x)", 1000)
        #expect(!MarkdownNesting.exceedsInlineLimit(limit))
        #expect(MarkdownNesting.exceedsInlineLimit("*a\n" + limit + "\nb*"))
        #expect(!MarkdownNesting.exceedsInlineLimit(Self.repeated("[INFO] msg ", 5000)))
        #expect(!MarkdownNesting.exceedsInlineLimit(Self.repeated("^[x](a)\n\n", 1001)))
        for input in [
            Self.repeated("^[", 5000) + "a" + Self.repeated("](x)", 5000),
            Self.repeated("[", 5000) + "a](u)" + Self.repeated("[]](u)", 4999),
            Self.repeated("[", 1001) + "a" + Self.repeated("][ref]", 1001),
            Self.repeated("![^[", 501) + "a" + Self.repeated("](x)](x)", 501)
        ] {
            let markdown = reply + input
            #expect(MarkdownNesting.exceedsInlineLimit(markdown))
            #expect(parser.render(.init(html: "fallback", visibleMarkdown: markdown)) == .webpage(html: "fallback"))
            #expect(CommentReplyRelationParser.extractTargets(from: markdown, postID: "1", currentFloor: 9).isEmpty)
            #expect(CommentReplyRelationParser.displayMarkdown(from: markdown, parentFloor: 3, postID: "1", currentFloor: 9) == markdown)
        }
    }

    @Test func quotedTabUsesRemainingDepth() {
        let group = #"<div class="nsk-magic-tabs"><div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>内容</p></div></div>"#
        let html = "<blockquote>\(group)</blockquote>"
        for count in [9, 10, 40, 5000] {
            let markdown = "> :::: tabs\n> ::: tab-item A\n> \u{FEFF}" + Self.repeated("> ", count) + "内容"
            guard case .native(let document) = parser.render(.init(html: html, visibleMarkdown: markdown)) else {
                Issue.record("引用内分栏应保持原生渲染")
                continue
            }
            #expect(Self.depths(document.blocks).quotes == 10)
            #expect(Self.text(document.blocks).contains("内容"))
        }
        let prefix = "> :::: tabs\n> ::: tab-item A\n> "
        for count in [59, 60] {
            let markdown = prefix + Self.repeated("- ", count) + "内容"
            let result = parser.render(.init(html: html, visibleMarkdown: markdown))
            if count == 60 {
                #expect(result == .webpage(html: html))
            } else if case .native(let document) = result {
                #expect(Self.depths(document.blocks).total == 60)
            } else {
                Issue.record("引用与列表合计 60 层应保持原生渲染")
            }
        }
    }

    @Test func unfinishedFencesDoNotRestoreFollowingQuotes() {
        for prefix in ["- ```\n", "> ```\n- "] {
            let markdown = prefix + Self.repeated("> ", 200) + "正文"
            #expect(MarkdownNesting.parse(markdown) { $0.text } == prefix + Self.repeated("> ", 10) + "正文")
        }
        let code = "    ```\n    " + Self.repeated(">", 15) + "末行"
        #expect(MarkdownNesting.parse(code) { $0.text } == code)
    }

    @Test func shortTabLinesUseColumnsForListBudget() {
        let line = Self.repeated("\t", 250) + "- x"
        #expect(MarkdownNesting.exceedsListLimit(line))
        #expect(MarkdownNesting.exceedsListLimit(Self.repeated("a", 1100) + "\n" + line))
        #expect(!MarkdownNesting.exceedsListLimit(Self.repeated("\t", 249) + "- x"))
    }

    @Test func previewKeepsTextOfDeepQuotes() {
        let html = MarkdownPreviewHTMLRenderer.html(from: Self.repeated("> ", 40) + "最里层")
        #expect(html == Self.repeated("<blockquote>", 10) + "<p>最里层</p>" + Self.repeated("</blockquote>", 10))
    }

    // MARK: - HTML

    @Test func htmlFlatteningKeepsContentAndPairs() {
        let html = Self.repeated("<blockquote>", 30) + "<p>x</p>" + Self.repeated("</blockquote><p>y</p>", 30)
        #expect(MarkdownNesting.flatteningHTML(html)
            == Self.repeated("<blockquote>", 10) + "<p>x</p>" + Self.repeated("<p>y</p>", 20) + Self.repeated("</blockquote><p>y</p>", 10))
        // 并列的标签再多也不算嵌套。
        let siblings = Self.repeated("<blockquote><p><strong>a</strong></p></blockquote>", 50)
        #expect(MarkdownNesting.flatteningHTML(siblings) == siblings)
    }

    @Test func htmlFlatteningReadsTagsPrecisely() {
        let open = Self.repeated("<blockquote>", 10), close = Self.repeated("</blockquote>", 10)
        // 属性值里的尖括号不是标签边界。
        #expect(MarkdownNesting.flatteningHTML(open + "<blockquote title=\"1 > 0\">x</blockquote>" + close) == open + "x" + close)
        let untouched = open + "<img alt=\"<blockquote>\"><!-- <blockquote> --><pre><code>&lt;blockquote&gt;</code></pre><p don't>x</p>" + close
        #expect(MarkdownNesting.flatteningHTML(untouched) == untouched)
        // 未闭合、错位和多余的结束标签都不能让后面的配对错开。
        #expect(MarkdownNesting.flatteningHTML(Self.repeated("<blockquote>", 15) + "x") == open + "x")
        #expect(MarkdownNesting.flatteningHTML(open + "</b><blockquote><b>x</blockquote>" + close + "<b>y</b>") == open + "</b><b>x" + close + "<b>y</b>")
    }

    @Test(arguments: ["strong", "span", "div", "sup"])
    func deepSignatureMarkupKeepsText(tag: String) async {
        for count in [60, 240, 3000] {
            let html = Self.repeated("<\(tag)>", count) + "签名" + Self.repeated("</\(tag)>", count)
            let blocks = await Task.detached { DetailSignatureDocument.blocks(html: html, baseURL: NodeSeekSite.baseURL) }.value
            #expect(blocks == [.paragraph([.text("签名", tag == "strong" ? .bold : [], nil)])])
        }
    }
}
