//
//  PostSummaryCellTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/4/28.
//

import Testing
import UIKit
@testable import nodeseek

@MainActor
struct PostSummaryCellTests {
    @Test(arguments: [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge])
    func categoryKeepsEssentialMetadataOnNarrowRows(size: UIContentSizeCategory) {
        let post = PostSummary(id: "1", title: "帖子", url: URL(fileURLWithPath: "/1"),
                               authorName: String(repeating: "长名字", count: 20), nodeName: " 新板块 ",
                               replyCount: 123, viewCount: 5678, lastActivityText: "12min ago")
        let item = PostListItem(post: post, isVisited: false)
        var context = PostSummaryLayout.Context.current(
            width: 320, traitCollection: UITraitCollection(preferredContentSizeCategory: size), showsCategory: true
        )
        let layout = PostSummaryLayout.make(item: item, context: context)
        #expect(layout.metadata.string.hasSuffix("新板块"))
        #expect(layout.metadata.string.contains("123"))
        #expect(layout.metadata.string.contains("12min ago"))
        #expect(!layout.metadata.string.contains(post.authorName))
        #expect(layout.metadataFrame.maxY <= layout.height)
        context.showsCategory = false
        #expect(!PostSummaryLayout.make(item: item, context: context).metadata.string.contains("新板块"))
    }

    @Test func compactCategoryRowKeepsShortAuthorAndActivityInline() {
        let post = PostSummary(id: "1", title: "长标题", url: URL(fileURLWithPath: "/1"),
                               authorName: "酒神", nodeName: "Dev", replyCount: 817,
                               viewCount: 497232, lastActivityText: "15h 15min ago")
        for width in stride(from: 330, through: 434, by: 2) {
            let context = PostSummaryLayout.Context.current(
                width: CGFloat(width), traitCollection: UITraitCollection(preferredContentSizeCategory: .large),
                showsCategory: true
            )
            let layout = PostSummaryLayout.make(item: PostListItem(post: post, isVisited: false), context: context)
            #expect(layout.metadata.string.hasPrefix("酒神"))
            #expect(layout.metadata.string.contains("817"))
            #expect(layout.metadata.string.hasSuffix("15h 15min ago  Dev"))
            #expect(layout.metadataFrame.minX == layout.titleFrame.minX)
            #expect(ceil(layout.metadata.size().width) <= layout.metadataFrame.width)
        }
    }

    @Test func metadataTextOmitsNodeNameAndWideSeparators() {
        let post = PostSummary(
            id: "1",
            title: "标题",
            url: URL(string: "https://www.nodeseek.com/post-1")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 4,
            viewCount: 34,
            lastActivityText: "22s ago"
        )

        let text = PostSummaryText.metadataAttributedText(for: post).string

        #expect(text.contains("mist"))
        #expect(text.contains("34"))
        #expect(text.contains("4"))
        #expect(text.contains("22s ago"))
        #expect(!text.contains("NodeSeek"))
        #expect(!text.contains(" · "))
    }

    @Test func homeCompactsViewCountAtEverySizeAndKeepsExactReplyCount() {
        let post = PostSummary(
            id: "1", title: "帖子", url: URL(fileURLWithPath: "/1"), authorName: "酒神", nodeName: "Dev",
            replyCount: 820, viewCount: 503_479, lastActivityText: "1h 41min ago"
        )
        let item = PostListItem(post: post, isVisited: false)
        for pointOffset in [CGFloat(0), 3] {
            let context = PostSummaryLayout.Context(
                width: 402, pointOffset: pointOffset, userInterfaceStyle: .light, displayScale: 3,
                specialFollowRules: [], showsCategory: true, compactsViewCount: true
            )
            let layout = PostSummaryLayout.make(item: item, context: context)
            #expect(layout.metadata.string.contains("50.3w"))
            #expect(layout.metadata.string.contains("820"))
            #expect(layout.metadata.string.hasSuffix("1h 41min ago  Dev"))
            #expect(ceil(layout.metadata.size().width) <= layout.metadataFrame.width)
        }
        #expect(PostSummaryText.metadataAttributedText(for: post).string.contains("503479"))
    }

    @Test(arguments: [(999, "999"), (1_000, "1k"), (1_100, "1.1k"), (9_999, "9.9k"), (10_000, "1w")])
    func homeViewCountUnitBoundaries(count: Int, expected: String) {
        let post = PostSummary(
            id: "1", title: "帖子", url: URL(fileURLWithPath: "/1"), authorName: "", nodeName: nil,
            replyCount: 1100, viewCount: count, lastActivityText: nil
        )
        let metadata = PostSummaryText.metadataAttributedText(for: post, compactsViewCount: true).string
        #expect(metadata == "\u{FFFC} \(expected)  \u{FFFC} 1100")
    }

