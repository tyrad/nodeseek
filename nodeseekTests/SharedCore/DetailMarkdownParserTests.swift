import CoreFoundation
import Foundation
import Kanna
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct DetailMarkdownParserTests {
    let parser = DetailMarkdownParser(baseURL: NodeSeekSite.baseURL)
    private struct Page: Decodable {
        struct Item: Decodable { let id: String; let markdown: String; let html: String; let main: Bool }
        let path: String
        let items: [Item]
    }

    private func data(_ name: String) throws -> Data {
        #if SWIFT_PACKAGE
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
        #else
        let url = Bundle(for: FixtureBundle.self).url(forResource: name, withExtension: "json")
        #endif
        return try Data(contentsOf: #require(url))
    }
    private final class FixtureBundle {}

    private func parse(_ text: String) throws -> [DetailDocument.Block] {
        let result = parser.render(.init(html: "", visibleMarkdown: text))
        guard case .native(let doc) = result else { throw TestError.fallback }
        return doc.blocks
    }
    private enum TestError: Error { case fallback }

    private struct VisibleContent {
        var paragraphs: [String] = []
        var links: [URL] = []
        var images: [URL] = []

        mutating func read(_ runs: [DetailDocument.Inline]) {
            var paragraph = ""
            for run in runs {
                switch run {
                case let .text(text, _, url):
                    paragraph += text
                    if let url { links.append(url) }
                case .sticker(_, let url): images.append(url)
                }
            }
            paragraphs.append(paragraph)
        }

        mutating func read(_ blocks: [DetailDocument.Block]) {
            for block in blocks {
                switch block {
                case .paragraph(let runs), .heading(_, let runs): read(runs)
                case .callout(let header, let children):
                    // 网页省略标题时显示首字母大写的类型名。
                    paragraphs.append(header.title.isEmpty ? header.kind.rawValue.capitalized : header.title)
                    read(children)
                case .quote(let children): read(children)
                case .list(_, let items): for item in items { read(item) }
                case .table(let rows):
                    for cell in rows.joined() {
                        switch cell {
                        case .inline(let runs): read(runs)
                        case .image(let url): images.append(url)
                        }
                    }
                case .details(_, let title, let children): paragraphs.append(title); read(children)
                case .tabs(_, let tabs): for tab in tabs { paragraphs.append(tab.title); read(tab.blocks) }
                case .code(_, let text), .terminal(let text): paragraphs.append(text)
                case .image(_, let url): images.append(url)
                case .stardust, .vote, .divider, .brokenImage: break
                }
            }
        }
    }

    private func compareWithPage(_ item: Page.Item, blocks: [DetailDocument.Block]) throws {
        let html = item.html.replacingOccurrences(of: "<span data-ansicode=\"27\"></span>", with: "ESCAPE_FOR_TEST")
            .replacingOccurrences(of: "<span data-ansicode=\"8\"></span>", with: "BACKSPACE_FOR_TEST")
        let body = try Kanna.HTML(html: "<html><body>\(html)</body></html>", encoding: .utf8)
        func url(_ raw: String?) -> URL? {
            guard let raw, let resolved = URL(string: raw, relativeTo: NodeSeekSite.baseURL)?.absoluteURL else { return nil }
            if resolved.path == "/jump", let target = URLComponents(url: resolved, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "to" })?.value {
                return URL(string: target)
            }
            return resolved
        }
        var native = VisibleContent()
        native.read(blocks)
        let links = body.css("a[href]").compactMap { url($0["href"]) }
        let images = body.css("img[src]").compactMap { url($0["src"]) }
        #expect(native.links == links, "链接与网页不同：\(item.id)")
        #expect(native.images == images, "图片与网页不同：\(item.id)")
        func normalize(_ string: String) -> String {
            string.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let content = body.xpath("//p[not(ancestor::li)] | //li[not(descendant::ul or descendant::ol)] | //th | //td | //pre | //h1 | //h2 | //h3 | //h4 | //h5 | //h6 | //*[@class='nsk-magic-tab-title'] | //*[@class='markdown-alert-title']")
        let expected = content.map { normalize(($0.text ?? "").replacingOccurrences(of: "ESCAPE_FOR_TEST", with: "\u{1b}").replacingOccurrences(of: "BACKSPACE_FOR_TEST", with: "\u{8}")) }.filter { !$0.isEmpty }
        let actual = native.paragraphs.map(normalize).filter { !$0.isEmpty }
        if expected != actual {
            let first = zip(expected, actual).first { $0 != $1 }
            Issue.record("网页正文与原生段落不同：\(item.id)，\(expected.count)/\(actual.count)，\(first?.0.prefix(60) ?? "") / \(first?.1.prefix(60) ?? "")")
        }
    }

    @Test func capturedFloorsAndReview() throws {
        let pages = try JSONDecoder().decode([Page].self, from: data("post-markdown-pages"))
        #expect(pages.flatMap(\.items).count == 47)
        for page in pages {
            for item in page.items {
                let config = ["postData": ["comments": [[
                    "commentId": item.main ? 1 : 2, "blocked": false, "markdown": item.markdown
                ]]]]
                let payload = try JSONSerialization.data(withJSONObject: config)
                let detail = try self.page(payload: String(decoding: payload, as: UTF8.self),
                                           main: item.main ? item.html : "", reply: item.main ? "" : item.html)
                let source = item.main ? DetailFloorSource(post: detail) : DetailFloorSource(comment: detail.comments[0])
                guard case .native(let document) = parser.render(source) else {
                    Issue.record("网页取源后意外回退：\(item.id)")
                    continue
                }
                let blocks = document.blocks
                try compareWithPage(item, blocks: blocks)
                if page.path == "/post-1067722-1" && item.main {
                    let tabs = try #require(blocks.compactMap { if case .tabs(_, let tabs) = $0 { tabs } else { nil } }.first)
                    #expect(tabs.map(\.title) == ["💻基本信息", "🎬IP质量", "🌐网络质量", "📍回程路由"])
                    let reports = tabs.flatMap(\.blocks).compactMap { if case .terminal(let ansi) = $0 { ansi } else { nil } }
                    #expect(reports.count == 2)
                    for text in reports { #expect(item.markdown.contains(text)); #expect(text.contains("\u{1B}[")) }
                }
            }
        }
    }

    @Test func post1074312RendersStardustAndPreservesRemainingBlocks() throws {
        let captured = try JSONDecoder().decode(Page.self, from: data("post-1074312"))
        let main = try #require(captured.items.first)
        #expect(main.main)
        #expect(captured.items.count == 11)
        let config = ["postData": ["comments": [["commentId": 1, "blocked": false, "markdown": main.markdown]]]]
        let payload = try JSONSerialization.data(withJSONObject: config)
        let detail = try page(payload: String(decoding: payload, as: UTF8.self), main: main.html, reply: "")
        let source = DetailFloorSource(post: detail)
        #expect(source.visibleMarkdown == main.markdown)
        guard case .native(let document) = parser.render(source),
              case .stardust(let receipt) = document.blocks.first else {
            Issue.record("主楼首块应为星辰收款卡")
            return
        }
        #expect(receipt.memberID == 32297 && receipt.referenceID == 48395171)
        #expect(receipt.amount == 100 && receipt.note == "Pay with Stardust" && receipt.oneTime)
        let remaining = try #require(main.markdown.split(separator: "\n", maxSplits: 1).last)
        #expect(parser.render(.init(html: main.html, visibleMarkdown: String(remaining))) ==
                .native(.init(blocks: Array(document.blocks.dropFirst()))))
        for reply in captured.items where !reply.main {
            guard case .native = parser.render(.init(html: reply.html, visibleMarkdown: reply.markdown)) else {
                Issue.record("回复意外回退：\(reply.id)")
                continue
            }
        }
    }

    @Test(arguments: ["---", "***", "_ _ _"])
    func post1107464RendersParagraphsSeparatedByThematicBreak(marker: String) throws {
        let first = "标题可能起的不太好 改一下."
        let last = "怎么感觉公网暴露危险程度堪比裸奔了,NAS是不是不能暴露公网了?"
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"\#(first)\n\n\#(marker)\n\n\#(last)"}]}}"#
        let html = "<p>\(first)</p>\n<hr>\n<p>\(last)</p>\n"
        let detail = try page(payload: payload, main: html, reply: "")
        #expect(parser.render(DetailFloorSource(post: detail)) == .native(.init(blocks: [
            .paragraph([.text(first, [], nil)]), .divider, .paragraph([.text(last, [], nil)])
        ])))
        let partial = try page(payload: payload, main: "<p>\(first)</p><hr>", reply: "")
        #expect(partial.visibleMarkdown == nil)
    }

    @Test func associatesSourceByCommentIDEvenWhenConfigOrderDiffers() throws {
        let payload = #"{"postData":{"comments":[{"commentId":2,"blocked":false,"markdown":"回复"},{"commentId":1,"blocked":false,"markdown":"主帖"}]}}"#
        let detail = try page(payload: payload, main: "<p>主帖</p>", reply: "<p>回复</p>")
        #expect(DetailFloorSource(post: detail).visibleMarkdown == "主帖")
        #expect(DetailFloorSource(comment: detail.comments[0]).visibleMarkdown == "回复")
        #expect(DetailFloorSource(comment: detail.comments[1]).visibleMarkdown == nil)
    }

    @Test func siteCalloutKeepsNativeSourceOnlyWithDecorativeIcon() throws {
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"> [!note] 标题\n> 正文"}]}}"#
        let icon = #"<svg class="markdown-alert-icon" aria-hidden="true"><path d="M0 0"/></svg>"#
        let article = #"<div class="markdown-alert markdown-alert-note"><span class="markdown-alert-title">\#(icon)标题</span><p>正文</p></div>"#
        let source = DetailFloorSource(post: try page(payload: payload, main: article, reply: ""))
        #expect(parser.render(source) == .native(.init(blocks: [
            .callout(.init(kind: .note, title: "标题"), [.paragraph([.text("正文", [], nil)])])
        ])))
        for hidden in [article + "<p aria-hidden='true'>隐藏正文</p>",
                       article.replacingOccurrences(of: "<path", with: "<text>隐藏正文</text><path"),
                       article.replacingOccurrences(of: "<svg", with: "<svg hidden"),
                       article.replacingOccurrences(of: "<span", with: "<span aria-hidden='true'")] {
            let detail = try page(payload: payload, main: hidden, reply: "")
            #expect(detail.visibleMarkdown == nil)
        }
    }

    @Test func post1108034TaskItemsKeepWebText() throws {
        let source = """
        ### 订阅渠道尝试

        - [x] Google Play 订阅
        - [x] iOS 订阅

        后续正文
        """
        let blocks = try parse(source)
        var content = VisibleContent()
        content.read(blocks)
        #expect(content.paragraphs == ["订阅渠道尝试", "[x] Google Play 订阅", "[x] iOS 订阅", "后续正文"])
    }

    @Test func mixedTaskItemsKeepNumberingNestingAndInlineStyles() throws {
        let source = """
        3. 普通项
           - [ ] **待办**
           - [X] [完成](/)
        4. `[x]`
        """
        let expected: [DetailDocument.Block] = [.list(start: 3, items: [
            [.paragraph([.text("普通项", [], nil)]), .list(start: nil, items: [
                [.paragraph([.text("[ ] ", [], nil), .text("待办", .bold, nil)])],
                [.paragraph([.text("[X] ", [], nil), .text("完成", [], URL(string: "https://www.nodeseek.com/"))])]
            ])],
            [.paragraph([.text("[x]", .code, nil)])]
        ])]
        #expect(try parse(source) == expected)
    }

    @Test func calloutsKeepNestedBlocksAndOrdinaryQuoteBoundaries() throws {
        let body: DetailDocument.Block = .paragraph([.text("正文", [.bold], nil)])
        for kind: DetailDocument.Callout.Kind in [.note, .tip, .important, .warning, .caution] {
            let source = "> [!\(kind.rawValue.uppercased())]\n> **正文**\n>\n> > 引用"
            #expect(try parse(source) == [.callout(.init(kind: kind, title: ""), [
                body, .quote([.paragraph([.text("引用", [], nil)])])
            ])])
        }
        for literal in ["> [!other] 提示", #"> \[!note] 转义"#, "> 普通引用\n> [!tip]"] {
            guard case .quote = try parse(literal).first else {
                Issue.record("应保留普通引用：\(literal)")
                continue
            }
        }
    }

    @Test func post1081430RendersSiteCalloutsNatively() throws {
        let captured = try JSONDecoder().decode(Page.self, from: data("post-1081430"))
        let main = try #require(captured.items.first)
        let config = ["postData": ["comments": [["commentId": 1, "blocked": false, "markdown": main.markdown]]]]
        let payload = try JSONSerialization.data(withJSONObject: config)
        let detail = try page(payload: String(decoding: payload, as: UTF8.self), main: main.html, reply: "")
        let source = DetailFloorSource(post: detail)
        // 站点给提示框图标加了 aria-hidden，不能因此整楼退回网页正文。
        #expect(source.visibleMarkdown == main.markdown)
        guard case .native(let document) = parser.render(source) else {
            Issue.record("原帖主楼意外回退到网页正文")
            return
        }
        let callouts = document.blocks.compactMap { block -> (DetailDocument.Callout, [DetailDocument.Block])? in
            if case let .callout(header, body) = block { (header, body) } else { nil }
        }
        #expect(callouts.map(\.0) == [
            .init(kind: .note, title: "锁价与取消："),
            .init(kind: .important, title: "白号提前买（有一定概率，非必出）："),
            .init(kind: .tip, title: ""),
            .init(kind: .note, title: "欢迎补充和提问")
        ])
        // 逐个提示框对照网页：标题和正文段落都要一致，标题行不能混进正文。
        let html = try Kanna.HTML(html: "<html><body>\(main.html)</body></html>", encoding: .utf8)
        let alerts = Array(html.xpath("//div[contains(concat(' ', normalize-space(@class), ' '), ' markdown-alert ')]"))
        #expect(alerts.count == callouts.count)
        func normalize(_ string: String) -> String { string.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        for (alert, (header, body)) in zip(alerts, callouts) {
            var native = VisibleContent()
            native.read([.callout(header, body)])
            let expected = alert.xpath("./span[@class='markdown-alert-title'] | ./p").map { normalize($0.text ?? "") }.filter { !$0.isEmpty }
            let actual = native.paragraphs.map(normalize).filter { !$0.isEmpty }
            #expect(actual == expected)
        }
    }

    @Test func calloutsInsideListsAndTabsAndQuoteFirstLineRules() throws {
        let callout: DetailDocument.Block = .callout(.init(kind: .note, title: "标题"), [.paragraph([.text("正文", [], nil)])])
        #expect(try parse("- > [!note] 标题\n  > 正文") == [.list(start: nil, items: [[callout]])])
        #expect(try parse(":::: tabs\n::: tab-item A\n> [!note] 标题\n> 正文\n:::\n::::") == [.tabs(line: 0, sections: [.init(title: "A", blocks: [callout])])])
        #expect(try parse("> [!note] 标题\n> 正文\n>\n> 第二段") == [.callout(.init(kind: .note, title: "标题"), [
            .paragraph([.text("正文", [], nil)]), .paragraph([.text("第二段", [], nil)])
        ])])
        // 网页把标记后的整行原样作为标题，不解析其中的 Markdown。
        #expect(try parse(#"> [!tip] **重点** a\_b"# + "\n> 正文") == [.callout(.init(kind: .tip, title: #"**重点** a\_b"#), [
            .paragraph([.text("正文", [], nil)])
        ])])
        guard case .quote? = try parse(">\n> [!note] 标题").first else {
            Issue.record("标记不在引用首行时应保留普通引用")
            return
        }
        // 换行落在加粗里时无法只去掉标题行，退回网页正文，而不是吞掉正文。
        #expect(parser.render(.init(html: "整楼", visibleMarkdown: "> [!note] **标题\n> 正文**")) == .webpage(html: "整楼"))
    }

    @Test func restrictedOrUncertainFloorsOnlyExposeWebpage() throws {
        for (flags, article) in [
            (#""blocked":true"#, "<p>屏蔽提示</p>"),
            (#""blocked":false,"deleted":true"#, "<p>作者撤回</p>"),
            (#""blocked":false"#, "<p><strong>已删除</strong></p>"),
            (#""blocked":false"#, "<a href='/help'>状态未知</a>"),
            (#""floorIndex":1"#, "<p>只显示提示</p>"),
            (#""blocked":false"#, "<p>可见提示<span hidden>SECRET</span></p>")
        ] {
            let payload = #"{"postData":{"comments":[{"commentId":1,\#(flags),"markdown":"SECRET"},{"commentId":2,\#(flags),"markdown":"SECRET"}]}}"#
            let detail = try page(payload: payload, main: article, reply: article)
            for source in [DetailFloorSource(post: detail), DetailFloorSource(comment: detail.comments[0])] {
                #expect(source.visibleMarkdown == nil)
                #expect(!source.html.contains("SECRET"))
                #expect(parser.render(source) == .webpage(html: source.html))
            }
        }
    }

    @Test func floorsThatMerelyMentionNoticeWordsKeepTheirMarkdown() throws {
        // 取自 1067259 第 3 页 #22、1044406 #3、1058358 主楼：作者自己写到「已删除」「权限不足」，原文数据未标记屏蔽或删除。
        let reply = "（已删除，不小心重复发布了上面的内容，抱歉——版主请帮忙删除）"
        let main = "# 更新\n\n修复提示**权限不足**的问题，已删除旧配置"
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"\#(main.replacingOccurrences(of: "\n", with: "\\n"))"},{"commentId":2,"blocked":false,"markdown":"\#(reply)"}]}}"#
        let detail = try page(payload: payload, main: "<h1>更新</h1><p>修复提示<strong>权限不足</strong>的问题，已删除旧配置</p>", reply: "<p>\(reply)</p>")
        #expect(DetailFloorSource(post: detail).visibleMarkdown == main)
        #expect(DetailFloorSource(comment: detail.comments[0]).visibleMarkdown == reply)
    }

    @Test func pageNoticeOverridesAllRawContentButAReplyCannotRestrictThePage() throws {
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"主帖"},{"commentId":2,"blocked":false,"markdown":"回复"}]}}"#
        let ordinary = try page(payload: payload, main: "主帖", reply: "<p>命令提示权限不足</p>")
        #expect(!ordinary.isRestricted)
        #expect(DetailFloorSource(post: ordinary).visibleMarkdown == "主帖")
        let restricted = try page(payload: payload, main: "SECRET", reply: "SECRET", notice: "<div>本帖需要注册用户才能查看</div>")
        #expect(restricted.isRestricted)
        for source in [DetailFloorSource(post: restricted), DetailFloorSource(comment: restricted.comments[0])] {
            #expect(source.visibleMarkdown == nil)
            #expect(source.html == "本帖需要注册用户才能查看")
        }
    }

    @Test func titleOrSignatureMentioningPermissionDoesNotRestrictThePage() throws {
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"主帖"},{"commentId":2,"blocked":false,"markdown":"回复"}]}}"#
        // 标题、签名都是普通楼层内容，只有独立的站点提示才算受限页。
        let detail = try page(payload: payload, main: "主帖", reply: "回复", title: "Docker 提示权限不足怎么办",
                              signature: #"<div class="signature">需要注册用户才能查看的资源别问我</div>"#)
        #expect(!detail.isRestricted)
        #expect(detail.contentHTML == "主帖")
        #expect(DetailFloorSource(post: detail).visibleMarkdown == "主帖")
        #expect(detail.comments.first?.contentHTML == "回复")
    }

    @Test func quotingAReplyKeepsItsSourceWhenNativeRenderingFallsBack() throws {
        let payload = #"{"postData":{"comments":[{"commentId":1,"blocked":false,"markdown":"主帖"},{"commentId":2,"blocked":false,"markdown":"a\\_b 我的帖子已删除了吗"},{"commentId":3,"blocked":true,"markdown":"屏蔽原文"}]}}"#
        let detail = try page(payload: payload, main: "主帖", reply: "<p>a_b 我的帖子已删除了吗</p>")
        let reply = try #require(detail.comments.first { $0.id == "2" })
        // 正文走网页兜底不影响引用：未屏蔽的评论按网页逻辑引用原文。
        #expect(DetailFloorSource(comment: reply).visibleMarkdown == nil)
        #expect(reply.markdown == #"a\_b 我的帖子已删除了吗"#)
        #expect(detail.comments.first { $0.id == "3" }?.markdown == nil)
    }

    @Test func bareLinksStopWhereTheWebpageLinkifierStops() throws {
        let site = try #require(URL(string: "https://example.com"))
        #expect(try parse("官网 https://example.com，欢迎访问") == [.paragraph([.text("官网 ", [], nil), .text("https://example.com", [], site), .text("，欢迎访问", [], nil)])])
        #expect(try parse("(见 https://example.com).") == [.paragraph([.text("(见 ", [], nil), .text("https://example.com", [], site), .text(").", [], nil)])])
        #expect(try parse("https://example.com，@bob") == [.paragraph([.text("https://example.com", [], site), .text("，", [], nil),
                                                                    .text("@bob", [], URL(string: "https://www.nodeseek.com/member?t=bob"))])])
        #expect(try bareLinkTarget("https://en.wikipedia.org/wiki/A_(B)") == "https://en.wikipedia.org/wiki/A_(B)")
    }

    private func page(payload: String, main: String, reply: String, notice: String = "", title: String = "标题", signature: String = "") throws -> PostDetail {
        let html = """
        <div id="nsk-body-left">\(notice)<div class="post-title"><h1><a class="post-title-link">\(title)</a></h1></div>
        <div class="nsk-post"><div class="content-item" id="0" data-comment-id="1"><a class="author-name">楼主</a><article class="post-content">\(main)</article>\(signature)</div>
        <ul class="comments"><li class="content-item" id="1" data-comment-id="2"><a class="author-name">回复者</a><article class="post-content">\(reply)</article></li>
        <li class="content-item" id="2" data-comment-id="3"><a class="author-name">跨页热评</a><article class="post-content">其他楼层</article></li></ul></div></div>
        <script id="temp-script">\(Data(payload.utf8).base64EncodedString())</script>
        """
        return try KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1", page: 1))
    }

    @Test func spacedDetailsInPost1111078KeepsItsImageInsideTheDisclosure() throws {
        let image = URL(string: "https://cdn.nodeimage.com/i/R9tgCWLuTpVQbX4XlQq1AXGXz7ZOdeKz.png")!
        let intro = "在写百度网盘的自动签到脚本。\nchatgpt回了一句:"
        let markdown = "\(intro)\n::: details ChatGPT回答。\n![image](\(image))\n::: "
        let html = "<p>在写百度网盘的自动签到脚本。<br>\nchatgpt回了一句:</p>\n"
            + "<details><summary>ChatGPT回答。</summary><p><img src=\"\(image)\" alt=\"image\"></p></details>"
        let config = ["postData": ["comments": [["commentId": 1, "blocked": false, "markdown": markdown]]]]
        let payload = try JSONSerialization.data(withJSONObject: config)
        let detail = try page(payload: String(decoding: payload, as: UTF8.self), main: html, reply: "")
        let source = DetailFloorSource(post: detail)
        #expect(source.visibleMarkdown == markdown)
        #expect(parser.render(source) == .native(.init(blocks: [
            .paragraph([.text("在写百度网盘的自动签到脚本。", [], nil), .text("\n", [], nil), .text("chatgpt回了一句:", [], nil)]),
            .details(line: 2, title: "ChatGPT回答。", blocks: [.image(alt: "image", url: image)])
        ])))
    }

    @Test func spacedDetailsRespectsContainerBoundaries() throws {
        #expect(try parse("::: details\n:::details 内层\n内容\n:::\n:::\n后文") == [
            .details(line: 0, title: "", blocks: [
                .details(line: 1, title: "内层", blocks: [.paragraph([.text("内容", [], nil)])])
            ]),
            .paragraph([.text("后文", [], nil)])
        ])
        let example = "::: details 示例\n内容\n:::"
        #expect(try parse("```\n\(example)\n```") == [.code(language: nil, text: example + "\n")])
        #expect(try parse("    ::: details 示例") == [.code(language: nil, text: "::: details 示例\n")])
        for line in ["::: details-extra", ":::: details 示例"] {
            #expect(try parse(line) == [.paragraph([.text(line, [], nil)])])
        }
    }

    @Test(arguments: ["- ", "1. "], ["\n", "\r\n", "\r"])
    func disclosureExampleInsideListFenceRemainsCode(listMarker: String, newline: String) throws {
        let indent = String(repeating: " ", count: listMarker.count)
        let example = "::: details 示例\n内容\n:::"
        let nested = example.components(separatedBy: "\n").map { indent + $0 }.joined(separator: "\n")
        let markdown = "\(listMarker)```text\n\(nested)\n\(indent)```\n\n::: details 真正的折叠\n正文\n:::"
        #expect(try parse(markdown.replacingOccurrences(of: "\n", with: newline)) == [
            .list(start: listMarker == "- " ? nil : 1, items: [[.code(language: "text", text: example + "\n")]]),
            .details(line: 6, title: "真正的折叠", blocks: [.paragraph([.text("正文", [], nil)])])
        ])
    }

    @Test func detailsKeepSiblingAndNestedSectionsAfterUnclosedFence() throws {
        // 1100560 的置顶回复：第一段代码在折叠区末尾被截断，最后一层由文末收尾。
        let markdown = """
        :::details 预告
        ```
        示例
        :::
        :::details 新版本
        更新
        :::details 旧版本
        旧内容
        :::
        """
        #expect(try parse(markdown) == [
            .details(line: 0, title: "预告", blocks: [.code(language: nil, text: "示例\n")]),
            .details(line: 4, title: "新版本", blocks: [
                .paragraph([.text("更新", [], nil)]),
                .details(line: 6, title: "旧版本", blocks: [.paragraph([.text("旧内容", [], nil)])])
            ])
        ])
        #expect(try parse(":::details\n```\n:::\n:::details 示例\n```\n:::\n后文") == [
            .details(line: 0, title: "", blocks: [.code(language: nil, text: ":::\n:::details 示例\n")]),
            .paragraph([.text("后文", [], nil)])
        ])
    }

    @Test(arguments: [true, false], [":::details", "::: details"])
    func siblingDisclosureKeepsItsOwnCodeFence(withWebpage: Bool, siblingMarker: String) {
        let markdown = """
        :::details 预告
        ```
        示例
        :::
        \(siblingMarker) 更新
        ```swift
        let x = 1
        ```
        :::
        """
        let html = "<details><summary>预告</summary><pre><code>示例\n</code></pre></details>"
            + "<details><summary>更新</summary><pre><code>let x = 1\n</code></pre></details>"
        #expect(parser.render(.init(html: withWebpage ? html : "", visibleMarkdown: markdown)) == .native(.init(blocks: [
            .details(line: 0, title: "预告", blocks: [.code(language: nil, text: "示例\n")]),
            .details(line: 4, title: "更新", blocks: [.code(language: "swift", text: "let x = 1\n")])
        ])))
    }

    @Test(arguments: [true, false]) func truncatedFencePreservesLiteralContainerLine(withWebpage: Bool) {
        let markdown = ":::details A\n```\n:::\n示例\n:::\n:::details B\n```swift\nx\n```\n:::"
        let html = "<details><summary>A</summary><pre><code>:::\n示例\n</code></pre></details>"
            + "<details><summary>B</summary><pre><code>x\n</code></pre></details>"
        #expect(parser.render(.init(html: withWebpage ? html : "", visibleMarkdown: markdown)) == .native(.init(blocks: [
            .details(line: 0, title: "A", blocks: [.code(language: nil, text: ":::\n示例\n")]),
            .details(line: 5, title: "B", blocks: [.code(language: "swift", text: "x\n")])
        ])))
    }

    @Test func referenceLinksResolveAcrossDisclosureBoundaries() throws {
        let url = URL(string: "https://example.com/docs")!
        let markdown = """
        [文档][HOME]

        :::details 说明
        [内文][home]

        [other]: /other
        :::

        [外文][other]

        [home]: https://example.com/docs
        """
        #expect(try parse(markdown) == [
            .paragraph([.text("文档", [], url)]),
            .details(line: 2, title: "说明", blocks: [.paragraph([.text("内文", [], url)])]),
            .paragraph([.text("外文", [], NodeSeekSite.baseURL.appendingPathComponent("other"))])
        ])
    }

    @Test func truncatedReportKeepsTabsAndANSIAtEndOfPost() {
        // 1131591 主楼在最后一栏的 ANSI 报告中途结束，网页仍输出完整的分栏结构。
        let markdown = ":::: tabs\n::: tab-item A\n开头\n:::\n::: tab-item 网络质量\n```ansi\n\u{1b}[32mAmeric"
        let html = """
        <div class="nsk-magic-tabs enabled">
          <div class="nsk-magic-tab-title is-active">A</div><div class="nsk-magic-tab-body"><p>开头</p></div>
          <div class="nsk-magic-tab-title">网络质量</div>
          <div class="nsk-magic-tab-body"><pre><code class="language-ansi"><span data-ansicode="27"></span>[32mAmeric</code></pre></div>
        </div>
        """
        let tabs: DetailDocument.Block = .tabs(line: 0, sections: [
            .init(title: "A", blocks: [.paragraph([.text("开头", [], nil)])]),
            .init(title: "网络质量", blocks: [.terminal("\u{1b}[32mAmeric\n")])
        ])
        for suffix in ["", "\n```", "\n```\n:::", "\n```\n::::"] {
            #expect(parser.render(.init(html: html, visibleMarkdown: markdown + suffix)) == .native(.init(blocks: [tabs])))
        }
        let tail = DetailDocument.Block.paragraph([.text("后文", [], nil)])
        let source = DetailFloorSource(html: html + "<p>后文</p>", visibleMarkdown: markdown + "\n:::\n::::\n后文")
        #expect(parser.render(source) == .native(.init(blocks: [tabs, tail])))
    }

    @Test func webTabsAllowFlexibleMarkersAndKeepFollowingText() {
        let html = #"<div class="nsk-magic-tabs"><div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>内容</p></div></div><p>后文</p>"#
        let expected: [DetailDocument.Block] = [
            .tabs(line: 0, sections: [.init(title: "A", blocks: [.paragraph([.text("内容", [], nil)])])]),
            .paragraph([.text("后文", [], nil)])
        ]
        for markdown in ["::::tabs\n:::tab-item A\n内容\n:::\n::::\n后文",
                         "::::: tabs\n:::: tab-item A\n内容\n::::\n::::::\n后文"] {
            #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .native(.init(blocks: expected)))
            let mismatch = html.replacingOccurrences(of: ">A<", with: ">B<")
            #expect(parser.render(.init(html: mismatch, visibleMarkdown: markdown)) == .webpage(html: mismatch))
        }
    }

    @Test func literalTabMarkerRequiresEvidenceInItsOwnBody() {
        let markdown = ":::: tabs\n::: tab-item A\n:::note 提示\n内容\n:::\n::: tab-item B\n其他\n:::\n::::"
        let html = """
        <div class="nsk-magic-tabs">
        <div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>:::note 提示<br>内容</p></div>
        <div class="nsk-magic-tab-title">B</div><div class="nsk-magic-tab-body"><p>其他</p></div></div>
        """
        #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .native(.init(blocks: [
            .tabs(line: 0, sections: [
                .init(title: "A", blocks: [.paragraph([.text(":::note 提示", [], nil), .text("\n", [], nil), .text("内容", [], nil)])]),
                .init(title: "B", blocks: [.paragraph([.text("其他", [], nil)])])
            ])
        ])))
        let consumed = html.replacingOccurrences(of: ":::note 提示", with: "")
        for mismatch in [consumed, consumed.replacingOccurrences(of: "内容", with: "<code>:::note</code>"),
                         consumed.replacingOccurrences(of: "其他", with: ":::note 提示")] {
            #expect(parser.render(.init(html: mismatch, visibleMarkdown: markdown)) == .webpage(html: mismatch))
        }
    }

    @Test func missingMiddleTabEndKeepsNestedTitleAndContentInsideFirstTab() {
        let markdown = ":::: tabs\n::: tab-item A\n一\n::: tab-item B\n二\n:::\n::: tab-item C\n三\n:::\n::::"
        let html = """
        <div class="nsk-magic-tabs">
        <div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>一</p>
        <div class="nsk-magic-tab-title">B</div><div class="nsk-magic-tab-body"><p>二</p></div></div>
        <div class="nsk-magic-tab-title">C</div><div class="nsk-magic-tab-body"><p>三</p></div></div>
        """
        #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .native(.init(blocks: [
            .tabs(line: 0, sections: [
                .init(title: "A", blocks: [.paragraph([.text("一", [], nil)]), .paragraph([.text("B", [], nil)]), .paragraph([.text("二", [], nil)])]),
                .init(title: "C", blocks: [.paragraph([.text("三", [], nil)])])
            ])
        ])))
        for mismatch in [html.replacingOccurrences(of: ">B<", with: ">D<"),
                         html.replacingOccurrences(of: "<p>一</p>", with: "<p>一</p></div>").replacingOccurrences(of: "<p>二</p></div></div>", with: "<p>二</p></div>"),
                         html.replacingOccurrences(of: #"<div class="nsk-magic-tab-body"><p>二</p>"#, with: "<div><p>二</p>")] {
            #expect(parser.render(.init(html: mismatch, visibleMarkdown: markdown)) == .webpage(html: mismatch))
        }
    }

    @Test func quotedTabsStayInQuoteAndKeepSourceLines() {
        let markdown = "前文\n\n> 引文\n> :::: tabs\n> ::: tab-item A\n> 内容\n\n后文"
        let group = #"<div class="nsk-magic-tabs"><div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>内容</p></div></div>"#
        let html = "<p>前文</p><blockquote><p>引文</p>\(group)</blockquote><p>后文</p>"
        #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .native(.init(blocks: [
            .paragraph([.text("前文", [], nil)]),
            .quote([.paragraph([.text("引文", [], nil)]),
                    .tabs(line: 3, sections: [.init(title: "A", blocks: [.paragraph([.text("内容", [], nil)])])])]),
            .paragraph([.text("后文", [], nil)])
        ])))
        let outside = "<p>前文</p><blockquote><p>引文</p></blockquote>\(group)<p>后文</p>"
        #expect(parser.render(.init(html: outside, visibleMarkdown: markdown)) == .webpage(html: outside))
        let example = "> ```\n> :::: tabs\n> ```"
        let codeHTML = "<blockquote><pre><code>:::: tabs\n</code></pre></blockquote>"
        #expect(parser.render(.init(html: codeHTML, visibleMarkdown: example)) == .native(.init(blocks: [
            .quote([.code(language: nil, text: ":::: tabs\n")])
        ])))
    }

    // scripts/generate-markdown-tab-fixtures.mjs 用站点 JS 生成的 HTML，等价输入共用一份输出。
    @Test func tabContainersMatchSiteJavaScript() throws {
        struct Group: Decodable {
            let family: String
            let html: String
            let inputs: [String]
        }
        let groups = try JSONDecoder().decode([Group].self, from: data("markdown-tab-parity"))
        #expect(Set(groups.flatMap(\.inputs)).count == 1743)
        var fallbackCount = 0
        var partialIndentCount = 0
        for group in groups {
            let page = try webTabEvents(group.html)
            for markdown in group.inputs {
                let result = parser.render(.init(html: group.html, visibleMarkdown: markdown))
                if page.hasUnassignedText {
                    fallbackCount += 1
                    #expect(result == .webpage(html: group.html), "应保留原网页 \(markdown.debugDescription)")
                    continue
                }
                guard case .native(let document) = result else {
                    Issue.record("\(group.family) 意外回退 \(markdown.debugDescription)")
                    continue
                }
                let actual = nativeTabEvents(document.blocks)
                var expected = page.events
                // 报告刚好截在下一行缩进中时，JS 丢弃该行，原生终端保留原始空格。其余行仍逐字比较。
                if group.family == "report", let last = markdown.split(separator: "\n", omittingEmptySubsequences: false).last,
                   !last.isEmpty, last.allSatisfy({ $0 == " " }) {
                    let index = try #require(expected.lastIndex { $0.hasPrefix("terminal:") })
                    expected[index] += last + "\n"
                    partialIndentCount += 1
                }
                #expect(actual == expected, "\(group.family) \(markdown.debugDescription)")
            }
        }
        #expect(fallbackCount == 33)
        #expect(partialIndentCount == 6)
    }

    // 保留块边界，避免文字相同但出现在错误分栏时也通过。
    private func webTabEvents(_ html: String) throws -> (events: [String], hasUnassignedText: Bool) {
        let escaped = html.replacingOccurrences(of: #"<span data-ansicode="27"></span>"#, with: "ESCAPE_FOR_TEST")
            .replacingOccurrences(of: "\u{1b}", with: "ESCAPE_FOR_TEST")
        let body = try #require(Kanna.HTML(html: "<body>\(escaped)</body>", encoding: .utf8).body)
        func read(_ node: Kanna.XMLElement) throws -> [String] {
            let text = (node.text ?? "").replacingOccurrences(of: "ESCAPE_FOR_TEST", with: "\u{1b}")
            func children() throws -> [String] { try node.xpath("./*").flatMap(read) }
            switch node["class"] ?? node.tagName {
            case "body": return try children()
            case "blockquote": return try ["quote"] + children() + ["/quote"]
            case "details": return try ["details"] + children() + ["/details"]
            case "summary": return ["summary:" + text]
            case "nsk-magic-tabs": return try ["tabs"] + children() + ["/tabs"]
            case "nsk-magic-tab-title":
                // 网页切换事件只绑定在分栏容器的直属标题上。
                let direct = node.xpath("parent::*[@class='nsk-magic-tabs']").count == 1
                return [(direct ? "tab:" : "p:") + text]
            case "nsk-magic-tab-body":
                let direct = node.xpath("parent::*[@class='nsk-magic-tabs']").count == 1
                return try children() + (direct ? ["/tab"] : [])
            case "p": return ["p:" + text]
            case "pre":
                let language = node.at_xpath("./code")?["class"] ?? "language-"
                // 未闭合的围栏在文件末尾可能缺少 Swift Markdown 自动补的最后一个换行。
                let kind = language == "language-ansi" ? "terminal" : language
                return [kind + ":" + text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n")]
            default: throw TestError.fallback
            }
        }
        // 网页把段落放在分栏组下、所有栏之外时，原生分栏无法无损承载。
        return (try read(body), body.at_css(".nsk-magic-tabs > p") != nil)
    }

    private func nativeTabEvents(_ blocks: [DetailDocument.Block]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .quote(let children): return ["quote"] + nativeTabEvents(children) + ["/quote"]
            case .details(_, let title, let children):
                return ["details", "summary:" + title] + nativeTabEvents(children) + ["/details"]
            case .tabs(_, let tabs):
                let items = tabs.flatMap { ["tab:" + $0.title] + nativeTabEvents($0.blocks) + ["/tab"] }
                return ["tabs"] + items + ["/tabs"]
            case .paragraph(let runs):
                var content = VisibleContent()
                content.read(runs)
                return ["p:" + content.paragraphs.joined()]
            case .terminal(let text): return ["terminal:" + text]
            case .code(let language, let text): return ["language-" + (language ?? "") + ":" + text]
            default: return ["unexpected: \(block)"]
            }
        }
    }

    @Test func implicitTabEndRequiresMatchingWebGroup() {
        let markdown = ":::: tabs\n::: tab-item A\n正文"
        let html = #"<div class="nsk-magic-tabs"><div class="nsk-magic-tab-title">A</div><div class="nsk-magic-tab-body"><p>正文</p></div></div>"#
        let tail = "\n::::\n后文"
        let complete = markdown + "\n:::" + tail
        #expect(parser.render(.init(html: html + "<p>后文</p>", visibleMarkdown: markdown + tail)) ==
            parser.render(.init(html: html, visibleMarkdown: complete)))
        for mismatch in ["", "<p>正文</p>", html.replacingOccurrences(of: ">A<", with: ">B<"),
                         html.replacingOccurrences(of: "nsk-magic-tab-body", with: "other"), html + html] {
            #expect(parser.render(.init(html: mismatch, visibleMarkdown: markdown)) == .webpage(html: mismatch))
        }
        // 前面同名的完整分栏不能替后面残缺的分栏作证。
        #expect(parser.render(.init(html: html, visibleMarkdown: complete + "\n" + markdown)) == .webpage(html: html))
    }

    @Test func votesAndLiteralDelimiters() throws {
        let pages = try JSONDecoder().decode([Page].self, from: data("detail-replay-pages"))
        let vote = try #require(pages.first { $0.path == "/post-917518-1" }?.items.first)
        #expect(try parse(vote.markdown) == [.vote(3108)])
        #expect(try parse("> 前\n> nsapp://vote?id=3108\n> 后") == [.quote([.paragraph([.text("前", [], nil)]), .vote(3108), .paragraph([.text("后", [], nil)])])])
        let tab = ":::: tabs\n::: tab-item A\nnsapp://vote?id=3108\n\n```\n::::\n```\n:::\n::::"
        #expect(try parse(tab) == [.tabs(line: 0, sections: [.init(title: "A", blocks: [.vote(3108), .code(language: nil, text: "::::\n")])])])
        #expect(try parse("`:xhj003: @a nsapp://vote?id=3`") == [.paragraph([.text(":xhj003: @a nsapp://vote?id=3", .code, nil)])])
        for bad in ["前\n\n:::: tabs\n::: tab-item A\n后", "前 nsapp://vote?id=bad", "<iframe src='x'></iframe>"] {
            #expect(parser.render(.init(html: "整楼", visibleMarkdown: bad)) == .webpage(html: "整楼"))
        }
    }

    private func bareLinkTarget(_ text: String) throws -> String {
        let blocks = try parse(text)
        guard case .paragraph(let runs) = blocks.first, case .text(let label, _, let link) = runs.first else {
            throw TestError.fallback
        }
        #expect(label == text)
        return try #require(link).absoluteString
    }

    @Test func onlyDoubleTildesStrikeTextInTheDetail() throws {
        let share = "/~99423cRA5z~:/"
        #expect(try parse(share) == [.paragraph([.text(share, [], nil)])])
        #expect(try parse("~单~ 和 ~~双~~") == [.paragraph([.text("~单~ 和 ", [], nil), .text("双", .strike, nil)])])
        #expect(try parse("中文 ~**强调**~") == [.paragraph([.text("中文 ~", [], nil), .text("强调", .bold, nil), .text("~", [], nil)])])
        #expect(try parse("> ~跨\r\n> 行~") == [.quote([.paragraph([.text("~跨", [], nil), .text("\n", [], nil), .text("行~", [], nil)])])])
        #expect(try parse("~x~ [链接](/~user~/)") == [.paragraph([.text("~x~ ", [], nil), .text("链接", [], NodeSeekSite.baseURL.appendingPathComponent("~user~/"))])])
        #expect(try parse(#"\~原样\~"#) == [.paragraph([.text("~原样~", [], nil)])])
        #expect(try parse("`~原样~`") == [.paragraph([.text("~原样~", .code, nil)])])
        #expect(try bareLinkTarget("https://example.com/~user~/file") == "https://example.com/~user~/file")
        #expect(try parse("~~~swift\n~x~\n~~~") == [.code(language: "swift", text: "~x~\n")])
    }

    @Test func mixedEscapesSurviveNavigation() throws {
        let raw = "https://example.com/a%2Fb中文?q=%23）&raw=%xx#段"
        let target = "https://example.com/a%2Fb%E4%B8%AD%E6%96%87?q=%23%EF%BC%89&raw=%25xx#%E6%AE%B5"
        #expect(CFURLCreateWithString(nil, raw as CFString, nil) == nil)
        let rendered = try bareLinkTarget(raw)
        #expect(rendered == target)
        #expect(CFURLCreateWithString(nil, rendered as CFString, nil) != nil)
        #expect(try bareLinkTarget(target) == target)
    }

    @Test func bareDomainsLinkedByTheWebpageStayLinks() throws {
        // 取自 832584 #83：网页把不带协议的域名转成了跳转链接。
        let html = #"<p>可以把 <a href="/jump?to=http%3A%2F%2Fping.nodeseek.com" target="_blank">ping.nodeseek.com</a> 跳转过去，xping.nodeseek.com 不算</p>"#
        let result = parser.render(.init(html: html, visibleMarkdown: "可以把 ping.nodeseek.com 跳转过去，xping.nodeseek.com 不算"))
        let url = try #require(URL(string: "http://ping.nodeseek.com"))
        #expect(result == .native(.init(blocks: [.paragraph([
            .text("可以把 ", [], nil), .text("ping.nodeseek.com", [], url), .text(" 跳转过去，xping.nodeseek.com 不算", [], nil),
        ])])))
        // 网页没有链接的域名保持普通文字。
        #expect(try parse("README.md") == [.paragraph([.text("README.md", [], nil)])])
    }

    @Test func imageComparisonTableKeepsFloorNative() throws {
        // 584268 帖 86 楼的表格紧跟正文，每列各放一张对比图。
        let left = try #require(URL(string: "https://setu.iw233.top/large/ec43126fgy1i9d793igevj20wf11hb29.jpg"))
        let right = try #require(URL(string: "https://setu.iw233.top/large/ec43126fgy1i9d79434rnj20wf18zhdt.jpg"))
        let markdown = """
        现在这个脚本好像还有点问题？
        核心太多了 CPU利用好像不全.
        或者说跑出来的分差距有点大.
        |9654 ES|7B12 X 2|
        |---|---|
        |![MRv9KcBgcRTln4nXcy4xVur6IdYqfKRk.webp](\(left))|![9Bb5PYPxIzvXZXfKevhQMIpYc6PM3hjK.webp](\(right))|
        """
        let blocks = try parse(markdown)
        #expect(blocks.count == 2)
        guard case .paragraph = blocks.first else {
            Issue.record("表格前缺少原生正文")
            return
        }
        #expect(blocks.last == .table(rows: [
            [.inline([.text("9654 ES", [], nil)]), .inline([.text("7B12 X 2", [], nil)])],
            [.image(left), .image(right)],
        ]))
    }

    @Test func invalidImageAddressStaysNativeAsBrokenImage() throws {
        // 取自 1074863 #1：图片地址只有 https://，网页显示加载失败。
        #expect(try parse("![image](https://)-10+1") == [.brokenImage(alt: "image"), .paragraph([.text("-10+1", [], nil)])])
    }

    @Test func unrecognizedContainerSyntaxMatchesWebpageLiteralParagraph() throws {
        // 取自 810146 主楼：作者带入外部博客的 :::note 提示块，网页未将其解析为容器，按普通段落原样显示。
        let body = "加密算法本身通常不改变底层 PMTU，真正改变安全载荷大小的是传输方式和封装层。比如 TCP、TLS/REALITY、WS/gRPC、QUIC、HY2、TUIC、WireGuard、overlay 隧道，它们的开销不一样。"
        let markdown = """
        ```bash frame="terminal" title="PMTU ladder"
        tracepath -n <peer>
        ```

        :::note[关于协议]
        \(body)
        :::

        ---
        """
        let html = """
        <pre><code class="language-bash">tracepath -n &lt;peer&gt;
        </code></pre>
        <p>:::note[关于协议]<br>
        \(body)<br>
        :::</p>
        <hr>
        """
        let expected: [DetailDocument.Block] = [
            .code(language: #"bash frame="terminal" title="PMTU ladder""#, text: "tracepath -n <peer>\n"),
            .paragraph([
                .text(":::note[关于协议]", [], nil), .text("\n", [], nil),
                .text(body, [], nil), .text("\n", [], nil),
                .text(":::", [], nil),
            ]),
            .divider,
        ]
        #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .native(.init(blocks: expected)))
        #expect(try parse(markdown) == expected)

        // 标记后半段含行内样式或实体转义时，网页仍保留开头的 :::note 前缀，继续走原生解析。
        let styledMarkdown = ":::note[**关于协议** & 说明]\n正文\n:::"
        let styledHTML = "<p>:::note[<strong>关于协议</strong> &amp; 说明]<br>正文<br>:::</p>"
        #expect(parser.render(.init(html: styledHTML, visibleMarkdown: styledMarkdown)) == .native(.init(blocks: [
            .paragraph([
                .text(":::note[", [], nil), .text("关于协议", .bold, nil), .text(" & 说明]", [], nil),
                .text("\n", [], nil), .text("正文", [], nil), .text("\n", [], nil), .text(":::", [], nil),
            ]),
        ])))
    }

    @Test func unknownContainerConsumedByWebpageStillFallsBack() throws {
        // 网页实际把 ::: 行消费成容器（正文不再含字面 ::: 标记）时，即使同楼代码块里出现相同字样，仍整楼回退网页渲染。
        let markdown = """
        ```text
        ::: spoiler
        示例
        :::
        ```

        ::: spoiler
        隐藏内容
        :::
        """
        let html = """
        <pre><code>::: spoiler
        示例
        :::
        </code></pre>
        <div class="spoiler"><p>隐藏内容</p></div>
        """
        #expect(parser.render(.init(html: html, visibleMarkdown: markdown)) == .webpage(html: html))

        // 网页缺少对应分栏时，即使其他段落出现相同字面标记也不能作为依据。
        let nested = ":::: tabs\n::: tab-item A\n:::note[标题]\n内容\n:::\n::::"
        let nestedHTML = "<p>:::note[标题]<br>内容</p>"
        #expect(parser.render(.init(html: nestedHTML, visibleMarkdown: nested)) == .webpage(html: nestedHTML))
        #expect(throws: (any Error).self) { try parse(nested) }

        // 容器外单独出现的 :::: 与 ::: tab-item 同样以网页是否保留字面标记为准。
        for line in ["::::", "::: tab-item A"] {
            let literalHTML = "<p>\(line)</p>"
            #expect(parser.render(.init(html: literalHTML, visibleMarkdown: line)) == .native(.init(blocks: [.paragraph([.text(line, [], nil)])])))
            let consumedHTML = #"<div class="tab-item"><p>内容</p></div>"#
            #expect(parser.render(.init(html: consumedHTML, visibleMarkdown: line)) == .webpage(html: consumedHTML))
        }
    }

    @Test func literalContainerLinesCoexistWithTabs() throws {
        // 同楼既有站点 tabs 又有搬运来的 :::note 时，两者互不干扰，顺序前后都能原生解析。
        let note = ":::note[提示]\n正文\n:::"
        let tabs = ":::: tabs\n::: tab-item A\n内容\n:::\n::::"
        let noteBlock: DetailDocument.Block = .paragraph([
            .text(":::note[提示]", [], nil), .text("\n", [], nil), .text("正文", [], nil), .text("\n", [], nil), .text(":::", [], nil),
        ])
        let sections = [DetailDocument.Tab(title: "A", blocks: [.paragraph([.text("内容", [], nil)])])]
        let html = #"<p>:::note[提示]<br>正文<br>:::</p><div class="tabs"><div class="tab-item"><p>内容</p></div></div>"#
        #expect(parser.render(.init(html: html, visibleMarkdown: note + "\n\n" + tabs)) == .native(.init(blocks: [noteBlock, .tabs(line: 4, sections: sections)])))
        #expect(parser.render(.init(html: html, visibleMarkdown: tabs + "\n\n" + note)) == .native(.init(blocks: [.tabs(line: 0, sections: sections), noteBlock])))
    }

    @Test func lineBreaksAroundImagesDoNotBecomeBlankParagraphs() throws {
        // 取自 1075030 主楼：文字与多张图片之间只隔换行，旧版图片紧挨着排列。
        let a = try #require(URL(string: "https://example.com/a.webp")), b = try #require(URL(string: "https://example.com/b.webp"))
        #expect(try parse("文字\n![a](https://example.com/a.webp)\n![b](https://example.com/b.webp)\n结尾") == [
            .paragraph([.text("文字", [], nil)]), .image(alt: "a", url: a), .image(alt: "b", url: b), .paragraph([.text("结尾", [], nil)]),
        ])
    }

    @Test func relativeLinkAndImageKeepExistingEscapes() throws {
        let raw = "/a%2Fb 中文?q=%23）"
        let url = try #require(URL(string: "/a%2Fb%20%E4%B8%AD%E6%96%87?q=%23%EF%BC%89", relativeTo: NodeSeekSite.baseURL)?.absoluteURL)
        #expect(try parse("[详情](<" + raw + ">)") == [.paragraph([.text("详情", [], url)])])
        #expect(try parse("![图](<" + raw + ">)") == [.image(alt: "图", url: url)])
        #expect(try bareLinkTarget("https://[::1]/a%2Fb") == "https://[::1]/a%2Fb")
        #expect(parser.render(.init(html: "网页", visibleMarkdown: "[链接](<https://bad host/path>)")) == .webpage(html: "网页"))
    }

    @Test func dialectMatchesCapturedExamples() throws {
        struct Example: Decodable { struct Item: Decodable { let markdown: String; let html: String }; let item: Item; let match: String }
        let cases = try JSONDecoder().decode([String: Example].self, from: data("detail-replay-dialect"))
        for (key, example) in cases { if case .webpage = parser.render(.init(html: "", visibleMarkdown: example.item.markdown)) { Issue.record("Unexpected fallback: \(key)") } }
        #expect(try parse("# 标题\n\n甲\n乙") == [.heading(2, [.text("标题", [], nil)]), .paragraph([.text("甲", [], nil), .text("\n", [], nil), .text("乙", [], nil)])])
        #expect(try parse("**点进去**就") == [.paragraph([.text("点进去", .bold, nil), .text("就", [], nil)])])
        let url = try #require(cases["urlBoundary"]?.match)
        let page = try #require(cases["urlBoundary"])
        let anchor = try #require(Kanna.HTML(html: page.item.html, encoding: .utf8).at_xpath("//a"))
        let href = try #require(anchor["href"])
        let jump = try #require(URLComponents(string: href))
        let target = try #require(jump.queryItems?.first(where: { $0.name == "to" })?.value)
        #expect(try bareLinkTarget(url) == target)
        #expect(try parse("| A |\n|---|\n| <br> |") == [.table(rows: [[.inline([.text("A", [], nil)])], [.inline([.text("<br>", [], nil)])]])])
        let sticker = try #require(NodeSeekStickerLibrary.urlsByToken["xhj003"])
        #expect(try parse("@男朋友 :xhj003:") == [.paragraph([.text("@男朋友", [], URL(string: "/member?t=%E7%94%B7%E6%9C%8B%E5%8F%8B", relativeTo: NodeSeekSite.baseURL)?.absoluteURL), .text(" ", [], nil), .sticker(token: ":xhj003:", url: sticker)])])
    }
}
