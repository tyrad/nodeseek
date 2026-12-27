//
//  PostDetailPresenterTests.swift
//  nodeseekTests
//

import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
struct PostDetailPresenterTests {
    @Test func missingSavedPageFallsBackToFirstPageOnce() {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(
            interactor: interactor, router: SpyPostDetailRouter(), initialPage: 9, fallsBackToFirstPage: true
        )
        presenter.viewDidLoad()
        presenter.didRequireLogin(message: "需要登录")
        #expect(interactor.loadedPages == [9, 1])

        // 第 1 页也要登录：停下来提示，登录后刷新仍去第 9 页。
        presenter.didRequireLogin(message: "需要登录")
        #expect(interactor.loadedPages == [9, 1])
        presenter.refreshInitialPage()
        #expect(interactor.loadedPages == [9, 1, 9])
    }

    @Test func restrictedSavedPageFallsBackAndForgetsMissingPageAfterSuccess() {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(
            interactor: interactor, router: SpyPostDetailRouter(), initialPage: 9, fallsBackToFirstPage: true
        )
        func detail(page: Int, restricted: Bool) -> PostDetail {
            PostDetail(
                id: "1", title: "测试帖子", authorName: "楼主", avatarURL: nil, metadataText: nil,
                contentHTML: "<p>正文</p>", isRestricted: restricted, comments: [], page: page
            )
        }
        presenter.viewDidLoad()
        // 已登录时，不存在的页会解析成受限提示页。
        presenter.didLoadPostDetail(PostDetailResponse(detail: detail(page: 9, restricted: true)))
        #expect(interactor.loadedPages == [9, 1])

        presenter.didLoadPostDetail(PostDetailResponse(detail: detail(page: 1, restricted: false)))
        // 读到内容后再要求登录，刷新仍是第 1 页，不回到不存在的第 9 页。
        presenter.didRequireLogin(message: "需要登录")
        presenter.refreshInitialPage()
        #expect(interactor.loadedPages == [9, 1, 1])
    }