    @Test func metadataTextOmitsMissingAuthorFallback() {
        let post = PostSummary(
            id: "4",
            title: "缺少作者",
            url: URL(string: "https://www.nodeseek.com/post-4")!,
            authorName: "未知用户",
            nodeName: "NodeSeek",
            replyCount: 2,
            viewCount: 10,
            lastActivityText: "1min ago"
        )

        let text = PostSummaryText.metadataAttributedText(for: post).string

        #expect(!text.contains("未知用户"))
        #expect(text.contains("10"))
        #expect(text.contains("2"))
        #expect(text.contains("1min ago"))
        #expect(!text.hasPrefix("  "))
    }

    @Test func postSummaryCellUsesDenseReadingListTypography() throws {
        let post = PostSummary(
            id: "2",
            title: "nodeimage.com 正式版发布！附带论坛内自动上传图片脚本",
            url: URL(string: "https://www.nodeseek.com/post-2")!,
            authorName: "shuai",
            nodeName: "NodeSeek",
            replyCount: 961,
            viewCount: 475454,
            lastActivityText: "6h 30min ago"
        )
        let titleText = PostSummaryText.titleAttributedText(for: post)
        let metadataText = PostSummaryText.metadataAttributedText(for: post)

        #expect(PostListCellStyle.Typography.titleMaximumNumberOfLines == 0)
        #expect(titleText.string == post.title)
        #expect(titleText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == ReadingColors.unreadTitle)
        #expect((titleText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == AppTextSizeSettings.adjustedPointSize(basePointSize: 17))
        #expect(PostListCellStyle.Typography.titleWeight == .medium)
        #expect(PostListCellStyle.Typography.metadataMaximumNumberOfLines == 1)
        #expect((metadataText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == AppTextSizeSettings.adjustedPointSize(basePointSize: 13))
        #expect(metadataText.string.contains("shuai"))
        #expect(metadataText.string.contains("475454"))
        #expect(metadataText.string.contains("961"))
        #expect(metadataText.string.contains("6h 30min ago"))
    }

    @Test func postSummaryCellUsesCompactAvatarMetrics() {
        #expect(PostListCellStyle.Avatar.size == 48)
        #expect(PostListCellStyle.Avatar.cornerRadius == 9)
        #expect(PostListCellStyle.Avatar.skeletonSize == 48)
        #expect(PostListCellStyle.Layout.horizontalSpacing == 10)
    }

    @Test func postSummaryCellUsesCompactVerticalInsets() {
        #expect(PostListCellStyle.Layout.verticalContentInset == 8)
    }

    @Test func visitedPostTitleUsesSecondaryColor() {
        let post = PostSummary(
            id: "6",
            title: "已访问标题",
            url: URL(string: "https://www.nodeseek.com/post-6")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 1,
            lastActivityText: "just now"
        )

        let titleText = PostSummaryText.titleAttributedText(for: post, isVisited: true)

        #expect(titleText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .secondaryLabel)
    }

    // MARK: - 搜索关键词高亮

    private func searchPost(title: String = "出一台美西 VPS，年付 10 刀") -> PostSummary {
        PostSummary(
            id: "1047296",
            title: title,
            url: URL(string: "https://www.nodeseek.com/post-1047296-1")!,
            authorName: "mist",
            nodeName: "交易",
            replyCount: 3,
            lastActivityText: "1min ago"
        )
    }

    @Test func searchTermsAreBoldWithSubtleBackgroundIgnoringCase() throws {
        let title = PostSummaryText.titleAttributedText(for: searchPost(), searchHighlightTerms: ["美西", "vps"])
        let source = title.string as NSString

        for term in ["美西", "VPS"] {
            let location = source.range(of: term).location
            let font = try #require(title.attribute(.font, at: location, effectiveRange: nil) as? UIFont)
            #expect(fontWeight(font) > fontWeight(PostListCellStyle.Typography.titleFont), "\(term) 应加粗")
            #expect(title.attribute(.backgroundColor, at: location, effectiveRange: nil) as? UIColor == SearchKeywordHighlighter.backgroundColor)
        }
        let plain = source.range(of: "出").location
        #expect(title.attribute(.backgroundColor, at: plain, effectiveRange: nil) == nil)
        let plainFont = try #require(title.attribute(.font, at: plain, effectiveRange: nil) as? UIFont)
        #expect(fontWeight(plainFont) == fontWeight(PostListCellStyle.Typography.titleFont))
    }

