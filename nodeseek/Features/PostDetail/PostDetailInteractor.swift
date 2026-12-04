//
//  PostDetailInteractor.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation

protocol PostDetailActionPagePreparing {
    func prepareActionPage(pageURL: URL)
}

struct NoopPostDetailActionPagePreparer: PostDetailActionPagePreparing {
    func prepareActionPage(pageURL: URL) {}
}

@MainActor
class PostDetailInteractor: PostDetailInteractorInput {
    private enum FavoriteAction {
        case add
        case remove
    }
    
    // MARK: - Properties
    weak var presenter: PostDetailInteractorOutput?
    let threadedReplyCoordinator: ThreadedReplyCoordinator?
    private var ownerPinnedCommentIDs: Set<String>?
    private var detailLoadGeneration = 0
    private let post: PostSummary?
    private let service: NodeSeekService
    private let initialPage: Int
    private let commentSubmitter: NodeSeekCommentSubmitter
    private let collectionSubmitter: PostCollectionSubmitting
    private let postUpvoteSubmitter: PostUpvoteSubmitting
    private let commentUpvoteSubmitter: CommentUpvoteSubmitting
    private let postChickenLegSubmitter: PostChickenLegSubmitting
    private let commentChickenLegSubmitter: CommentChickenLegSubmitting
    private let postDislikeSubmitter: PostDislikeSubmitting
    private let commentDislikeSubmitter: CommentDislikeSubmitting
    private let sessionStore: NodeSeekSessionStore
    private let actionPagePreparer: PostDetailActionPagePreparing
    private let authorRankLoader: PostAuthorRankLoading
    private var warningLookupTask: Task<Void, Never>?
    private var warningLookupAuthorID: Int?
    private var currentActionPageURL: URL?
    private var didPrepareInitialActionPage = false
    
    // MARK: - Initialization
    init(
        post: PostSummary? = nil,
        service: NodeSeekService? = nil,
        commentSubmitter: NodeSeekCommentSubmitter? = nil,
        collectionSubmitter: PostCollectionSubmitting? = nil,
        postUpvoteSubmitter: PostUpvoteSubmitting? = nil,
        commentUpvoteSubmitter: CommentUpvoteSubmitting? = nil,
        postChickenLegSubmitter: PostChickenLegSubmitting? = nil,
        commentChickenLegSubmitter: CommentChickenLegSubmitting? = nil,
        postDislikeSubmitter: PostDislikeSubmitting? = nil,
        commentDislikeSubmitter: CommentDislikeSubmitting? = nil,
        actionPagePreparer: PostDetailActionPagePreparing = NoopPostDetailActionPagePreparer(),
        authorRankLoader: PostAuthorRankLoading? = nil,
        page: Int = 1,
        sessionStore: NodeSeekSessionStore = .shared,
        threadedReplyCoordinator: ThreadedReplyCoordinator? = nil
    ) {
        self.post = post
        let resolvedService = service ?? NodeSeekService(htmlClient: HTMLLoadingStrategyFactory.makeDefaultClient())
        self.service = resolvedService
        self.initialPage = max(1, page)
        self.commentSubmitter = commentSubmitter ?? NodeSeekCommentSubmitter()
        self.collectionSubmitter = collectionSubmitter ?? NodeSeekPostCollectionSubmitter()
        self.postUpvoteSubmitter = postUpvoteSubmitter ?? NodeSeekPostUpvoteSubmitter()
        self.commentUpvoteSubmitter = commentUpvoteSubmitter ?? NodeSeekCommentUpvoteSubmitter()
        self.postChickenLegSubmitter = postChickenLegSubmitter ?? NodeSeekPostChickenLegSubmitter()
        self.commentChickenLegSubmitter = commentChickenLegSubmitter ?? NodeSeekCommentChickenLegSubmitter()
        self.postDislikeSubmitter = postDislikeSubmitter ?? NodeSeekPostDislikeSubmitter()
        self.commentDislikeSubmitter = commentDislikeSubmitter ?? NodeSeekCommentDislikeSubmitter()
        self.sessionStore = sessionStore
        self.actionPagePreparer = actionPagePreparer
        self.authorRankLoader = authorRankLoader ?? NodeSeekAuthorRankClient()
        if let threadedReplyCoordinator {
            self.threadedReplyCoordinator = threadedReplyCoordinator
        } else if let post {
            self.threadedReplyCoordinator = ThreadedReplyCoordinator(
                postID: post.id,
                baseURL: resolvedService.baseURL,
                pageFetcher: resolvedService,
                sessionStore: sessionStore
            )
        } else {
            self.threadedReplyCoordinator = nil
        }
    }