    @Test func missingPageDoesNotFallBackFromOtherEntries() {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 9)
        presenter.viewDidLoad()
        presenter.didRequireLogin(message: "需要登录")
        #expect(interactor.loadedPages == [9])
    }

    @Test func loginCloseReloadsPostDetail() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 3)

        presenter.didTapLogin()

        #expect(router.navigateToLoginCount == 1)
        #expect(interactor.loadedPages.isEmpty)

        router.capturedOnClose?()

        #expect(interactor.loadedPages == [3])
    }

    @Test func refreshInitialPageReloadsInitialPageAfterPaginationAdvanced() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))
        presenter.didApproachCommentEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2
        )))

        presenter.refreshInitialPage()

        #expect(interactor.loadedPages == [2, 1])
        #expect(view.loadingCount == 1)
    }

    @Test func selectingCommentPageReloadsFromThatPageAndRefreshKeepsIt() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 1, commentID: "1")))

        presenter.didSelectCommentPage(5)
        #expect(interactor.loadedPages == [5])
        #expect(view.loadingCount == 1)

        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 5, commentID: "41")))
        #expect(view.renderedDetails.last?.page == 5)
        #expect(view.appendedCommentPageDetails.isEmpty)

        // 跳页后右上角刷新留在跳到的页，不回到进入时的第 1 页。
        presenter.refreshInitialPage()
        #expect(interactor.loadedPages == [5, 5])
    }

    @Test func selectingCommentPageDropsStaleAppendResult() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 1, commentID: "1")))
        presenter.didApproachCommentEnd()
        #expect(interactor.loadedPages == [2])

        presenter.didSelectCommentPage(5)
        // 跳页前发出的第 2 页请求晚到，不能覆盖跳页结果。
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 2, commentID: "11")))
        #expect(view.renderedDetails.count == 1)
        #expect(view.appendedCommentPageDetails.isEmpty)

        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 5, commentID: "41")))
        #expect(view.renderedDetails.map(\.page) == [1, 5])
    }

    /// 跳页请求失败或被取消后，已显示的页面要能继续续页、再次跳页和刷新原页。
    @Test(arguments: [false, true])
    func failedPageJumpKeepsPreviousPagination(cancelled: Bool) {
        let interactor = SpyPostDetailInteractor()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 1, commentID: "1")))

        presenter.didSelectCommentPage(5)
        if cancelled {
            presenter.didCancelLoadPostDetail()
        } else {
            presenter.didFailLoadPostDetail(error: "网络错误")
        }

        #expect(presenter.didApproachCommentEnd())
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 2, commentID: "11")))
        #expect(view.appendedCommentPageDetails.map(\.page) == [2])
        // 右上角刷新回到跳页前所在的第 1 页。
        presenter.refreshInitialPage()
        #expect(interactor.loadedPages == [5, 2, 1])
    }

    @Test func selectingCommentPageIsIgnoredBeforeFirstLoad() {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 1)

        presenter.didSelectCommentPage(3)

        #expect(interactor.loadedPages.isEmpty)
    }

    @Test func replyOnLoadedLastPageMarksLastPageLoaded() {
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: SpyPostDetailInteractor(), router: SpyPostDetailRouter(), initialPage: 5)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 5, commentID: "41")))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: nil))

        #expect(view.replyPublishedToasts.map(\.lastPageLoaded) == [true])
        #expect(view.toastMessage == "评论已发布")
    }

    @Test func replyOnEarlierPageShowsLastPageActionToast() {
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: SpyPostDetailInteractor(), router: SpyPostDetailRouter(), initialPage: 2)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 2, commentID: "11")))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        #expect(view.replyPublishedToasts.map(\.lastPageLoaded) == [false])
    }

    @Test func jumpToLastPageLoadsLastPageAndRendersIt() {
        let interactor = SpyPostDetailInteractor()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 2)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 2, commentID: "11")))

        presenter.didTapJumpToLastCommentPage()
        #expect(interactor.loadedPages == [5])

        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 5, commentID: "41")))
        #expect(view.renderedDetails.map(\.page) == [2, 5])
        presenter.refreshInitialPage()
        #expect(interactor.loadedPages == [5, 5])
    }

    /// 前往末页只请求一次：新评论让末页多出一页时停在旧末页，由列表续页。
    @Test func jumpToLastPageDoesNotChaseNewlyAddedPage() {
        let interactor = SpyPostDetailInteractor()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 1, commentID: "1")))

        presenter.didTapJumpToLastCommentPage()
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 5, commentID: "41", lastPage: 6)))

        #expect(interactor.loadedPages == [5])
        #expect(view.renderedDetails.map(\.page) == [1, 5])
    }

    private func makePagedDetail(page: Int, commentID: String, lastPage: Int = 5) -> PostDetail {
        PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: commentID, authorName: "a", avatarURL: nil, floorText: "#\(commentID)", createdAtText: nil, contentHTML: "<p>评论</p>")
            ],
            page: page,
            pagination: PostDetailPagination(
                currentPage: page,
                items: (1...lastPage).map { PostDetailPageItem(page: $0, url: nil, isCurrent: $0 == page) },
                previousPage: page > 1 ? page - 1 : nil,
                nextPage: page < lastPage ? page + 1 : nil
            )
        )
    }

    @Test func editPostLoadFailureUsesFailureToast() async throws {
        let view = SpyPostDetailView()
        let editor = StubDiscussionEditor()
        editor.loadError = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "读取原文失败"])
        let presenter = PostDetailPresenter(interactor: SpyPostDetailInteractor(), router: SpyPostDetailRouter(), initialPage: 1, discussionEditor: editor)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makeEditableDetail(isOwnPost: true)))

        presenter.didTapEditPost()
        for _ in 0..<200 where view.failureToastMessages.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(view.failureToastMessages == ["读取原文失败"])
        #expect(view.toastMessage != "读取原文失败")
    }

    @Test func editOwnPostLoadsOriginalThenRefreshesAfterSaving() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let editor = StubDiscussionEditor()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1, discussionEditor: editor)
        presenter.setView(view)

        // 不是本人的帖子不会读原文。
        presenter.didLoadPostDetail(PostDetailResponse(detail: makeEditableDetail(isOwnPost: false)))
        presenter.didTapEditPost()
        #expect(editor.loadedPostIDs.isEmpty)

        presenter.didLoadPostDetail(PostDetailResponse(detail: makeEditableDetail(isOwnPost: true)))
        presenter.didTapEditPost()
        for _ in 0..<200 where router.presentedEditables.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(editor.loadedPostIDs == [706958])
        #expect(router.presentedEditables.map(\.postID) == [706958])

        router.capturedOnSaved?()
        #expect(interactor.loadedPages.last == 1)
        #expect(view.toastMessage == "已保存修改")
    }

    @Test func editOwnCommentLoadsItsPageThenRefreshesThatPage() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let editor = StubDiscussionEditor()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2, discussionEditor: editor)
        presenter.setView(view)
        let mine = Comment(id: "13684926", anchorID: "12", authorName: "mist", avatarURL: nil, floorText: "#12", createdAtText: nil, contentHTML: "<p>原评论</p>", isOwnComment: true)
        let others = Comment(id: "13684999", anchorID: "13", authorName: "b", avatarURL: nil, floorText: "#13", createdAtText: nil, contentHTML: "<p>路过</p>")
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [mine, others],
            page: 2
        )))

        presenter.didTapEditComment(others)
        presenter.didTapEditComment(mine)
        for _ in 0..<200 where router.presentedEditableComments.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(editor.loadedComments.map(\.commentID) == [13684926])
        #expect(editor.loadedComments.map(\.page) == [2])

        let loadedBefore = interactor.loadedPages.count
        router.capturedOnSaved?()
        #expect(view.toastMessage == "已保存修改")
        for _ in 0..<200 where interactor.loadedPages.count == loadedBefore {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(interactor.loadedPages.last == 2)
    }

    @Test func loadingDetailMarksPostAsVisited() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let visitedStore = SpyVisitedPostStore()
        let presenter = PostDetailPresenter(
            interactor: interactor,
            router: router,
            initialPage: 2,
            visitedStore: visitedStore
        )
        let detail = PostDetail(
            id: "706958",
            title: "详情标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: true
        )

        presenter.didLoadPostDetail(PostDetailResponse(detail: detail))

        #expect(visitedStore.markedPosts.map(\.id) == ["706958"])
        #expect(visitedStore.markedPosts.first?.title == "详情标题")
        #expect(visitedStore.markedPosts.first?.url.absoluteString == "https://www.nodeseek.com/post-706958-2")
    }

    @Test func approachingCommentEndLoadsNextPage() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))

        presenter.didApproachCommentEnd()

        #expect(interactor.loadedPages == [2])
        #expect(view.showLoadingMoreCommentsCount == 1)
    }

    @Test func approachingCommentEndWithoutNextPageDoesNotLoadMore() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: true
        )))

        presenter.didApproachCommentEnd()

        #expect(interactor.loadedPages.isEmpty)
    }

    @Test func approachingCommentEndWhileLoadingMoreDoesNotDuplicateRequest() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))

        presenter.didApproachCommentEnd()
        presenter.didApproachCommentEnd()

        #expect(interactor.loadedPages == [2])
    }

    @Test func failedCommentPageLoadCanRetry() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))

        presenter.didApproachCommentEnd()
        presenter.didFailLoadPostDetail(error: "网络错误")
        presenter.didApproachCommentEnd()

        #expect(interactor.loadedPages == [2, 2])
        #expect(view.hideLoadingMoreCommentsCount == 1)
    }

    @Test func loadedNextCommentPageAppendsInsteadOfReplacingDetail() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            authorBadgeTexts: ["临时禁言"],
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))

        presenter.didApproachCommentEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>第二页不应替换正文</p>",
            comments: [
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2,
            pagination: PostDetailPagination(
                currentPage: 2,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: false),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: true)
                ],
                previousPage: 1,
                nextPage: nil
            )
        )))

        #expect(view.renderedDetails.count == 1)
        #expect(view.appendedCommentPageDetails.map(\.page) == [2])
        #expect(view.hideLoadingMoreCommentsCount == 1)
        presenter.didAddFavorite(PostCollectionResponse(postCollectionCount: 1))
        #expect(view.updatedPostBodyDetails.last?.authorBadgeTexts == ["临时禁言"])
        #expect(view.updatedPostBodyDetails.last?.comments.count == 2)
    }

    @Test func refreshingAtCommentEndWithOnlyOneLoadedPageReloadsCurrentPage() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(currentPage: 1, items: [PostDetailPageItem(page: 1, url: nil, isCurrent: true)], previousPage: nil, nextPage: nil)
        )))

        presenter.didTapRefreshCommentsAtEnd()

        #expect(interactor.loadedPages == [1])
        #expect(view.showLoadingMoreCommentsCount == 1)

        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(currentPage: 1, items: [PostDetailPageItem(page: 1, url: nil, isCurrent: true)], previousPage: nil, nextPage: nil)
        )))

        #expect(view.refreshedCommentPageDetails.map(\.page) == [1])
        #expect(view.hideLoadingMoreCommentsCount == 1)
        #expect(view.toastMessage == "暂无新评论")
    }

    @Test func endRefreshAppendsNewlyDiscoveredPage() {
        let interactor = SpyPostDetailInteractor()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 1)
        presenter.setView(view)
        let refreshed = makePagedDetail(page: 1, commentID: "1")
        let initial = refreshed.replacingComments(refreshed.comments, page: 1, pagination: nil)
        presenter.didLoadPostDetail(PostDetailResponse(detail: initial))
        presenter.didTapRefreshCommentsAtEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: refreshed))

        #expect(interactor.loadedPages == [1, 2])
        #expect(view.toastMessage == nil)
        presenter.didLoadPostDetail(PostDetailResponse(detail: makePagedDetail(page: 2, commentID: "2")))
        #expect(view.appendedCommentPageDetails.map(\.page) == [2])
        #expect(interactor.loadedPages == [1, 2])
    }

    @Test func refreshingAtCommentEndWithShortLastPageReloadsCurrentPage() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))
        presenter.didApproachCommentEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>第二页</p>",
            comments: [
                Comment(id: "3", authorName: "c", avatarURL: nil, floorText: "#3", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2,
            pagination: PostDetailPagination(
                currentPage: 2,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: false),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: true)
                ],
                previousPage: 1,
                nextPage: nil
            )
        )))

        presenter.didTapRefreshCommentsAtEnd()

        #expect(interactor.loadedPages == [2, 2])
        #expect(view.showLoadingMoreCommentsCount == 2)
    }

    @Test func refreshingAtCommentEndWithFullLastPageRequestsNextPage() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))
        presenter.didApproachCommentEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>第二页</p>",
            comments: [
                Comment(id: "3", authorName: "c", avatarURL: nil, floorText: "#3", createdAtText: nil, contentHTML: "<p>第二页</p>"),
                Comment(id: "4", authorName: "d", avatarURL: nil, floorText: "#4", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2,
            pagination: PostDetailPagination(
                currentPage: 2,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: false),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: true)
                ],
                previousPage: 1,
                nextPage: nil
            )
        )))

        presenter.didTapRefreshCommentsAtEnd()

        #expect(interactor.loadedPages == [2, 3])
        #expect(view.showLoadingMoreCommentsCount == 2)
    }

    @Test func refreshingAtCommentEndProbeReturningCurrentPageRefreshesInPlace() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let view = SpyPostDetailView()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>第一页</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>第一页</p>")
            ],
            page: 1,
            pagination: PostDetailPagination(
                currentPage: 1,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: true),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: false)
                ],
                previousPage: nil,
                nextPage: 2
            )
        )))
        presenter.didApproachCommentEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>第二页</p>",
            comments: [
                Comment(id: "3", authorName: "c", avatarURL: nil, floorText: "#3", createdAtText: nil, contentHTML: "<p>第二页</p>"),
                Comment(id: "4", authorName: "d", avatarURL: nil, floorText: "#4", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2,
            pagination: PostDetailPagination(
                currentPage: 2,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: false),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: true)
                ],
                previousPage: 1,
                nextPage: nil
            )
        )))

        presenter.didTapRefreshCommentsAtEnd()
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>第二页更新</p>",
            comments: [
                Comment(id: "3", authorName: "c", avatarURL: nil, floorText: "#3", createdAtText: nil, contentHTML: "<p>第二页更新</p>"),
                Comment(id: "4", authorName: "d", avatarURL: nil, floorText: "#4", createdAtText: nil, contentHTML: "<p>第二页</p>")
            ],
            page: 2,
            pagination: PostDetailPagination(
                currentPage: 2,
                items: [
                    PostDetailPageItem(page: 1, url: nil, isCurrent: false),
                    PostDetailPageItem(page: 2, url: nil, isCurrent: true)
                ],
                previousPage: 1,
                nextPage: nil
            )
        )))

        #expect(interactor.loadedPages == [2, 3])
        #expect(view.renderedDetails.count == 1)
        #expect(view.refreshedCommentPageDetails.map(\.page) == [2])
        #expect(view.hideLoadingMoreCommentsCount == 2)
        #expect(view.toastMessage == "暂无新评论")
    }

    @Test func replySubmissionSuccessFinishesComposerAndReloadsCurrentPage() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: true
        )))

        presenter.didTapSendReply(content: "  测试回复  ")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        #expect(interactor.submittedReplyContent == "测试回复")
        #expect(view.replySubmittingStates == [true, false])
        #expect(view.finishReplySubmissionCount == 1)
        #expect(view.toastMessage == "已发布")
        #expect(interactor.loadedPages.isEmpty)

        try await waitForReplyRefresh(in: interactor, page: 2)

        #expect(interactor.loadedPages == [2])
        #expect(view.loadingCount == 0)
    }

    @Test func replySubmissionBeforeLastCommentPageDoesNotRefreshCurrentPage() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: false
        )))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        #expect(interactor.loadedPages.isEmpty)

        try await Task.sleep(nanoseconds: 350_000_000)

        #expect(interactor.loadedPages.isEmpty)
    }

    @Test func replySubmissionRefreshesLastPageWithPartialCommentUpdate() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>旧评论</p>")
            ],
            page: 2,
            isLastPage: true
        )))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        try await waitForReplyRefresh(in: interactor, page: 2)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [
                Comment(id: "1", authorName: "a", avatarURL: nil, floorText: "#1", createdAtText: nil, contentHTML: "<p>旧评论</p>"),
                Comment(id: "2", authorName: "b", avatarURL: nil, floorText: "#2", createdAtText: nil, contentHTML: "<p>新评论</p>")
            ],
            page: 2,
            isLastPage: true
        )))

        #expect(view.renderedDetails.count == 1)
        #expect(view.refreshedCommentPageDetails.map(\.page) == [2])
    }

    @Test func cancelledRefreshAfterReplySubmissionDoesNotShowError() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: true
        )))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        try await waitForReplyRefresh(in: interactor, page: 2)

        presenter.didCancelLoadPostDetail()

        #expect(view.errorMessage == nil)
        #expect(view.toastMessage == "已发布")
        #expect(interactor.loadedPages == [2])
        #expect(view.hideLoadingCount == 2)
    }

    @Test func cancelledNormalDetailLoadDoesNotShowError() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didApproachCommentEnd()
        presenter.didCancelLoadPostDetail()

        #expect(view.errorMessage == nil)
        #expect(interactor.loadedPages.isEmpty)
    }

    @Test func failedRefreshAfterReplySubmissionKeepsPublishedToast() async throws {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "706958",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [],
            page: 2,
            isLastPage: true
        )))

        presenter.didTapSendReply(content: "测试回复")
        presenter.didSubmitReply(PostDetailSubmitReplyResponse(message: "已发布"))

        try await waitForReplyRefresh(in: interactor, page: 2)

        presenter.didFailLoadPostDetail(error: "网络错误")

        #expect(view.errorMessage == nil)
        #expect(view.toastMessage == "已发布")
    }

    @Test func tappingFavoriteSubmitsCollectionForCurrentPost() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didTapFavorite()
        #expect(view.toastMessage == "正在处理")
        presenter.didAddFavorite(PostCollectionResponse(message: "已收藏"))

        #expect(interactor.favoriteSubmitCount == 1)
        #expect(view.favoriteSubmittingStates == [true, false])
        #expect(view.toastMessage == "已收藏")
    }

    @Test func duplicateFavoriteTapWhileSubmittingIsIgnored() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)

        presenter.didTapFavorite()
        presenter.didTapFavorite()

        #expect(interactor.favoriteSubmitCount == 1)
    }

    @Test func secondFavoriteTapAfterAddRemovesCollection() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didTapFavorite()
        presenter.didAddFavorite(PostCollectionResponse(message: "added"))
        presenter.didTapFavorite()
        presenter.didRemoveFavorite(PostCollectionResponse(message: "removed"))

        #expect(interactor.favoriteSubmitCount == 1)
        #expect(interactor.favoriteRemoveCount == 1)
        #expect(view.favoriteSubmittingStates == [true, false, true, false])
        #expect(view.toastMessage == "已取消收藏")
    }

    @Test func tappingFavoriteOnInitiallyCollectedPostRemovesCollection() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898",
            title: "已收藏帖子",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            isFavoriteCollected: true,
            comments: []
        )))
        presenter.didTapFavorite()

        #expect(interactor.favoriteSubmitCount == 0)
        #expect(interactor.favoriteRemoveCount == 1)
    }

    @Test func addingFavoriteUpdatesPostBodyFromResponse() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898",
            title: "未收藏帖子",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            favoriteCount: 1,
            isFavoriteCollected: false,
            comments: []
        )))
        presenter.didTapFavorite()
        presenter.didAddFavorite(PostCollectionResponse(message: "added", postCollectionCount: 2))

        #expect(view.updatedPostBodyDetails.last?.favoriteCount == 2)
        #expect(view.updatedPostBodyDetails.last?.isFavoriteCollected == true)
        #expect(view.favoriteSubmittingStates == [true, false])
        #expect(view.toastMessage == "已收藏")
    }

    @Test func removingFavoriteUpdatesPostBodyFromResponseWithoutReloadingPage() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898",
            title: "已收藏帖子",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            favoriteCount: 2,
            isFavoriteCollected: true,
            comments: [],
            page: 3
        )))
        presenter.didTapFavorite()
        presenter.didRemoveFavorite(PostCollectionResponse(message: "removed", postCollectionCount: 1))

        #expect(interactor.loadedPages == [])
        #expect(view.favoriteSubmittingStates == [true, false])
        #expect(view.updatedPostBodyDetails.last?.favoriteCount == 1)
        #expect(view.updatedPostBodyDetails.last?.isFavoriteCollected == false)
        #expect(view.toastMessage == "已取消收藏")
    }

    @Test func favoriteSuccessSkipsPostBodyUpdateWhenStateAndCountAreUnchanged() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898",
            title: "已收藏帖子",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            favoriteCount: 2,
            isFavoriteCollected: true,
            comments: []
        )))
        presenter.didAddFavorite(PostCollectionResponse(postCollectionCount: 2))

        #expect(view.updatedPostBodyDetails.isEmpty)
        #expect(view.favoriteSubmittingStates == [false])
        #expect(view.toastMessage == "已收藏")
    }

    @Test func favoriteFailureCanRetry() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didTapFavorite()
        presenter.didFailAddFavorite(error: "请先登录")
        presenter.didTapFavorite()

        #expect(interactor.favoriteSubmitCount == 2)
        #expect(view.favoriteSubmittingStates == [true, false, true])
        #expect(view.errorMessage == "请先登录")
    }

    @Test func optimisticFavoriteRevertsWhenAddFails() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)

        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898",
            title: "未收藏帖子",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            favoriteCount: 2,
            isFavoriteCollected: false,
            comments: []
        )))
        presenter.didTapFavorite()
        presenter.didFailAddFavorite(error: "网络错误")

        #expect(view.updatedPostBodyDetails.map(\.favoriteCount) == [3, 2])
        #expect(view.updatedPostBodyDetails.map(\.isFavoriteCollected) == [true, false])
        #expect(view.favoriteSubmittingStates == [true, false])
        #expect(view.errorMessage == "网络错误")
    }

    @Test(arguments: [false, true], [false, true])
    func favoriteFailureKeepsLikeConfirmedWhileRequestWasPending(initiallyCollected: Bool, refreshing: Bool) {
        let presenter = PostDetailPresenter(interactor: SpyPostDetailInteractor(), router: SpyPostDetailRouter())
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "711898", title: "标题", authorName: "mist", avatarURL: nil, metadataText: nil,
            contentHTML: "正文", likeCount: 10, favoriteCount: 5, isFavoriteCollected: initiallyCollected, comments: []
        )))

        presenter.didTapFavorite()
        presenter.didTapPostLike()
        presenter.didAddPostLike(PostUpvoteResponse(message: "added", current: 11))
        if refreshing { presenter.refreshInitialPage() }
        if initiallyCollected {
            presenter.didFailRemoveFavorite(error: "网络错误")
        } else {
            presenter.didFailAddFavorite(error: "网络错误")
        }

        if refreshing { presenter.didFailLoadPostDetail(error: "刷新失败") }
        let updated = view.updatedPostBodyDetails.last
        #expect(updated?.favoriteCount == 5)
        #expect(updated?.isFavoriteCollected == initiallyCollected)
        #expect(updated?.likeCount == 11)
        #expect(updated?.isLikeClicked == true)
    }

    @Test func tappingPostLikeSubmitsUpvoteAndUpdatesPostBody() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            likeCount: 0,
            comments: []
        )))

        presenter.didTapPostLike()
        presenter.didAddPostLike(PostUpvoteResponse(message: "added", current: 1))

        #expect(interactor.postLikeSubmitCount == 1)
        #expect(view.updatedPostBodyDetails.last?.likeCount == 1)
        #expect(view.updatedPostBodyDetails.last?.isLikeClicked == true)
        #expect(view.toastMessage == "已点赞")
    }

    @Test func tappingAlreadyLikedPostOnlyShowsToast() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            likeCount: 1,
            isLikeClicked: true,
            comments: []
        )))

        presenter.didTapPostLike()

        #expect(interactor.postLikeSubmitCount == 0)
        #expect(view.toastMessage == "该帖子已点赞")
        // 重复操作只是提醒，不算失败
        #expect(view.failureToastMessages.isEmpty)
    }

    @Test func tappingCommentLikeSubmitsUpvoteAndShowsToastOnSuccess() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        let comment = Comment(
            id: "9835758",
            authorName: "mist",
            avatarURL: nil,
            floorText: "#1",
            createdAtText: "刚刚",
            contentHTML: "<p>内容</p>",
            likeCount: 0
        )
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [comment]
        )))

        presenter.didTapCommentLike(comment)
        presenter.didAddCommentLike(commentID: "9835758", response: CommentUpvoteResponse(message: "added", current: 1))

        #expect(interactor.submittedCommentLikeIDs == ["9835758"])
        #expect(view.updatedCommentLikeEvents.last?.commentID == "9835758")
        #expect(view.updatedCommentLikeEvents.last?.count == 1)
        #expect(view.updatedCommentLikeEvents.last?.isClicked == true)
        #expect(view.toastMessage == "已点赞")
    }

    @Test func tappingAlreadyLikedCommentOnlyShowsToast() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        let comment = Comment(
            id: "9835758",
            authorName: "mist",
            avatarURL: nil,
            floorText: "#1",
            createdAtText: "刚刚",
            contentHTML: "<p>内容</p>",
            likeCount: 1,
            isLikeClicked: true
        )

        presenter.didTapCommentLike(comment)

        #expect(interactor.submittedCommentLikeIDs.isEmpty)
        #expect(view.toastMessage == "该评论已点赞")
    }

    @Test func tappingPostChickenLegSubmitsAndUpdatesPostBody() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            chickenLegCount: 2,
            comments: []
        )))

        presenter.didTapPostChickenLeg()
        presenter.didAddPostChickenLeg(PostChickenLegResponse(message: "added", current: 3))

        #expect(interactor.postChickenLegSubmitCount == 1)
        #expect(view.updatedPostBodyDetails.last?.chickenLegCount == 3)
        #expect(view.updatedPostBodyDetails.last?.isChickenLegClicked == true)
        #expect(view.toastMessage == "已投放鸡腿")
    }

    @Test func tappingPostChickenLegFallsBackToIncrementWhenResponseHasNoCurrent() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            chickenLegCount: 2,
            comments: []
        )))

        presenter.didTapPostChickenLeg()
        presenter.didAddPostChickenLeg(PostChickenLegResponse(message: "added", current: nil))

        #expect(view.updatedPostBodyDetails.last?.chickenLegCount == 3)
        #expect(view.updatedPostBodyDetails.last?.isChickenLegClicked == true)
    }

    @Test func tappingAlreadyChickenLeggedPostOnlyShowsToast() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            chickenLegCount: 3,
            isChickenLegClicked: true,
            comments: []
        )))

        presenter.didTapPostChickenLeg()

        #expect(interactor.postChickenLegSubmitCount == 0)
        #expect(view.toastMessage == "该帖子已投放鸡腿")
    }

    @Test func tappingCommentChickenLegSubmitsAndUpdatesCell() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        let comment = Comment(
            id: "9835758",
            authorName: "mist",
            avatarURL: nil,
            floorText: "#1",
            createdAtText: "刚刚",
            contentHTML: "<p>内容</p>",
            chickenLegCount: 1
        )
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [comment]
        )))

        presenter.didTapCommentChickenLeg(comment)
        presenter.didAddCommentChickenLeg(commentID: "9835758", response: CommentChickenLegResponse(message: "added", current: 2))

        #expect(interactor.submittedCommentChickenLegIDs == ["9835758"])
        #expect(view.updatedCommentChickenLegEvents.last?.commentID == "9835758")
        #expect(view.updatedCommentChickenLegEvents.last?.count == 2)
        #expect(view.updatedCommentChickenLegEvents.last?.isClicked == true)
        #expect(view.toastMessage == "已投放鸡腿")
    }

    @Test func tappingAlreadyChickenLeggedCommentOnlyShowsToast() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        let comment = Comment(
            id: "9835758",
            authorName: "mist",
            avatarURL: nil,
            floorText: "#1",
            createdAtText: "刚刚",
            contentHTML: "<p>内容</p>",
            chickenLegCount: 2,
            isChickenLegClicked: true
        )

        presenter.didTapCommentChickenLeg(comment)

        #expect(interactor.submittedCommentChickenLegIDs.isEmpty)
        #expect(view.toastMessage == "该评论已投放鸡腿")
    }

    @Test func tappingPostOpposeSubmitsDislikeAndUpdatesPostBody() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            opposeCount: 0,
            comments: []
        )))

        presenter.didTapPostOppose()
        presenter.didAddPostOppose(PostDislikeResponse(message: "added", current: 1))

        #expect(interactor.postOpposeSubmitCount == 1)
        #expect(view.updatedPostBodyDetails.last?.opposeCount == 1)
        #expect(view.updatedPostBodyDetails.last?.isOpposeClicked == true)
        #expect(view.toastMessage == "已反对")
    }

    @Test func tappingAlreadyOpposedPostOnlyShowsToast() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        presenter.didLoadPostDetail(PostDetailResponse(detail: .init(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            opposeCount: 1,
            isOpposeClicked: true,
            comments: []
        )))

        presenter.didTapPostOppose()

        #expect(interactor.postOpposeSubmitCount == 0)
        #expect(view.toastMessage == "该帖子已反对")
    }

    @Test func tappingCommentOpposeSubmitsDislikeAndUpdatesCell() {
        let interactor = SpyPostDetailInteractor()
        let router = SpyPostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router, initialPage: 1)
        let view = SpyPostDetailView()
        presenter.setView(view)
        let comment = Comment(
            id: "9835758",
            authorName: "mist",
            avatarURL: nil,
            floorText: "#1",
            createdAtText: "刚刚",
            contentHTML: "<p>内容</p>",
            opposeCount: 0
        )
        presenter.didLoadPostDetail(PostDetailResponse(detail: PostDetail(
            id: "712073",
            title: "标题",
            authorName: "mist",
            avatarURL: nil,
            metadataText: nil,
            contentHTML: "<p>正文</p>",
            comments: [comment]
        )))

        presenter.didTapCommentOppose(comment)
        presenter.didAddCommentOppose(commentID: "9835758", response: CommentDislikeResponse(message: "added", current: 1))

        #expect(interactor.submittedCommentOpposeIDs == ["9835758"])
        #expect(view.updatedCommentOpposeEvents.last?.commentID == "9835758")
        #expect(view.updatedCommentOpposeEvents.last?.count == 1)
        #expect(view.updatedCommentOpposeEvents.last?.isClicked == true)
        #expect(view.toastMessage == "已反对")
    }
}

