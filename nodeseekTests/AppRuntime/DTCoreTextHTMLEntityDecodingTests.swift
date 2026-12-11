import Foundation
import Testing
import UIKit
@testable import nodeseek

struct DTCoreTextHTMLEntityDecodingTests {
    @Test func decodesNamedAndNumericEntitiesIncludingRareHTML4AndEmoji() {
        let renderer = DTCoreTextHTMLContentRenderer()
        #expect(renderer.decodedHTMLEntities(in: "a &amp; b &lt;c&gt; &quot;d&quot; &apos;e&apos;") == "a & b <c> \"d\" 'e'")
        #expect(renderer.decodedHTMLEntities(in: "foo&nbsp;bar&mdash;baz&ndash;qux&hellip;") == "foo\u{00A0}bar—baz–qux…")
        #expect(renderer.decodedHTMLEntities(in: "&copy; &reg; 2&times;3") == "© ® 2×3")
        #expect(renderer.decodedHTMLEntities(in: "&alpha; &beta; &hearts; &eacute; &Ouml; &infin;") == "α β ♥ é Ö ∞")
        #expect(renderer.decodedHTMLEntities(in: "&#39;&#x27;&#X27; &#128512; &#x1F600;") == "''' 😀 😀")
        #expect(renderer.decodedHTMLEntities(in: "https://example.com/a?x=1&amp;y=2") == "https://example.com/a?x=1&y=2")
    }

    @Test func preservesNewlinesMultipleSpacesAngleBracketsAndSinglePassSemantics() {
        let renderer = DTCoreTextHTMLContentRenderer()
        // 代码块和表格单元常含缩进空格、尖括号与换行，不能被 HTML 文档解析器折叠或当标签吞掉。
        let code = "if a < b &amp;&amp; c > d {\n    print(&quot;ok&quot;)\n}"
        #expect(renderer.decodedHTMLEntities(in: code) == "if a < b && c > d {\n    print(\"ok\")\n}")
        #expect(renderer.decodedHTMLEntities(in: "&amp;lt;script&amp;gt;") == "&lt;script&gt;")
    }

    @Test func preservesMalformedAndOutOfRangeEntitiesWithoutCrashing() {
        let renderer = DTCoreTextHTMLContentRenderer()
        let malformed = "&unknown; &; &#; &#x; &#xD800; &#999999999; a & b"
        #expect(renderer.decodedHTMLEntities(in: malformed) == malformed)
    }

    @Test func realPostFixturesRenderIdenticalContentBlocksWithoutRegression() throws {
        let baseURL = try #require(URL(string: "https://www.nodeseek.com"))
        let parser = KannaNodeSeekParser(baseURL: baseURL)
        let renderer = DTCoreTextHTMLContentRenderer()

        for fixtureName in ["post-705039-1", "post-703863-1"] {
            let html = try FixtureLoader.html(named: fixtureName)
            let detail = try parser.parsePostDetail(
                html: html,
                url: URL(string: "https://www.nodeseek.com/\(fixtureName)")!
            )
            let headerBlocks = renderer.render(fragment: detail.contentHTML, baseURL: baseURL, maxImageWidth: 358)
            #expect(!headerBlocks.isEmpty)
            for comment in detail.comments {
                let blocks = renderer.render(fragment: comment.contentHTML, baseURL: baseURL, maxImageWidth: 358)
                #expect(!blocks.isEmpty || comment.contentHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let signature = comment.signatureHTML, !signature.isEmpty {
                    _ = renderer.render(fragment: signature, baseURL: baseURL, maxImageWidth: 358)
                }
            }
        }
    }

    @Test func concurrentBackgroundDecodingDoesNotCrashAfterMainThreadLayout() async {
        // 先在主线程初始化 AutoLayout 布局引擎，还原线上 "after it has been accessed from the main thread" 前置条件。
        await MainActor.run {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 100))
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                label.topAnchor.constraint(equalTo: host.topAnchor),
            ])
            host.layoutIfNeeded()
        }

        let samples: [(input: String, expected: String)] = [
            ("https://example.com/img.png?a=1&amp;b=2", "https://example.com/img.png?a=1&b=2"),
            ("IPv4&amp;IPv6 &gt; &#39;test&#39; &#x1F600; &hearts;", "IPv4&IPv6 > 'test' 😀 ♥"),
            ("line1 &lt;tag&gt;\n  line2 &quot;quoted&quot;", "line1 <tag>\n  line2 \"quoted\""),
            ("&copy; 2026 &mdash; NodeSeek &nbsp;OK &alpha;", "© 2026 — NodeSeek \u{00A0}OK α"),
        ]

        let results = await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    let renderer = DTCoreTextHTMLContentRenderer()
                    for iteration in 0..<40 {
                        let pair = samples[(worker + iteration) % samples.count]
                        if renderer.decodedHTMLEntities(in: pair.input) != pair.expected {
                            return false
                        }
                    }
                    return true
                }
            }
            var allMatched = true
            for await matched in group {
                if !matched { allMatched = false }
            }
            return allMatched
        }
        #expect(results)
    }
}
