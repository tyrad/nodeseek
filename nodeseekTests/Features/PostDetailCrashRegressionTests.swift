import ImageIO
import Kingfisher
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import nodeseek

@MainActor
private func detailWithFloors(_ floors: [Int], stickerFloor: Int? = nil) -> PostDetail {
    let comments = floors.map { floor in
        Comment(id: "c\(floor)", anchorID: "\(floor)", authorName: "作者", avatarURL: nil,
                floorText: "#\(floor)", createdAtText: nil,
                contentHTML: "<p>回复</p>", markdown: floor == stickerFloor ? "回复 :yct015:" : nil,
                hasVisibleMarkdown: floor == stickerFloor)
    }
    return PostDetail(id: "717963", title: "详情", authorName: "作者", avatarURL: nil,
                      metadataText: nil, contentHTML: "<p>正文</p>", comments: comments, page: 1, pagination: nil)
}

@MainActor
private func hostDetailPage() throws -> (UIWindow, PostDetailViewController) {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let page = PostDetailViewController(presenter: SpyPostDetailPresenter())
    window.rootViewController = page
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    return (window, page)
}

@MainActor
private func waitForDetailState(sourceLocation: SourceLocation = #_sourceLocation, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
        if ready() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    try #require(ready(), "等待详情页状态超时", sourceLocation: sourceLocation)
}

@MainActor
@Suite(.serialized)
struct DetailPreviewRevealRegressionTests {
    enum ListChange: CaseIterable {
        case shrink, expandOnTap, expandDuringDismissal
    }

    @Test(arguments: ListChange.allCases)
    func revealFindsTheSameFloorWhenCommentsChangeDuringDismissal(_ change: ListChange) async throws {
        let (window, page) = try hostDetailPage()
        defer { window.isHidden = true; window.rootViewController = nil }
        let original = detailWithFloors(Array(1...32))
        let updated = detailWithFloors(Array(25...32))
        page.render(detail: original)
        window.layoutIfNeeded()
        let anchor = try #require(URL(string: "https://www.nodeseek.com/post-717963-1#32"))
        page.handleContentLinkTap(anchor)
        let preview = try #require(page.presentedViewController as? LoadedCommentPreviewViewController)
        try await waitForDetailState { preview.view.window != nil && !preview.isBeingPresented }
        let reveal = try #require(preview.view.subviews.compactMap { $0 as? UIStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? UIButton }
            .first { $0.configuration?.title == DetailListStrings.text("preview-show-floor") })
        if change != .shrink {
            page.render(detail: detailWithFloors([1, 2, 32]))
            window.layoutIfNeeded()
        }
        reveal.sendActions(for: .touchUpInside)
        if change == .expandDuringDismissal {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        page.render(detail: updated)
        let list = page.collectionList.view
        try await waitForDetailState {
            page.presentedViewController == nil && list.visibleCells.contains {
                ($0 as? DetailFloorListCell)?.request?.id == "1-reply-c32-0"
            }
        }
    }
}

@MainActor
struct DetailShrinkingListRegressionTests {
    @Test func shorterPageReplacesCommentsDuringScroll() async throws {
        let (window, page) = try hostDetailPage()
        defer { window.isHidden = true; window.rootViewController = nil }
        let list = page.collectionList.view
        let original = detailWithFloors(Array(1...32))
        let shorter = detailWithFloors(Array(12...15))

        // 等列表开始移动再缩短，覆盖旧系统在批量更新时请求已移除楼层的情况（Crashlytics 58da9077）。
        for _ in 0..<10 {
            page.render(detail: original)
            window.layoutIfNeeded()
            list.scrollToItem(at: IndexPath(item: 0, section: 0), at: .top, animated: false)
            let start = list.contentOffset.y
            list.scrollToItem(at: IndexPath(item: 32, section: 0), at: .top, animated: true)
            try await waitForDetailState { list.contentOffset.y > start }
            page.render(detail: shorter)
            window.layoutIfNeeded()
            #expect(list.numberOfItems(inSection: 0) == 6)
        }

        page.scrollToCurrentPageAnchor("15")
        try await waitForDetailState {
            list.visibleCells.contains { ($0 as? DetailFloorListCell)?.request?.id == "1-reply-c15-0" }
        }
    }
}

