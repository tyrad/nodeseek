@testable import nodeseek
import Testing
import UIKit

/// 从后台解析到主线程搭视图走完整条路。栈溢出会结束测试进程，跑完即说明没有崩溃。
/// 每份内容的最深处都写「最里层」，用来确认文字没有丢失。
@MainActor
struct DetailNestingRenderTests {
    private static let sources: [String: String] = [
        "引用": String(repeating: "> ", count: 500) + "最里层",
        "引用接龙": (0..<60).map { String(repeating: "> ", count: $0 + 1) + "用户\($0)\n" + String(repeating: "> ", count: $0 + 1) }
            .joined(separator: "\n") + "\n" + String(repeating: "> ", count: 60) + "最里层",
        "引用列表交替": String(repeating: "> - ", count: 50) + "最里层",
        "列表": (0..<50).map { String(repeating: "  ", count: $0) + "- " + ($0 == 49 ? "最里层" : "项目") }.joined(separator: "\n"),
        "星号": String(repeating: "*", count: 900) + "最里层" + String(repeating: "*", count: 900)
    ]

    @Test(arguments: sources.keys.sorted())
    func deepMarkdownRendersNatively(name: String) async throws {
        let width: CGFloat = 361
        let request = DetailFloorRequest(
            id: name, version: 1, source: .init(html: "", visibleMarkdown: try #require(Self.sources[name])),
            appearance: .init(width: width, pointSize: 17, scale: 3, dark: false), baseURL: NodeSeekSite.baseURL
        )
        let layout = await withCheckedContinuation { continuation in
            _ = DetailFloorRenderer().start(request) { _, layout in continuation.resume(returning: layout) }
        }
        guard case .native(let blocks) = layout else {
            Issue.record("\(name)应保持原生渲染")
            return
        }
        #expect(Self.text(in: blocks).contains("最里层"))
        let stack = DetailBlockStack()
        stack.axis = .vertical
        stack.append(blocks, to: stack, width: width)
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        #expect(size.height > 0)
    }

    private static func text(in blocks: [DetailLayoutBlock]) -> String {
        blocks.map { block in
            switch block {
            case .text(let snapshot): return snapshot.string
            case .quote(let children, _), .tabs(_, _, let children): return text(in: children)
            case .widget: return ""
            }
        }.joined()
    }

    @Test func deepestQuoteStillHasReadableWidth() {
        var width: CGFloat = 361
        for _ in 0..<MarkdownNesting.maxQuoteDepth { width = DetailQuoteLayout.contentWidth(width) }
        #expect(width > 100)
    }
}
