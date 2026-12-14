import Testing
import UIKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct DetailCommentReferenceTests {
    private func comment(_ floor: Int, pinned: Bool = false, hot: Bool = false, id: String? = nil) -> nodeseek.Comment {
        Comment(id: id ?? "c\(floor)", anchorID: "\(floor)", authorName: "作者", avatarURL: nil,
                floorText: "#\(floor)", createdAtText: nil, contentHTML: "<p>回复</p>",
                isPinnedCopy: pinned, isHot: hot)
    }

    private func detail(_ comments: [nodeseek.Comment]) -> PostDetail {
        PostDetail(id: "717963", title: "详情", authorName: "作者", avatarURL: nil,
                   metadataText: nil, contentHTML: "<p>正文</p>", comments: comments, page: 1, pagination: nil)
    }

    private func host(_ page: PostDetailViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func revealButton(in preview: LoadedCommentPreviewViewController) -> UIButton? {
        preview.view.subviews.compactMap { $0 as? UIStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? UIButton }
            .first { $0.configuration?.title == DetailListStrings.text("preview-show-floor") }
    }

    @Test(arguments: ["https://www.nodeseek.com/post-717963-3#25", "https://www.nodeseek.com/post-717963-4#32",
                      "#25", "#32"], [true, false])
    func copyAloneOnlyOffersPreview(_ link: String, visible: Bool) throws {
        let page = PostDetailViewController(presenter: SpyPostDetailPresenter())
        let window = try host(page)
        defer { window.isHidden = true; window.rootViewController = nil }
        page.render(detail: detail([comment(25, hot: true), comment(32, pinned: true), comment(1)]))
        page.testVisibleAnchorIDs = visible ? ["25", "32"] : []
        page.handleContentLinkTap(try #require(URL(string: link)))
        #expect(page.testHighlightedAnchorID == nil)
        let preview = try #require(page.presentedViewController as? LoadedCommentPreviewViewController)
        #expect(revealButton(in: preview) == nil)
    }

    @Test func previewFromDeepLinkKeepsOnlyFullPostActionForCopy() throws {
        let page = PostDetailViewController(presenter: SpyPostDetailPresenter(), initialAnchorID: "1")
        let window = try host(page)
        defer { window.isHidden = true; window.rootViewController = nil }
        page.render(detail: detail([comment(25, hot: true), comment(1)]))
        page.handleContentLinkTap(try #require(URL(string: "#25")))
        let preview = try #require(page.presentedViewController as? LoadedCommentPreviewViewController)
        let footer = try #require(preview.view.subviews.compactMap { $0 as? UIStackView }.first)
        let actions = footer.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title }
        #expect(actions == [DetailListStrings.text("entry-open-full-post")])
    }

    enum Change: CaseIterable {
        case hotOnly, pinnedOnly, differentReply, removed, moved
    }

    @Test(arguments: Change.allCases)
    func revealRechecksTheOriginalAfterDismissal(_ change: Change) async throws {
        let page = PostDetailViewController(presenter: SpyPostDetailPresenter())
        let window = try host(page)
        defer { window.isHidden = true; window.rootViewController = nil }
        let original = comment(8)
        let copy = comment(8, hot: true)
        page.render(detail: detail([copy, comment(1), original]))
        page.testVisibleAnchorIDs = []
        page.handleContentLinkTap(try #require(URL(string: "#8")))
        let preview = try #require(page.presentedViewController as? LoadedCommentPreviewViewController)
        for _ in 0..<200 where preview.view.window == nil || preview.isBeingPresented {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(preview.view.window != nil && !preview.isBeingPresented)
        let reveal = try #require(revealButton(in: preview))
        reveal.sendActions(for: .touchUpInside)

        let updated: [nodeseek.Comment]
        switch change {
        case .hotOnly: updated = [copy]
        case .pinnedOnly: updated = [comment(8, pinned: true)]
        case .differentReply: updated = [comment(8, id: "replacement")]
        case .removed: updated = [comment(1)]
        case .moved: updated = [copy, original]
        }
        page.render(detail: detail(updated))
        for _ in 0..<200 where page.presentedViewController != nil || preview.isBeingDismissed {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(page.presentedViewController == nil && !preview.isBeingDismissed)
        #expect(page.testHighlightedAnchorID == (change == .moved ? "8" : nil))
    }
}
