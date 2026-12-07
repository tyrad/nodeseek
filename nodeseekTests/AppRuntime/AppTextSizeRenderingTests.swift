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

    /// 首页列表和详情页头只跟随 App 内字号；系统字号调到辅助功能档也不能放大，否则与热榜、正文对不上。
    @MainActor @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func listAndDetailHeaderIgnoreSystemTextSize(size: UIContentSizeCategory) throws {
        let settings = AppTextSizeSettings.shared
        let previous = settings.pointOffset
        settings.setPointOffset(2)
        defer { settings.setPointOffset(previous) }

        let post = PostSummary(id: "1", title: "标题", url: URL(fileURLWithPath: "/1"), authorName: "mist",
                               nodeName: "Dev", replyCount: 1, viewCount: 1, lastActivityText: "1min ago")
        let context = PostSummaryLayout.Context.current(
            width: 390, traitCollection: UITraitCollection(preferredContentSizeCategory: size)
        )
        let layout = PostSummaryLayout.make(item: PostListItem(post: post, isVisited: false), context: context)
        let titleFont = try #require(layout.title.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let metadataFont = try #require(layout.metadata.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(titleFont.pointSize == AppTypography.listTitleFont().pointSize)
        #expect(metadataFont.pointSize == AppTypography.listMetadataFont().pointSize)

        let cell = DetailFloorListCell(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        if #available(iOS 17.0, *) { cell.traitOverrides.preferredContentSizeCategory = size }
        cell.configureHeader(title: "主帖", requiredLevel: nil, name: "mist", badges: [], time: nil, floor: nil)
        #expect(cell.heading.font.pointSize == AppTypography.detailTitleFont().pointSize)
    }

    /// 其他界面的语义字体和 UIFontMetrics 也只按系统默认档取值，系统辅助功能字号不放大。
    @Test func semanticFontsIgnoreSystemTextSize() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let huge = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        for style: UIFont.TextStyle in [.body, .headline, .footnote, .caption1, .title1] {
            let expected = UIFont.preferredFont(forTextStyle: style, compatibleWith: large).pointSize
            #expect(AppTypography.preferredFont(forTextStyle: style, compatibleWith: huge).pointSize == expected)
            #expect(AppTypography.preferredFont(forTextStyle: style).pointSize == expected)
        }
        let scaled = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .systemFont(ofSize: 15), compatibleWith: AppTypography.fixedContentSizeTraits(huge))
        #expect(scaled.pointSize == 15)
        let bold = UITraitCollection(traitsFrom: [huge, UITraitCollection(legibilityWeight: .bold)])
        #expect(AppTypography.fixedContentSizeTraits(bold).legibilityWeight == .bold)
    }

    /// 系统样式列表按语义样式换成 App 字号；重复调用不叠加，页面自定义字体不动。
    @MainActor @Test func systemListFontsFollowAppTextSize() {
        let settings = AppTextSizeSettings.shared
        let previousOffset = settings.pointOffset
        settings.setPointOffset(8)
        defer { settings.setPointOffset(previousOffset) }

        let body = AppTypography.preferredFont(forTextStyle: .body)
        let scaled = AppTypography.appFont(matching: body)
        #expect(scaled.pointSize == body.pointSize + 8)
        #expect(AppTypography.appFont(matching: scaled).pointSize == scaled.pointSize)
        // 新系统上这些字体的 textStyle 属性是字重用途而非语义样式，也要原样保留
        let customFonts = [
            UIFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular),
            UIFont.systemFont(ofSize: 15, weight: .semibold),
            UIFont.systemFont(ofSize: 17)
        ]
        for custom in customFonts {
            #expect(AppTypography.appFont(matching: custom) == custom)
        }

        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = "标题"
        content.secondaryText = "数值"
        cell.contentConfiguration = content
        AppTypography.applyTextSize(to: cell)
        let applied = cell.contentConfiguration as? UIListContentConfiguration
        #expect(applied?.textProperties.font.pointSize == body.pointSize + 8)
        #expect(applied?.secondaryTextProperties.font.pointSize == body.pointSize + 8)

        let legacy = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        legacy.textLabel?.text = "标题"
        let legacyBase = legacy.textLabel?.font.pointSize ?? 0
        AppTypography.applyTextSize(to: legacy)
        #expect(legacy.textLabel?.font.pointSize == legacyBase + 8)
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