private final class SpyPostDetailInteractor: PostDetailInteractorInput {
    private(set) var loadedPages: [Int] = []
    private(set) var loadPostDetailCount = 0
    private(set) var submittedReplyContent: String?
    private(set) var favoriteSubmitCount = 0
    private(set) var favoriteRemoveCount = 0
    private(set) var postLikeSubmitCount = 0
    private(set) var postChickenLegSubmitCount = 0
    private(set) var postOpposeSubmitCount = 0
    private(set) var submittedCommentLikeIDs: [String] = []
    private(set) var submittedCommentChickenLegIDs: [String] = []
    private(set) var submittedCommentOpposeIDs: [String] = []

    func loadPostDetail() {
        loadPostDetail(page: 1)
    }

    func loadPostDetail(page: Int) {
        loadPostDetailCount += 1
        loadedPages.append(page)
    }

    func submitReply(content: String) {
        submittedReplyContent = content
    }

    var pinRequests: [Bool] = []
    var pinResponseMessage: String?
    var onPinRequest: (() -> Void)?
    func setCommentPinned(_ pinned: Bool, commentID: Int) async throws {
        #expect(commentID == 14280362)
        pinRequests.append(pinned)
        onPinRequest?()
        try PostDetailInteractor.validatePinResponse([
            "statusCode": 200,
            "response": ["message": pinResponseMessage ?? (pinned ? "added" : "removed")]
        ], pinned: pinned)
    }
    func addFavorite() {
        favoriteSubmitCount += 1
    }