@MainActor
struct DetailCachedStickerRegressionTests {
    @Test func revisitingFloorWithCachedGIFShowsItsMeasuredSize() async throws {
        let (window, page) = try hostDetailPage()
        defer { window.isHidden = true; window.rootViewController = nil }
        let source = try #require(NodeSeekStickerLibrary.urlsByToken["yct015"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let list = page.collectionList
        list.renderer.mediaURLs[source] = url
        let original = detailWithFloors(Array(1...32), stickerFloor: 12)
        page.render(detail: original)
        func sticker() -> DetailInlineImageView? {
            let floor = list.view.visibleCells.compactMap { $0 as? DetailFloorListCell }
                .first { $0.request?.id == "1-reply-c12-0" }
            func findImage(in view: UIView) -> DetailInlineImageView? {
                if let image = view as? DetailInlineImageView { return image }
                return view.subviews.lazy.compactMap { findImage(in: $0) }.first
            }
            return floor.flatMap { findImage(in: $0.body) }
        }
        page.scrollToCurrentPageAnchor("12")
        try await waitForDetailState { sticker() != nil }
        try await waitForDetailState {
            list.view.superview?.subviews.contains { $0.accessibilityIdentifier == "post-detail-reveal-cover" } == false
        }
        let placeholder = try #require(sticker()).frame.size
        #expect(placeholder.width == placeholder.height)
        page.scrollToCurrentPageAnchor("32")
        try await waitForDetailState { sticker() == nil }

        // 首次排版只知道方形占位。返回楼层前，图片已解码并进入 Kingfisher 内存缓存。
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let squareControl = ProcessInfo.processInfo.environment["NODESEEK_SQUARE_GIF"] == "1"
        let imageSize = CGSize(width: squareControl ? 20 : 40, height: 20)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for color in [UIColor.red, .blue] {
            let image = UIGraphicsImageRenderer(size: imageSize, format: format).image {
                color.setFill()
                $0.fill(CGRect(origin: .zero, size: imageSize))
            }
            CGImageDestinationAddImage(destination, try #require(image.cgImage), nil)
        }
        try #require(CGImageDestinationFinalize(destination))
        _ = try await KingfisherManager.shared.retrieveImage(with: url, options: [.cacheMemoryOnly])
        try #require(ImageCache.default.retrieveImageInMemoryCache(forKey: url.cacheKey) != nil)
        if let runID = ProcessInfo.processInfo.environment["NODESEEK_STICKER_REPLAY"] {
            // 由模拟器手势脚本驱动，让 UIKit 在滚动中自行预取离屏单元格。
            page.scrollToCurrentPageAnchor("18")
            let ready = FileManager.default.temporaryDirectory.appendingPathComponent("sticker-replay-" + runID)
            try String(ProcessInfo.processInfo.processIdentifier).write(to: ready, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: ready) }
            for _ in 0..<1500 {
                if sticker()?.image != nil { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        } else {
            page.scrollToCurrentPageAnchor("12")
        }
        try await waitForDetailState { sticker()?.image != nil }
        let displayed = try #require(sticker())
        #expect(displayed.image?.size == imageSize)
        let expected = CGSize(width: squareControl ? 65 : 130, height: 65)
        for _ in 0..<200 where sticker()?.frame.size != expected {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(StickerAspectRatioCache.shared.cachedSourceSize(for: url) == CGSize(width: squareControl ? 1 : 2, height: 1))
        #expect(sticker()?.frame.size == expected)
    }
}

/// 点开带楼层的通知后马上切走，帖子在后台加载完成。此时列表布局仍停在骨架屏的 5 行，
/// 立即跳楼层会越界闪退（Crashlytics da3b8663 / 71e7e616）；应等回到前台再跳。
@MainActor
@Suite(.serialized)
struct DetailBackgroundAnchorRegressionTests {
    @Test func anchorLoadedInBackgroundWaitsForForeground() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let page = PostDetailViewController(presenter: SpyPostDetailPresenter(), initialAnchorID: "20")
        window.rootViewController = UINavigationController(rootViewController: page)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        let list = page.collectionList
        try #require(list.view.numberOfItems(inSection: 0) == 5)
        var inBackground = true
        list.isAppInBackground = { inBackground }
        let top = list.view.contentOffset.y

        page.render(detail: detailWithFloors(Array(1...32)))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(list.view.contentOffset.y == top, "后台期间不应滚动列表")

        inBackground = false
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await waitForDetailState {
            list.view.visibleCells.contains { ($0 as? DetailFloorListCell)?.request?.id == "1-reply-c20-0" }
        }
    }
}