    private func fontWeight(_ font: UIFont) -> CGFloat {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? CGFloat) ?? 0
    }

    /// 首页不传关键词：标题和改动前完全一致，即使标题里含有搜过的词。
    @Test func titleWithoutSearchTermsIsUnchanged() {
        let post = searchPost()
        let plain = PostSummaryText.titleAttributedText(for: post)
        let emptyTerms = PostSummaryText.titleAttributedText(for: post, searchHighlightTerms: [])

        #expect(plain.isEqual(to: emptyTerms))
        var hasBackground = false
        plain.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: plain.length)) { value, _, _ in
            if value != nil { hasBackground = true }
        }
        #expect(hasBackground == false)
    }

    @Test func specialFollowColorWinsWhenOverlappingSearchTerm() throws {
        let rules = [try SpecialFollowKeywordRule(keyword: "美西", colorHex: "#34C759")]
        let title = PostSummaryText.titleAttributedText(
            for: searchPost(),
            specialFollowRules: rules,
            searchHighlightTerms: ["美西"]
        )
        let location = (title.string as NSString).range(of: "美西").location
        let background = try #require(title.attribute(.backgroundColor, at: location, effectiveRange: nil) as? UIColor)
        #expect(background != SearchKeywordHighlighter.backgroundColor)
    }

    @Test func searchTermsSplitOnWhitespaceAndDeduplicate() {
        #expect(SearchKeywordHighlighter.terms(from: "  美西  VPS vps\n年付 ") == ["美西", "VPS", "年付"])
        #expect(SearchKeywordHighlighter.terms(from: "   ") == [])
    }

    @Test func postTitleHighlightsSpecialFollowKeywordBackground() throws {
        let post = PostSummary(
            id: "7",
            title: "NodeImage 正式版发布",
            url: URL(string: "https://www.nodeseek.com/post-7")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 1,
            lastActivityText: "just now"
        )
        let rules = [
            try SpecialFollowKeywordRule(keyword: "nodeimage", colorHex: "#34C759")
        ]

        let titleText = PostSummaryText.titleAttributedText(for: post, specialFollowRules: rules)

        let hitBackgroundColor = try #require(titleText.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let hitTextColor = try #require(titleText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let normalTextColor = try #require(titleText.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? UIColor)
        #expect(hitBackgroundColor.isEqual(UIColor(hex: "#34C759")))
        #expect(hitTextColor.isEqual(UIColor.white))
        #expect(titleText.attribute(.backgroundColor, at: 10, effectiveRange: nil) == nil)
        #expect(normalTextColor.isEqual(ReadingColors.unreadTitle))
    }

    @Test func metadataHighlightsSpecialFollowAuthorNameBackground() throws {
        let post = PostSummary(
            id: "8",
            title: "普通标题",
            url: URL(string: "https://www.nodeseek.com/post-8")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 1,
            viewCount: 12,
            lastActivityText: "just now"
        )
        let rules = [
            try SpecialFollowKeywordRule(keyword: "mist", colorHex: "#FF9500")
        ]

        let metadataText = PostSummaryText.metadataAttributedText(for: post, specialFollowRules: rules)

        let hitBackgroundColor = try #require(metadataText.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let hitTextColor = try #require(metadataText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let viewCountRange = (metadataText.string as NSString).range(of: "12")
        #expect(viewCountRange.location != NSNotFound)
        let normalTextColor = try #require(metadataText.attribute(.foregroundColor, at: viewCountRange.location, effectiveRange: nil) as? UIColor)
        #expect(hitBackgroundColor.isEqual(UIColor(hex: "#FF9500")))
        #expect(hitTextColor.isEqual(UIColor.white))
        #expect(metadataText.attribute(.backgroundColor, at: viewCountRange.location, effectiveRange: nil) == nil)
        #expect(normalTextColor.isEqual(UIColor.secondaryLabel))
    }

    @Test func pinnedPostTitleShowsPinSymbolBeforeTitle() throws {
        let post = PostSummary(
            id: "1033",
            title: "[小白入门科普] 服务器行业黑话大全",
            url: URL(string: "https://www.nodeseek.com/post-1033")!,
            authorName: "斯巴达",
            nodeName: "日常",
            replyCount: 2403,
            viewCount: 169842,
            lastActivityText: "7h 32min ago",
            isPinned: true
        )

        let titleText = PostSummaryText.titleAttributedText(for: post)
        let firstAttachment = titleText.attribute(
            NSAttributedString.Key.attachment,
            at: 0,
            effectiveRange: nil
        ) as? NSTextAttachment

        #expect(firstAttachment?.image != nil)
        #expect(titleText.string.dropFirst().hasPrefix(" "))
        #expect(titleText.string.contains(post.title))
    }

    @Test func lockedPostTitleShowsRequiredReadingLevelAfterLockSymbol() throws {
        let post = PostSummary(
            id: "754777",
            title: "溢价750收，改邮搬瓦工MEGABOX PRO，95段IP",
            url: URL(string: "https://www.nodeseek.com/post-754777-1")!,
            authorName: "Jams",
            nodeName: "交易",
            replyCount: 16,
            viewCount: 257,
            lastActivityText: "3s ago",
            isLocked: true,
            requiredReadingLevel: 3
        )

        let titleText = PostSummaryText.titleAttributedText(for: post)
        let attachmentRange = (titleText.string as NSString).range(of: "\u{FFFC}", options: .backwards)
        try #require(attachmentRange.location != NSNotFound)
        let lockAttachment = titleText.attribute(
            NSAttributedString.Key.attachment,
            at: attachmentRange.location,
            effectiveRange: nil
        ) as? NSTextAttachment

        #expect(lockAttachment?.image != nil)
        #expect(titleText.string.hasSuffix(" 3"))
    }

    @Test func listSymbolAttachmentsUseRasterizedBitmaps() {
        // 附件必须是位图。矢量系统符号并发绘制时会闪退。
        let post = PostSummary(
            id: "9",
            title: "栅格化符号",
            url: URL(string: "https://www.nodeseek.com/post-9")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 4,
            viewCount: 34,
            lastActivityText: "just now",
            isPinned: true,
            isLocked: true,
            requiredReadingLevel: 3
        )

        let images = attachmentImages(
            in: PostSummaryText.titleAttributedText(for: post)
        ) + attachmentImages(
            in: PostSummaryText.metadataAttributedText(for: post)
        )

        #expect(images.count == 4)
        for image in images {
            #expect(image.cgImage != nil)
            #expect(image.isSymbolImage == false)
        }
    }

    @Test func listSymbolRasterizationIsSafeUnderConcurrentAccess() {
        // 模拟列表分页时多线程同时构建 cell，栅格化必须可并发复用缓存。
        let post = PostSummary(
            id: "10",
            title: "并发栅格化",
            url: URL(string: "https://www.nodeseek.com/post-10")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 8,
            viewCount: 88,
            lastActivityText: "just now",
            isPinned: true,
            isLocked: true
        )

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            let titleImages = attachmentImages(in: PostSummaryText.titleAttributedText(for: post))
            let metadataImages = attachmentImages(in: PostSummaryText.metadataAttributedText(for: post))
            #expect(titleImages.count == 2)
            #expect(metadataImages.count == 2)
            for image in titleImages + metadataImages {
                #expect(image.cgImage != nil)
                #expect(image.isSymbolImage == false)
            }
        }
    }

    @Test func cellRefreshAppearanceRebuildsAttributedText() {
        let post = PostSummary(
            id: "5",
            title: "主题切换测试",
            url: URL(string: "https://www.nodeseek.com/post-5")!,
            authorName: "mist",
            nodeName: "NodeSeek",
            replyCount: 8,
            viewCount: 88,
            lastActivityText: "just now",
            isPinned: true,
            isLocked: true
        )
        let cell = PostSummaryCell(style: .default, reuseIdentifier: PostSummaryCell.reuseIdentifier)
        cell.configure(with: PostListItem(post: post, isVisited: false))

        let initialTitle = cell.debugTitleAttributedText
        let initialMetadata = cell.debugMetadataAttributedText

        cell.applyCurrentTheme()

        #expect(cell.debugTitleAttributedText !== initialTitle)
        #expect(cell.debugMetadataAttributedText !== initialMetadata)
    }
}

private func attachmentImages(in text: NSAttributedString) -> [UIImage] {
    var images: [UIImage] = []
    text.enumerateAttribute(
        .attachment,
        in: NSRange(location: 0, length: text.length)
    ) { value, _, _ in
        guard let attachment = value as? NSTextAttachment, let image = attachment.image else {
            return
        }
        images.append(image)
    }
    return images
}