    func removeFavorite() {
        favoriteRemoveCount += 1
    }

    func addPostLike() {
        postLikeSubmitCount += 1
    }

    func addCommentLike(commentID: String) {
        submittedCommentLikeIDs.append(commentID)
    }

    func addPostChickenLeg() {
        postChickenLegSubmitCount += 1
    }

    func addCommentChickenLeg(commentID: String) {
        submittedCommentChickenLegIDs.append(commentID)
    }

    func addPostOppose() {
        postOpposeSubmitCount += 1
    }

    func addCommentOppose(commentID: String) {
        submittedCommentOpposeIDs.append(commentID)
    }
}

@MainActor
private func waitForReplyRefresh(
    in interactor: SpyPostDetailInteractor,
    page: Int,
    timeoutNanoseconds: UInt64 = 2_000_000_000
) async throws {
    let start = DispatchTime.now().uptimeNanoseconds
    while interactor.loadedPages != [page] {
        if DispatchTime.now().uptimeNanoseconds - start >= timeoutNanoseconds {
            Issue.record("等待回复后刷新超时，loadedPages=\(interactor.loadedPages)")
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

private final class SpyPostDetailRouter: PostDetailRouterProtocol {
    private(set) var navigateToLoginCount = 0
    private(set) var capturedOnClose: (@MainActor () -> Void)?

    func navigateToLogin(onClose: @escaping @MainActor () -> Void) {
        navigateToLoginCount += 1
        capturedOnClose = onClose
    }

    private(set) var presentedEditables: [EditableDiscussion] = []
    private(set) var capturedOnSaved: (() -> Void)?

    func presentEditPost(_ editable: EditableDiscussion, onSaved: @escaping () -> Void) {
        presentedEditables.append(editable)
        capturedOnSaved = onSaved
    }

    private(set) var presentedEditableComments: [EditableComment] = []

    func presentEditComment(_ editable: EditableComment, onSaved: @escaping () -> Void) {
        presentedEditableComments.append(editable)
        capturedOnSaved = onSaved
    }
}

private final class StubDiscussionEditor: NodeSeekDiscussionEditing {
    private(set) var loadedPostIDs: [Int] = []
    var loadError: Error?

    func loadEditableDiscussion(postID: Int) async throws -> EditableDiscussion {
        loadedPostIDs.append(postID)
        if let loadError { throw loadError }
        return EditableDiscussion(postID: postID, title: "标题", content: "正文", category: .daily, rank: .everyone, userLevel: 2)
    }

    func submitEdit(_ submission: EditDiscussionSubmission) async throws {}

    private(set) var loadedComments: [(commentID: Int, page: Int)] = []

    func loadEditableComment(postID: Int, commentID: Int, page: Int) async throws -> EditableComment {
        loadedComments.append((commentID, page))
        return EditableComment(postID: postID, commentID: commentID, floorIndex: 12, content: "原评论")
    }

    func submitEditComment(_ submission: EditCommentSubmission, postID: Int) async throws {}
}

private func makeEditableDetail(isOwnPost: Bool) -> PostDetail {
    PostDetail(
        id: "706958",
        title: "标题",
        isOwnPost: isOwnPost,
        authorName: "mist",
        avatarURL: nil,
        metadataText: nil,
        contentHTML: "<p>正文</p>",
        comments: [],
        page: 1
    )
}

private final class SpyPostDetailView: PostDetailViewProtocol {
    private(set) var loadingCount = 0
    private(set) var showLoadingMoreCommentsCount = 0
    private(set) var hideLoadingMoreCommentsCount = 0
    var errorMessage: String?
    var toastMessage: String?
    private(set) var failureToastMessages: [String] = []
    private(set) var replyPublishedToasts: [(message: String, lastPageLoaded: Bool)] = []
    private(set) var replySubmittingStates: [Bool] = []
    private(set) var favoriteSubmittingStates: [Bool] = []
    private(set) var finishReplySubmissionCount = 0
    private(set) var hideLoadingCount = 0
    private(set) var renderedDetails: [PostDetail] = []
    private(set) var refreshedCommentPageDetails: [PostDetail] = []
    private(set) var appendedCommentPageDetails: [PostDetail] = []
    private(set) var updatedPostBodyDetails: [PostDetail] = []
    private(set) var updatedCommentLikeEvents: [(commentID: String, count: Int?, isClicked: Bool)] = []
    private(set) var updatedCommentChickenLegEvents: [(commentID: String, count: Int?, isClicked: Bool)] = []
    private(set) var updatedCommentOpposeEvents: [(commentID: String, count: Int?, isClicked: Bool)] = []

    func showLoading() { loadingCount += 1 }
    func showLoadingMoreComments() { showLoadingMoreCommentsCount += 1 }
    func hideLoadingMoreComments() { hideLoadingMoreCommentsCount += 1 }
    func hideLoading() { hideLoadingCount += 1 }
    func showError(message: String) { errorMessage = message }
    func showToast(message: String) { toastMessage = message }
    func showFailureToast(message: String) { failureToastMessages.append(message) }
    func showReplyPublishedToast(message: String, lastPageLoaded: Bool) {
        replyPublishedToasts.append((message, lastPageLoaded))
        toastMessage = message
    }
    func setReplySubmitting(_ isSubmitting: Bool) { replySubmittingStates.append(isSubmitting) }
    func setFavoriteSubmitting(_ isSubmitting: Bool) {
        favoriteSubmittingStates.append(isSubmitting)
        if isSubmitting {
            toastMessage = "正在处理"
        }
    }
    func finishReplySubmission() { finishReplySubmissionCount += 1 }
    func render(detail: PostDetail) { renderedDetails.append(detail) }
    func refreshCurrentCommentPage(detail: PostDetail) { refreshedCommentPageDetails.append(detail) }
    func appendCommentPage(detail: PostDetail) { appendedCommentPageDetails.append(detail) }
    func updateAuthorRiskWarning(postID: String, isVisible: Bool) {}
    func updatePostReactions(detail: PostDetail) { updatedPostBodyDetails.append(detail) }
    func updateCommentLike(commentID: String, count: Int?, isClicked: Bool) {
        updatedCommentLikeEvents.append((commentID: commentID, count: count, isClicked: isClicked))
    }
    func updateCommentChickenLeg(commentID: String, count: Int?, isClicked: Bool) {
        updatedCommentChickenLegEvents.append((commentID: commentID, count: count, isClicked: isClicked))
    }
    func updateCommentOppose(commentID: String, count: Int?, isClicked: Bool) {
        updatedCommentOpposeEvents.append((commentID: commentID, count: count, isClicked: isClicked))
    }
    func renderLoginRequired(message: String) {}
}

@MainActor
private final class SpyVisitedPostStore: VisitedPostStoreProtocol {
    private(set) var markedPosts: [PostSummary] = []

    func isVisited(postID: String) -> Bool {
        false
    }

    func markVisited(post: PostSummary, visitedAt: Date) {
        markedPosts.append(post)
    }

    func recentRecords(limit: Int) -> [VisitedPostRecord] {
        []
    }

    func recentRecords(offset: Int, limit: Int) -> [VisitedPostRecord] {
        []
    }

    func clearAll() {
    }
}

@MainActor
@Suite(.serialized)
struct CommentPinTests {
    private let postID = "1067259"

    /// 与线上 #20 相同：首页带图钉，第二页原楼 ID 相同且 pined 为 false。
    private func detail(page: Int, pinned: Bool, uid: Int? = 7, targetFloor: Int = 20) throws -> PostDetail {
        let user = uid.map { "\"user\":{\"member_id\":\($0)}," } ?? ""
        let config = "{\(user)\"postData\":{\"op\":{\"uid\":7},\"comments\":[{\"commentId\":14280362,\"pined\":\(pinned && page == 1)}]}}"
        func row(_ floor: Int, _ id: Int, _ badge: String = "") -> String {
            """
            <li class="content-item" data-comment-id="\(id)" id="\(floor)">
              <div class="nsk-content-meta-info"><a class="author-name">Reader</a>
              <div class="floor-link-wrapper">\(badge)<a class="floor-link">#\(floor)</a></div></div>
              <article class="post-content">Reply</article></li>
            """
        }
        let pin = row(targetFloor, 14280362, "<svg class='pined-comment-badge'><use href='#pin'></use></svg>")
        let hot = row(18, 14280214, "<div class='hot-badge'></div>")
        let firstReply = row(1, targetFloor == 1 ? 14280362 : 14279659)
        let rows = page == 1 ? (pinned ? pin : "") + hot + firstReply : row(targetFloor, 14280362)
        let html = """
        <div class="post-title"><h1>Test</h1></div><ul class="comments">\(rows)</ul>
        <script id="nodeseek-captured-config">\(config)</script>
        """
        return try KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
            .parsePostDetail(html: html, url: NodeSeekSite.postURL(id: postID, page: page))
    }

    private func cell(_ view: PostDetailViewController, row: Int) throws -> DetailFloorListCell {
        view.collectionList.scroll(to: row, position: .centeredVertically)
        view.collectionList.view.layoutIfNeeded()
        return try #require(view.collectionList.view.cellForItem(at: IndexPath(item: row, section: 0)) as? DetailFloorListCell)
    }

    @Test(arguments: [nil, 9, 7] as [Int?])
    func onlyOwnerSeesPinOnReplies(uid: Int?) throws {
        let presenter = SpyPostDetailInteractor()
        let vc = PostDetailViewController(presenter: PostDetailPresenter(interactor: presenter, router: SpyPostDetailRouter()))
        vc.loadViewIfNeeded()
        vc.view.frame = UIScreen.main.bounds
        vc.view.layoutIfNeeded()
        vc.render(detail: try detail(page: 1, pinned: false, uid: uid))
        let title = DetailListStrings.text("pin")
        let header = try cell(vc, row: 0)
        #expect(!header.floorActions.contains { $0.title == title })
        let reply = try cell(vc, row: #require(vc.testCurrentPageAnchorRow(for: "1")))
        #expect(reply.floorActions.contains { $0.title == title } == (uid == 7))
    }

    @Test func crossPagePinConfirmRefreshJumpAndRemove() async throws {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 2)
        let vc = PostDetailViewController(presenter: presenter)
        presenter.setView(vc)
        vc.loadViewIfNeeded()
        vc.view.frame = UIScreen.main.bounds
        vc.view.layoutIfNeeded()

        var second = try detail(page: 2, pinned: false)
        second.ownerPinnedCommentIDs = []
        presenter.didLoadPostDetail(.init(detail: second))
        let original = try cell(vc, row: #require(vc.testCurrentPageAnchorRow(for: "20")))
        var context: PostDetailActionConfirmationContext?
        var confirm: (@MainActor () -> Void)?
        vc.actionConfirmationPresenter = { _, value, handler in context = value; confirm = handler }
        let pin = try #require(original.floorActions.first { $0.title == DetailListStrings.text("pin") })
        #expect(pin.perform())
        #expect(context == .pinComment && context?.message.contains("5") == true)
        confirm = nil
        #expect(interactor.pinRequests.isEmpty)
        #expect(pin.perform())
        confirm?()
        for _ in 0..<50 where interactor.loadedPages.last != 1 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(interactor.loadedPages.last == 1)
        #expect(interactor.pinRequests == [true])
        #expect(vc.toastLabel.text == DetailListStrings.text("pin-success"))
        #expect(!vc.loadingIndicator.isAnimating)

        let first = try detail(page: 1, pinned: true)
        presenter.didLoadPostDetail(.init(detail: first))
        #expect(vc.comments.map(\.anchorID) == ["20", "18", "1"])
        #expect(vc.comments[0].isPinnedCopy && vc.comments[1].isHot)
        let copy = try cell(vc, row: #require(vc.testCurrentPageAnchorRow(for: "20")))
        let jump = try #require(copy.floorActions.first { $0.title == DetailListStrings.text("original-floor") })
        #expect(jump.perform())
        #expect(interactor.loadedPages.last == 2)
        #expect(vc.pendingInitialAnchorID == "20")
        presenter.didCancelLoadPostDetail()
        #expect(vc.pendingInitialAnchorID == nil)
        #expect(jump.perform())
        second.ownerPinnedCommentIDs = first.ownerPinnedCommentIDs
        presenter.didLoadPostDetail(.init(detail: second))
        #expect(vc.comments[0].id == first.comments[0].id && !vc.comments[0].isPinnedCopy)
        let reply = try cell(vc, row: #require(vc.testCurrentPageAnchorRow(for: "20")))
        let remove = try #require(reply.floorActions.first { $0.title == DetailListStrings.text("unpin") })
        #expect(remove.perform())
        #expect(context == .unpinComment)
        confirm = nil
        #expect(interactor.pinRequests == [true])
        #expect(remove.perform())
        confirm?()
        for _ in 0..<50 where interactor.loadedPages.last != 1 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(interactor.pinRequests == [true, false])
        #expect(vc.toastLabel.text == DetailListStrings.text("unpin-success"))
        #expect(!vc.loadingIndicator.isAnimating)
        #expect(interactor.loadedPages.last == 1)
        presenter.didLoadPostDetail(.init(detail: try detail(page: 1, pinned: false)))
        #expect(vc.comments.map(\.anchorID) == ["18", "1"])
    }

    @Test func pinnedFirstPageReplyTargetsOriginalWhenBothRowsAreLoaded() throws {
        let first = try detail(page: 1, pinned: true, targetFloor: 1)
        let matches = first.comments.filter { $0.id == "14280362" }
        #expect(matches.map(\.isPinnedCopy) == [true, false])
        let vc = PostDetailViewController(presenter: SpyPostDetailPresenter())
        vc.loadViewIfNeeded()
        vc.render(detail: first)
        let location = try #require(vc.indexPathForCurrentPageAnchor("1"))
        guard case .comment(let index) = vc.detailRows[location.row] else {
            Issue.record("楼层锚点应定位到普通回复")
            return
        }
        #expect(first.comments[index].id == "14280362")
        #expect(!first.comments[index].isPinnedCopy)
    }

    @Test func pinAcknowledgementThroughWebView() async throws {
        let fallback = DetailListStrings.text("pin-failed")
        let cases: [(pinned: Bool, status: Int, body: String, errorMessage: String?)] = [
            (true, 200, #"{"success":true,"message":"操作完成"}"#, nil),
            (false, 200, #"{"success":true}"#, nil),
            (true, 200, #"{"message":"added"}"#, nil),
            (false, 200, #"{"msg":"removed"}"#, nil),
            (true, 200, #"{"success":false,"message":"added"}"#, fallback),
            (false, 403, #"{"message":"removed"}"#, fallback),
            (true, 200, #"{"success":true,"code":200,"message":"removed"}"#, fallback),
            (false, 200, #"{"message":"added"}"#, fallback),
            (true, 200, #"{"error":"added"}"#, fallback),
            (true, 200, #"{"success":1,"message":"added"}"#, fallback),
            (true, 200, "<html>verification</html>", fallback),
            (false, 200, "", fallback),
            (true, 200, #"{"error":"无权置顶","message":"added"}"#, "无权置顶"),
            (false, 200, #"{"success":false,"message":"无权取消置顶"}"#, "无权取消置顶")
        ]
        for item in cases {
            let page = try WebViewJSONPostFixture.page(path: "/api/content/pin-comment", body: item.body, status: item.status)
            let post = PostSummary(id: postID, title: "", url: page, authorName: "", nodeName: nil,
                                   replyCount: 1, lastActivityText: nil)
            let interactor = PostDetailInteractor(post: post)
            do {
                try await interactor.setCommentPinned(item.pinned, commentID: 42)
                #expect(item.errorMessage == nil)
            } catch {
                #expect(error.localizedDescription == item.errorMessage)
            }
        }
    }

    @Test func serverRejectionShowsItsMessageWithoutReload() async throws {
        let interactor = SpyPostDetailInteractor()
        interactor.pinResponseMessage = "鸡腿不足"
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter())
        let view = SpyPostDetailView()
        presenter.setView(view)
        var second = try detail(page: 2, pinned: false)
        second.ownerPinnedCommentIDs = []
        presenter.didLoadPostDetail(.init(detail: second))
        let succeeded = await presenter.confirmCommentPin(second.comments[0], pinned: true)
        #expect(!succeeded)
        #expect(view.failureToastMessages == ["鸡腿不足"])
        #expect(interactor.loadedPages.isEmpty)
    }

    @Test func completedPinReloadsTheHomepageEvenDuringAManualRefresh() async throws {
        let interactor = SpyPostDetailInteractor()
        let presenter = PostDetailPresenter(interactor: interactor, router: SpyPostDetailRouter(), initialPage: 2)
        let view = SpyPostDetailView()
        presenter.setView(view)
        interactor.onPinRequest = { [weak presenter] in presenter?.refreshInitialPage() }

        var second = try detail(page: 2, pinned: false)
        second.ownerPinnedCommentIDs = []
        presenter.didLoadPostDetail(.init(detail: second))
        #expect(await presenter.confirmCommentPin(second.comments[0], pinned: true))
        presenter.reloadAfterCommentPin()

        #expect(interactor.loadedPages == [2, 1])
        #expect(view.hideLoadingMoreCommentsCount == 1)
        presenter.didLoadPostDetail(.init(detail: try detail(page: 1, pinned: true)))
        #expect(view.renderedDetails.last?.comments.first?.isPinnedCopy == true)
    }
}