    func invalidateThreadedReplySession() {
        ownerPinnedCommentIDs = nil
        threadedReplyCoordinator?.invalidateSession()
    }

    deinit {
        warningLookupTask?.cancel()
    }
    
    // MARK: - Methods
    func loadPostDetail() {
        loadPostDetail(page: initialPage)
    }

    func loadFirstPageAfterCommentPin() {
        // 写入前发出的请求可能带旧置顶状态，首页必须重新请求。
        ownerPinnedCommentIDs = nil
        threadedReplyCoordinator?.invalidateSession(keepsMainDetailLoads: false)
        loadPostDetail(page: 1)
    }

    func loadPostDetail(page: Int) {
        guard let post else {
            presenter?.didFailLoadPostDetail(error: "缺少帖子信息，无法加载详情。")
            return
        }

        let normalizedPage = max(1, page)
        detailLoadGeneration += 1
        let generation = detailLoadGeneration
        Task {
            guard generation == detailLoadGeneration else { return }
            AppLog.info(.postDetail, "开始加载帖子详情，postID=\(post.id), page=\(normalizedPage)")
            do {
                guard let detail = try await loadDetail(postID: post.id, page: normalizedPage, generation: generation),
                      generation == detailLoadGeneration else { return }
                AppLog.info(.postDetail, "帖子详情加载成功，postID=\(detail.id), 评论数量: \(detail.comments.count)")
                let actionPageURL = NodeSeekSite.postURL(id: detail.id, page: normalizedPage)
                currentActionPageURL = actionPageURL
                if didPrepareInitialActionPage == false {
                    didPrepareInitialActionPage = true
                    actionPagePreparer.prepareActionPage(pageURL: actionPageURL)
                }
                presenter?.didLoadPostDetail(PostDetailResponse(detail: detail))
                loadAuthorRiskWarning(for: detail, referer: actionPageURL)
            } catch {
                guard generation == detailLoadGeneration else { return }
                if Self.isCancelledLoad(error) {
                    AppLog.info(.postDetail, "帖子详情加载取消，postID=\(post.id)")
                    presenter?.didCancelLoadPostDetail()
                } else {
                    AppLog.error(.postDetail, "帖子详情加载失败，postID=\(post.id): \(error.localizedDescription)")
                    presenter?.didFailLoadPostDetail(error: UserFacingError.message(for: error, fallback: "帖子加载失败，请稍后刷新。"))
                }
            }
        }
    }

    private func loadAuthorRiskWarning(for detail: PostDetail, referer: URL) {
        guard let authorID = detail.lowLevelWarningAuthorID else {
            if detail.page == 1, warningLookupAuthorID != nil {
                warningLookupTask?.cancel()
                warningLookupTask = nil
                warningLookupAuthorID = nil
                presenter?.didLoadAuthorRiskWarning(postID: detail.id, isVisible: false)
            }
            return
        }
        guard warningLookupAuthorID != authorID else { return }
        warningLookupTask?.cancel()
        warningLookupAuthorID = authorID
        let loader = authorRankLoader
        warningLookupTask = Task { [weak self] in
            do {
                let rank = try await loader.loadRank(authorID: authorID, referer: referer)
                guard let self, Task.isCancelled == false else { return }
                self.warningLookupTask = nil
                // 未知等级不算成功查询，允许下一次详情加载时重试。
                self.warningLookupAuthorID = rank == nil ? nil : authorID
                self.presenter?.didLoadAuthorRiskWarning(postID: detail.id, isVisible: rank.map { $0 <= 1 } ?? false)
            } catch {
                guard let self, Task.isCancelled == false else { return }
                // 等级查询是补充信息，失败不能阻塞正文或弹出阅读错误。
                AppLog.debug(.postDetail, "楼主等级查询失败: postID=\(detail.id), \(error.localizedDescription)")
                self.warningLookupTask = nil
                self.warningLookupAuthorID = nil
            }
        }
    }

