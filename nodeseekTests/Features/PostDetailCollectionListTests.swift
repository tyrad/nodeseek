import Testing
import UIKit
@testable import nodeseek

@MainActor
struct PostDetailCollectionListTests {
    private func makePageDetail(page: Int) -> PostDetail {
        PostDetail(
            id: "717963",
            title: "详情标题",
            authorName: "ipv4",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(
                    id: "c\(page)",
                    authorName: "a",
                    avatarURL: nil,
                    floorText: "#\(page * 10)",
                    createdAtText: nil,
                    contentHTML: "<p>第 \(page) 页</p>"
                )
            ],
            page: page,
            pagination: PostDetailPagination(
                currentPage: page,
                items: (1...5).map { PostDetailPageItem(page: $0, url: nil, isCurrent: $0 == page) },
                previousPage: page > 1 ? page - 1 : nil,
                nextPage: page < 5 ? page + 1 : nil
            )
        )
    }

    @Test func rowLookupPrefersKeyOverStaleIndexPathAfterPageJump() {
        let presenter = SpyPostDetailPresenter()
        let viewController = PostDetailViewController(presenter: presenter, currentPage: 1)
        viewController.loadViewIfNeeded()
        viewController.render(detail: makePageDetail(page: 1))

        // 第 1 页：header、replyPagination（下标 1）、comment。
        let list = viewController.collectionList
        let initialPaginationIndex = list.rows.firstIndex {
            if case .replyPagination = $0 { return true }
            return false
        }
        #expect(initialPaginationIndex == 1)

        // 跳到第 5 页后插入 entryHint：header、entryHint（下标 1）、replyPagination（下标 2）、comment。
        viewController.jumpToCommentPage(5)
        viewController.render(detail: makePageDetail(page: 5))

        let entryIndex = list.rows.firstIndex {
            if case .entryHint = $0 { return true }
            return false
        }
        let paginationIndex = list.rows.firstIndex {
            if case .replyPagination = $0 { return true }
            return false
        }
        #expect(entryIndex == 1)
        #expect(paginationIndex == 2)

        // 模拟 iOS 16 reconfigureItems 携带旧位置 1 或越界位置回调 cellProvider，必须按 key 返回 .replyPagination。
        let resolvedAtStaleIndex = list.row(forKey: "reply-pages", at: 1)
        if case .replyPagination = resolvedAtStaleIndex {
            #expect(true)
        } else {
            Issue.record("Expected .replyPagination for key reply-pages at stale index 1, got \(String(describing: resolvedAtStaleIndex))")
        }

        let resolvedOutOfBounds = list.row(forKey: "reply-pages", at: 99)
        if case .replyPagination = resolvedOutOfBounds {
            #expect(true)
        } else {
            Issue.record("Expected .replyPagination for key reply-pages at out-of-bounds index, got \(String(describing: resolvedOutOfBounds))")
        }

        // 越界滚动应安全忽略，不触发 NSRangeException。
        list.scroll(to: 99, position: .top)
    }
    /// 挂到窗口里走真实的 diffable 刷新：跳页插入 entryHint 后，系统重配 reply-pages 时
    /// iOS 17 及更早会带旧位置回调 cellProvider，按位置取行会出列错误类型的单元格并抛异常。
    @Test func pageJumpReconfiguresPaginationCellInWindowWithoutCrash() throws {
        let presenter = SpyPostDetailPresenter()
        let viewController = PostDetailViewController(presenter: presenter, currentPage: 1)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 932)
        window.rootViewController = viewController
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        viewController.render(detail: makePageDetail(page: 1))
        window.layoutIfNeeded()
        let list = viewController.collectionList
        // 分页栏必须已显示，系统重配时才会对它取单元格。
        list.scroll(to: 1, position: .top)
        window.layoutIfNeeded()
        #expect(list.view.cellForItem(at: IndexPath(item: 1, section: 0)) is DetailReplyPaginationCell)

        viewController.jumpToCommentPage(5)
        window.layoutIfNeeded()
        viewController.render(detail: makePageDetail(page: 5))
        window.layoutIfNeeded()

        let paginationPath = try #require(list.rows.firstIndex {
            if case .replyPagination = $0 { return true }
            return false
        })
        let cell = list.view.cellForItem(at: IndexPath(item: paginationPath, section: 0))
        #expect(cell is DetailReplyPaginationCell)
    }
}
