//
//  AppTextSizeRenderingTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/10.
//

import Testing
import UIKit
@testable import nodeseek

@Suite(.serialized)
struct AppTextSizeRenderingTests {
    @Test func detailHTMLRendererUsesAppTextSizeForBodyText() throws {
        let previousOffset = AppTextSizeSettings.shared.pointOffset
        AppTextSizeSettings.shared.setPointOffset(2)
        defer { AppTextSizeSettings.shared.setPointOffset(previousOffset) }

        let blocks = DTCoreTextHTMLContentRenderer().render(
            fragment: "<p>正文预览</p>",
            baseURL: try #require(URL(string: "https://www.nodeseek.com")),
            maxImageWidth: 320
        )

        let font = try #require(renderedFont(in: blocks, matching: "正文预览"))
        #expect(font.pointSize == 19)
    }

    @MainActor @Test func tableAndCodeUseOnlyAppSizeOffset() {
        let settings = AppTextSizeSettings.shared
        let previous = settings.pointOffset
        defer { settings.setPointOffset(previous) }
        // 基础字号固定，只叠加 App 内偏移；若改回系统文本样式，偏移 4 时就对不上。
        for offset: CGFloat in [0, 4] {
            settings.setPointOffset(offset)
            #expect(DetailTableLayout.font(isHeader: false).pointSize == 15 + offset)
            #expect(DetailTableLayout.font(isHeader: true).pointSize == 15 + offset)
            #expect(DetailCodeBlockLayout.codeFont.pointSize == 13 + offset)
        }
    }

    private func renderedFont(in blocks: [RenderedContentBlock], matching text: String) -> UIFont? {
        for block in blocks {
            switch block {
            case .text(let attributed):
                let range = (attributed.string as NSString).range(of: text)
                guard range.location != NSNotFound else { continue }
                return attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            case .quote(let quoteBlock):
                if let font = renderedFont(in: quoteBlock.children, matching: text) {
                    return font
                }
            case .stardust, .vote, .terminal, .tabs, .table, .codeBlock, .image, .iframeLink, .imagePlaceholder, .unsupported:
                continue
            }
        }
        return nil
    }
}