    func submitReply(content: String) {
        let startedAt = Date()
        AppLog.info(.postDetail, "Interactor 收到提交回复请求: contentLength=\(content.count), hasPost=\(post != nil)")
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedContent.isEmpty == false else {
            AppLog.warning(.postDetail, "Interactor 中止提交回复: 内容为空, elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            presenter?.didFailSubmitReply(error: "回复内容不能为空。")
            return
        }

        guard let post else {
            AppLog.error(.postDetail, "Interactor 中止提交回复: 缺少帖子信息, elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            presenter?.didFailSubmitReply(error: "缺少帖子信息，无法发表评论。")
            return
        }

        let referer = actionReferer(for: post)
        AppLog.info(.postDetail, "Interactor 创建提交回复 Task: postID=\(post.id), referer=\(referer.absoluteString), trimmedLength=\(trimmedContent.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        Task {
            let taskStartedAt = Date()
            AppLog.info(.postDetail, "Interactor 提交回复 Task 开始: postID=\(post.id), elapsedFromTapMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            do {
                AppLog.info(.postDetail, "Interactor 即将调用 commentSubmitter: postID=\(post.id), elapsedMs=\(AppLog.elapsedMilliseconds(since: taskStartedAt))")
                let response = try await commentSubmitter.submitComment(
                    postID: post.id,
                    content: trimmedContent,
                    referer: referer
                )
                AppLog.info(.postDetail, "Interactor commentSubmitter 成功返回: postID=\(post.id), message=\(response.message ?? "nil"), elapsedMs=\(AppLog.elapsedMilliseconds(since: taskStartedAt))")
                await sessionStore.recordSuccess()
                threadedReplyCoordinator?.markLastPageStaleForGrowth()
                AppLog.info(.postDetail, "Interactor 已记录会话成功，准备回调 Presenter: postID=\(post.id), elapsedMs=\(AppLog.elapsedMilliseconds(since: taskStartedAt))")
                await MainActor.run {
                    presenter?.didSubmitReply(PostDetailSubmitReplyResponse(message: response.message))
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "Interactor 回复提交失败: postID=\(post.id), error=\(error.localizedDescription), elapsedMs=\(AppLog.elapsedMilliseconds(since: taskStartedAt))")
                await MainActor.run {
                    presenter?.didFailSubmitReply(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addFavorite() {
        submitFavorite(action: .add)
    }

    func removeFavorite() {
        submitFavorite(action: .remove)
    }

    func addPostLike() {
        guard let post else {
            presenter?.didFailAddPostLike(error: "缺少帖子信息，无法点赞。")
            return
        }

        let referer = actionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始点赞帖子，postID=\(post.id)")
            do {
                let response = try await postUpvoteSubmitter.addUpvote(postID: post.id, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddPostLike(response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "点赞帖子失败，postID=\(post.id): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddPostLike(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addCommentLike(commentID: String) {
        guard let post else {
            presenter?.didFailAddCommentLike(commentID: commentID, error: "缺少帖子信息，无法点赞。")
            return
        }

        let referer = commentReactionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始点赞评论，postID=\(post.id), commentID=\(commentID)")
            do {
                let response = try await commentUpvoteSubmitter.addUpvote(commentID: commentID, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddCommentLike(commentID: commentID, response: response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "点赞评论失败，commentID=\(commentID): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddCommentLike(commentID: commentID, error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addPostChickenLeg() {
        guard let post else {
            presenter?.didFailAddPostChickenLeg(error: "缺少帖子信息，无法投放鸡腿。")
            return
        }

        let referer = actionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始给帖子投放鸡腿，postID=\(post.id)")
            do {
                let response = try await postChickenLegSubmitter.addChickenLeg(postID: post.id, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddPostChickenLeg(response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "给帖子投放鸡腿失败，postID=\(post.id): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddPostChickenLeg(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addCommentChickenLeg(commentID: String) {
        guard let post else {
            presenter?.didFailAddCommentChickenLeg(commentID: commentID, error: "缺少帖子信息，无法投放鸡腿。")
            return
        }

        let referer = commentReactionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始给评论投放鸡腿，postID=\(post.id), commentID=\(commentID)")
            do {
                let response = try await commentChickenLegSubmitter.addChickenLeg(commentID: commentID, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddCommentChickenLeg(commentID: commentID, response: response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "给评论投放鸡腿失败，commentID=\(commentID): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddCommentChickenLeg(commentID: commentID, error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addPostOppose() {
        guard let post else {
            presenter?.didFailAddPostOppose(error: "缺少帖子信息，无法反对。")
            return
        }

        let referer = actionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始反对帖子，postID=\(post.id)")
            do {
                let response = try await postDislikeSubmitter.addDislike(postID: post.id, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddPostOppose(response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "反对帖子失败，postID=\(post.id): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddPostOppose(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    func addCommentOppose(commentID: String) {
        guard let post else {
            presenter?.didFailAddCommentOppose(commentID: commentID, error: "缺少帖子信息，无法反对。")
            return
        }

        let referer = commentReactionReferer(for: post)
        Task {
            AppLog.info(.postDetail, "开始反对评论，postID=\(post.id), commentID=\(commentID)")
            do {
                let response = try await commentDislikeSubmitter.addDislike(commentID: commentID, referer: referer)
                await sessionStore.recordSuccess()
                await MainActor.run {
                    presenter?.didAddCommentOppose(commentID: commentID, response: response)
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "反对评论失败，commentID=\(commentID): \(error.localizedDescription)")
                await MainActor.run {
                    presenter?.didFailAddCommentOppose(commentID: commentID, error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                }
            }
        }
    }

    private func submitFavorite(action: FavoriteAction) {
        guard let post else {
            let message = "缺少帖子信息，无法收藏。"
            switch action {
            case .add:
                presenter?.didFailAddFavorite(error: message)
            case .remove:
                presenter?.didFailRemoveFavorite(error: message)
            }
            return
        }

        let referer = actionReferer(for: post)
        Task {
            let actionText: String
            switch action {
            case .add:
                actionText = "收藏"
            case .remove:
                actionText = "取消收藏"
            }
            AppLog.info(.postDetail, "开始\(actionText)帖子，postID=\(post.id)")
            do {
                let response: PostCollectionResponse
                switch action {
                case .add:
                    response = try await collectionSubmitter.addFavorite(postID: post.id, referer: referer)
                case .remove:
                    response = try await collectionSubmitter.removeFavorite(postID: post.id, referer: referer)
                }
                AppLog.info(.postDetail, "\(actionText)帖子成功，postID=\(post.id)")
                await sessionStore.recordSuccess()
                await MainActor.run {
                    switch action {
                    case .add:
                        presenter?.didAddFavorite(response)
                    case .remove:
                        presenter?.didRemoveFavorite(response)
                    }
                }
            } catch {
                guard !Task.isCancelled, !UserFacingError.isCancellation(error) else { return }
                AppLog.error(.postDetail, "\(actionText)帖子失败: \(error.localizedDescription)")
                await MainActor.run {
                    switch action {
                    case .add:
                        presenter?.didFailAddFavorite(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                    case .remove:
                        presenter?.didFailRemoveFavorite(error: UserFacingError.message(for: error, fallback: "操作未完成，请刷新页面确认后再试。"))
                    }
                }
            }
        }
    }

    private func loadDetail(postID: String, page: Int, generation: Int) async throws -> PostDetail? {
        AppLog.info(.postDetail, "详情请求开始，postID=\(postID), page=\(page)")
        let result: NodeSeekResult<PostDetail>
        if let coordinator = threadedReplyCoordinator, coordinator.postID == postID {
            result = try await coordinator.loadPageForMainDetail(page: page)
        } else {
            result = try await service.loadPostDetail(postID: postID, page: page)
        }
        guard generation == detailLoadGeneration else { return nil }
        switch result {
        case .value(var detail):
            if page == 1 || !detail.isOwnPost {
                ownerPinnedCommentIDs = detail.ownerPinnedCommentIDs
            } else if !detail.isRestricted {
                // 单独打开续页时，楼主菜单也需要首页的置顶状态。
                if ownerPinnedCommentIDs == nil,
                   case .value(let firstPage) = try? await service.loadPostDetail(postID: postID, page: 1) {
                    guard generation == detailLoadGeneration else { return nil }
                    ownerPinnedCommentIDs = firstPage.ownerPinnedCommentIDs
                }
                detail.ownerPinnedCommentIDs = ownerPinnedCommentIDs
            }
            await sessionStore.recordSuccess()
            return detail
        case .challenge(let challenge):
            AppLog.warning(.postDetail, "详情请求命中验证，postID=\(postID): \(challenge.logDescription)")
            let message = await sessionStore.recordChallenge(challenge)
            guard generation == detailLoadGeneration else { return nil }
            if case .loginRequired = challenge {
                presenter?.didRequireLogin(message: message)
                return nil
            }
            throw MessageError(message: message)
        }
    }

    func setCommentPinned(_ pinned: Bool, commentID: Int) async throws {
        let fallback = DetailListStrings.text("pin-failed")
        guard let post else { throw MessageError(message: fallback) }
        let action = pinned ? "add" : "remove"
        let body = try JSONSerialization.data(withJSONObject: ["commentId": commentID, "action": action])
        let referer = actionReferer(for: post)
        let object: [String: Any]
        do {
            object = try await withHiddenWebViewPageActionLoader(logMessage: "提交回复置顶变更") { loader in
                try await loader.runPageAutomationScript(
                    pageURL: referer,
                    source: NotificationMarkViewedAutomationScript.source,
                    arguments: ["apiPath": "/api/content/pin-comment", "bodyJSON": String(decoding: body, as: UTF8.self)],
                    timeoutInterval: 20,
                    actionName: "回复置顶变更"
                )
            }
        } catch {
            throw MessageError(message: fallback)
        }
        try Self.validatePinResponse(object, pinned: pinned)
    }

    static func validatePinResponse(_ object: [String: Any], pinned: Bool) throws {
        let fallback = DetailListStrings.text("pin-failed")
        guard let status = object["statusCode"] as? Int else { throw MessageError(message: fallback) }
        // 脚本遇到缺少 success 的旧式回包时，只返回原始 body。
        let response = object["response"] as? [String: Any] ?? (object["body"] as? String).flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let message = ["message", "msg", "error"].compactMap { response?[$0] as? String }.first
        let expectedMessage = pinned ? "added" : "removed"
        let oppositeMessage = pinned ? "removed" : "added"
        let succeeded = response?["success"] as? Bool ?? (message == expectedMessage)
        guard (200..<300).contains(status), succeeded, message != oppositeMessage else {
            let reason = message.flatMap { ["added", "removed", ""].contains($0) ? nil : $0 }
            throw MessageError(message: reason ?? fallback)
        }
    }

    private func actionReferer(for post: PostSummary) -> URL {
        currentActionPageURL ?? post.url
    }

    private func commentReactionReferer(for post: PostSummary) -> URL {
        NodeSeekSite.postURL(id: post.id, page: 1)
    }

    private static func isCancelledLoad(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}

private struct MessageError: LocalizedError {
    let message: String
    var errorDescription: String? {
        message
    }
}
