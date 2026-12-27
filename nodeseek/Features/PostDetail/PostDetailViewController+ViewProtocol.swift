//
//  PostDetailViewController+ViewProtocol.swift
//  nodeseek
//
//  Created by Codex on 2026/4/30.
//

import UIKit

extension PostDetailViewController: PostDetailViewProtocol {
    func updateLoadMoreCommentsFooter() {
        // footer 固定高度 56pt：
        // - 有下一页：保持空白（按钮和 spinner 都隐藏）
        // - 无下一页：显示“加载新评论”
        // - 加载中：spinner 显示（showLoadingMoreComments 已处理）
        guard isViewLoaded else { return }
        guard displayMode == .content else {
            loadMoreCommentsRefreshButton.isHidden = true
            return
        }
        guard loadMoreCommentsIndicator.isAnimating == false else { return }

        if pagination?.nextPage == nil, comments.isEmpty == false {
            loadMoreCommentsRefreshButton.isHidden = false
        } else {
            loadMoreCommentsRefreshButton.isHidden = true
        }
    }

    func showLoading() {
        loginButton.isHidden = true
        replyButton.isHidden = true
        replyBarView.isHidden = true
        replyBarFadeView.isHidden = true
        hideLoadingMoreComments()
        // 重新加载期间详情会被清空，可点击提示的操作已不可靠，先收起。
        if toastAction != nil { dismissToast() }
        if hasRenderedDetailContent {
            // 跳页已由底部提示告知进度，不再叠加居中转圈
            if !pendingPageJumpScroll { loadingIndicator.startAnimating() }
        } else {
            loadingIndicator.stopAnimating()
            showLoadingSkeletonIfNeeded()
        }
    }

    func showLoadingMoreComments() {
        loadMoreCommentsRefreshButton.isHidden = true
        loadMoreCommentsIndicator.startAnimating()
    }

    func hideLoadingMoreComments() {
        loadMoreCommentsIndicator.stopAnimating()
        collectionList.didFinishLoadingMore()
        updateLoadMoreCommentsFooter()
    }

    func hideLoading() {
        // 跳页请求结束却没渲染（失败或取消）时清掉待跳标记，否则续页一直被拦住。
        if pendingPageJumpScroll { pendingInitialAnchorID = nil }
        pendingPageJumpScroll = false
        pendingPageJumpScrollsToEnd = false
        loadingIndicator.stopAnimating()
        if isPageJumpToastVisible { dismissToast() }
        collectionList.scheduleBatchFetchCheck()
        updateReplyButtonVisibility()
    }

    func showError(message: String) {
        pendingPageJumpScroll = false
        pendingPageJumpScrollsToEnd = false
        hideLoadingSkeleton()
        let alert = UIAlertController(title: AppL10n.text("错误"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: AppL10n.text("确定"), style: .default))
        present(alert, animated: true)
    }

    func showToast(message: String) {
        presentToast(message: message, style: .success)
    }

    func showProgressToast(message: String) {
        presentToast(message: message, style: .progress)
    }

    func showFailureToast(message: String) {
        presentToast(message: message, style: .failure)
    }

    func showReplyPublishedToast(message: String, lastPageLoaded: Bool) {
        // 末页已在列表里且离底部不到一屏：稍后的刷新就会把新评论带出来，不用跳。
        // 只看楼主时列表里看不到自己的新评论，仍给出前往末页的入口。
        if lastPageLoaded, authorFilter == nil,
           collectionList.distanceToEnd <= collectionList.view.bounds.height {
            presentToast(message: message, style: .success)
            return
        }
        // 可操作的提示多留一会儿；VoiceOver 用户需要时间聚焦再激活。
        let duration: TimeInterval = UIAccessibility.isVoiceOverRunning ? 12 : 7
        presentToast(
            message: NSLocalizedString("reply-published-go-last-page", tableName: "DetailPrototype", comment: ""),
            style: .success,
            duration: duration,
            actionHint: NSLocalizedString("reply-published-go-last-page-hint", tableName: "DetailPrototype", comment: "")
        ) { [weak self] in
            self?.goToLatestReply(lastPageLoaded: lastPageLoaded)
        }
    }

    /// 跳页进行中的提示，加载结束（成功、失败或取消）时由 hideLoading 收起。
    func showPageJumpToast(page: Int) {
        let format = NSLocalizedString("reply-page-loading", tableName: "DetailPrototype", comment: "")
        showPageJumpToast(message: String.localizedStringWithFormat(format, page))
    }

    func showPageJumpToast(message: String) {
        presentToast(message: message, style: .progress, autoHides: false)
        isPageJumpToastVisible = true
    }

    @objc
    func toastTapped() {
        // 只响应一次：先取走操作，避免收起动画期间重复点击。
        guard let action = toastAction else { return }
        toastAction = nil
        action()
    }

    /// 图标与全局 BottomToast 一致：成功绿勾、失败橙色感叹号、进行中不显示图标。
    private func presentToast(
        message: String,
        style: BottomToast.Style,
        autoHides: Bool = true,
        duration: TimeInterval = 2,
        actionHint: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastHideWorkItem?.cancel()
        isPageJumpToastVisible = false
        toastAction = action
        configureToastAction(message: message, hint: actionHint, hasAction: action != nil)
        toastLabel.text = message
        // 三种提示共用一个图标视图，每次都要重设图标和颜色
        let showsIcon = style != .progress
        if showsIcon {
            toastIconView.image = style.image
            toastIconView.tintColor = style.tintColor
        }
        // 收起图标后左右留白与右侧一致
        toastIconView.isHidden = !showsIcon
        toastIconWidthConstraint.constant = showsIcon ? 18 : 0
        toastLabelLeadingConstraint.constant = showsIcon ? 8 : 2
        toastContainerView.isHidden = false
        toastContainerView.alpha = 0
        toastContainerView.transform = CGAffineTransform(translationX: 0, y: 8)

        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.toastContainerView.alpha = 1
            self.toastContainerView.transform = .identity
        }

        guard autoHides else { return }
        let workItem = DispatchWorkItem { [weak self] in
            self?.dismissToast()
        }
        toastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private func configureToastAction(message: String, hint: String?, hasAction: Bool) {
        toastChevronView.isHidden = !hasAction
        toastChevronWidthConstraint.constant = hasAction ? 8 : 0
        // 有箭头时文字与箭头间留 6pt；没有时整体右边距保持 14pt
        toastLabelTrailingConstraint.constant = hasAction ? -6 : -2
        toastMinimumHeightConstraint.isActive = hasAction
        // 普通提示不拦截点击，下方列表照常可点
        toastContainerView.isUserInteractionEnabled = hasAction
        // 可点击时整条作为一个按钮朗读，否则仍由文字自身朗读
        toastContainerView.isAccessibilityElement = hasAction
        toastContainerView.accessibilityLabel = hasAction ? message : nil
        toastContainerView.accessibilityTraits = hasAction ? .button : []
        toastContainerView.accessibilityHint = hasAction ? hint : nil
        toastContainerView.accessibilityIdentifier = hasAction ? "post-detail-toast-action" : nil
        if hasAction {
            // 页码浮层也在回复栏上方，可点击提示显示期间先收起，避免挡住箭头。
            hidePageIndicator()
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    func dismissToast() {
        toastHideWorkItem?.cancel()
        toastHideWorkItem = nil
        isPageJumpToastVisible = false
        toastAction = nil
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState]
        ) {
            self.toastContainerView.alpha = 0
            self.toastContainerView.transform = CGAffineTransform(translationX: 0, y: 8)
        } completion: { _ in
            // 收起动画期间可能已弹出新提示，此时不能把它藏掉
            guard self.toastContainerView.alpha == 0 else { return }
            self.toastContainerView.isHidden = true
            self.toastContainerView.transform = .identity
        }
    }

    func setFavoriteSubmitting(_ isSubmitting: Bool) {
        guard isSubmitting else { return }
        showProgressToast(message: AppL10n.text("正在处理"))
    }

    func render(detail: PostDetail) {
        ownerPinnedCommentIDs = detail.ownerPinnedCommentIDs
        title = nil
        loginButton.isHidden = true
        showsReplyEntry = detail.isRestricted == false
        if currentHeaderContent?.postID != detail.id || detail.isRestricted { authorFilter = nil }
        resetAuthorFilterAutoLoad()
        // 后续页解析出的正文可能是该页第一楼，已有主楼时沿用，避免把回复当成主楼。
        let previousHeader = detail.page > 1 && !detail.isRestricted && currentHeaderContent?.postID == detail.id
            ? currentHeaderContent : nil
        if (previousHeader?.contentHTML ?? "").isEmpty {
            collectionList.headerSource = .init(post: detail)
            configureHeader(.init(detail: detail, fallback: previousHeader))
        }
        if displayMode == .skeleton || (pendingPageJumpScroll && pendingInitialAnchorID != nil) {
            collectionList.coverUntilSettled(timeout: initialContentRevealTimeout)
        }
        displayMode = .content
        hasRenderedDetailContent = true
        currentPage = max(1, detail.page)
        // 记住的页已不存在、退回第 1 页时，进入提示、复制和分享的链接都改用实际打开的页。
        if tracksReadLaterPage, !hasJumpedCommentPage, currentPage < openedPage { openedPage = currentPage }
        comments = detail.comments
        loadedCommentPageRanges = [currentPage: 0..<comments.count]
        pagination = detail.pagination
        collectionList.resetPagination()
        collectionList.reload()
        updateLoadMoreCommentsFooter()
        updateReplyButtonVisibility()
        if pendingPageJumpScroll {
            pendingPageJumpScroll = false
            if pendingPageJumpScrollsToEnd {
                pendingPageJumpScrollsToEnd = false
                // 图片和签名加载慢于首屏正文，校准时间比首屏遮盖更长
                collectionList.scrollToEndUntilSettled(timeout: 1.5)
            } else {
                collectionList.scroll(to: currentPage == 1 ? 0 : pageCompletionScrollRow(), position: .top)
            }
        }
        consumeInitialAnchorIfNeeded()
        if authorFilter != nil { scheduleAuthorFilterAutoLoadIfNeeded(newMatchCount: authorFilterMatchedCount) }
    }

    func appendCommentPage(detail: PostDetail) {
        guard hasRenderedDetailContent, !detail.isRestricted else {
            render(detail: detail)
            return
        }
        if loadedCommentPageRanges[detail.page] != nil {
            refreshCurrentCommentPage(detail: detail)
            return
        }
        let previouslyShowedPagination = showsInlineReplyPagination
        let pinMenuChanged = ownerPinnedCommentIDs != detail.ownerPinnedCommentIDs
        ownerPinnedCommentIDs = detail.ownerPinnedCommentIDs
        let oldCommentCount = comments.count
        let oldAuthorFilterBannerText = authorFilterBannerText
        currentPage = max(currentPage, detail.page)
        pagination = detail.pagination
        comments.append(contentsOf: detail.comments)
        loadedCommentPageRanges[detail.page] = oldCommentCount..<comments.count
        if previouslyShowedPagination != showsInlineReplyPagination {
            collectionList.reload(refresh: false)
        } else {
            collectionList.appendComments(in: oldCommentCount..<comments.count, pageNumber: detail.page,
                                          bannerChanged: oldAuthorFilterBannerText != authorFilterBannerText)
        }
        if pinMenuChanged { collectionList.refreshReplyActions() }
        updateLoadMoreCommentsFooter()
        updateReplyButtonVisibility()
        if let authorFilter { scheduleAuthorFilterAutoLoadIfNeeded(newMatchCount: detail.comments.filter(authorFilter.matches).count) }
    }

    func refreshCurrentCommentPage(detail: PostDetail) {
        let pinMenuChanged = ownerPinnedCommentIDs != detail.ownerPinnedCommentIDs
        ownerPinnedCommentIDs = detail.ownerPinnedCommentIDs
        guard hasRenderedDetailContent, !detail.isRestricted,
              let oldRange = loadedCommentPageRanges[detail.page],
              oldRange.lowerBound >= 0,
              oldRange.upperBound <= comments.count else {
            render(detail: detail)
            return
        }
        let delta = detail.comments.count - oldRange.count
        let previous = Dictionary(comments[oldRange].map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        comments.replaceSubrange(oldRange, with: detail.comments)
        loadedCommentPageRanges[detail.page] = oldRange.lowerBound..<(oldRange.lowerBound + detail.comments.count)
        shiftLoadedCommentPageRanges(after: detail.page, delta: delta)
        if detail.page == currentPage { pagination = detail.pagination }
        // 只重配内容有变化的楼层：全量重配会清空正文和签名再异步回填，高度先缩后涨，把底部位置顶回去。
        collectionList.reload(refresh: false)
        for comment in detail.comments where previous[comment.id].map({ $0 != comment }) == true {
            collectionList.refresh(commentID: comment.id)
        }
        if pinMenuChanged { collectionList.refreshReplyActions() }
        updateLoadMoreCommentsFooter()
        // 点了「前往末页」后回复刷新才回来：新评论追加在底部，用户没拖走就再贴一次底。
        if let deadline = replyRefreshEndPinDeadline {
            replyRefreshEndPinDeadline = nil
            if deadline > Date(), collectionList.distanceToEnd <= collectionList.view.bounds.height {
                collectionList.scrollToEndUntilSettled(timeout: 1.5)
            }
        }
    }

    func updateAuthorRiskWarning(postID: String, isVisible: Bool) {
        if let currentHeaderContent, currentHeaderContent.postID != postID { return }
        let wasVisible = authorRiskWarningPostID == postID
        authorRiskWarningPostID = isVisible ? postID : nil
        guard wasVisible != isVisible, isViewLoaded, displayMode == .content else { return }
        collectionList.refreshHeader()
    }

    func updatePostReactions(detail: PostDetail) {
        guard hasRenderedDetailContent, var header = currentHeaderContent, header.postID == detail.id else {
            render(detail: detail)
            return
        }
        header.updateReactions(from: detail)
        currentHeaderContent = header
        collectionList.refreshReactions()
    }

    func updateCommentLike(commentID: String, count: Int?, isClicked: Bool) {
        for index in comments.indices where comments[index].id == commentID {
            comments[index] = comments[index].updatingLikeReaction(count: count, isClicked: isClicked)
        }
        collectionList.refreshReactions(commentID: commentID)
    }

    func updateCommentChickenLeg(commentID: String, count: Int?, isClicked: Bool) {
        for index in comments.indices where comments[index].id == commentID {
            comments[index] = comments[index].updatingChickenLegReaction(count: count, isClicked: isClicked)
        }
        collectionList.refreshReactions(commentID: commentID)
    }

    func updateCommentOppose(commentID: String, count: Int?, isClicked: Bool) {
        for index in comments.indices where comments[index].id == commentID {
            comments[index] = comments[index].updatingOpposeReaction(count: count, isClicked: isClicked)
        }
        collectionList.refreshReactions(commentID: commentID)
    }

    func setReplySubmitting(_ isSubmitting: Bool) {
        let startedAt = Date()
        AppLog.info(.postDetail, "View 设置回复发送按钮 loading 开始: isSubmitting=\(isSubmitting), oldButtonEnabled=\(inlineReplySendButton.isEnabled), oldInteraction=\(inlineReplySendButton.isUserInteractionEnabled), oldEditorEditable=\(replyTextView.isEditable)")
        var configuration = inlineReplySendButton.configuration ?? UIButton.Configuration.plain()
        configuration.showsActivityIndicator = isSubmitting
        configuration.image = nil
        configuration.title = isSubmitting ? nil : AppL10n.text("发送")
        configuration.baseForegroundColor = PostDetailReplySendButtonStyle.foregroundColor
        configuration.background.backgroundColor = PostDetailReplySendButtonStyle.backgroundColor
        configuration.setTitleFont(PostDetailReplySendButtonStyle.font)
        configuration.activityIndicatorColorTransformer = PostDetailReplySendButtonStyle.activityIndicatorColorTransformer
        inlineReplySendButton.configuration = configuration
        inlineReplySendButton.accessibilityLabel = isSubmitting ? AppL10n.text("正在发送评论") : AppL10n.text("发送")
        replyTextView.isEditable = !isSubmitting
        updateReplyEditorSize()
        inlineReplySendButton.isEnabled = true
        inlineReplySendButton.isUserInteractionEnabled = !isSubmitting
        setReplyContextControlsEnabled(!isSubmitting)
        inlineReplySendButton.alpha = 1
        AppLog.info(.postDetail, "View 设置回复发送按钮 loading 完成: isSubmitting=\(isSubmitting), showsActivityIndicator=\(configuration.showsActivityIndicator), buttonEnabled=\(inlineReplySendButton.isEnabled), interaction=\(inlineReplySendButton.isUserInteractionEnabled), editorEditable=\(replyTextView.isEditable), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
    }

    func renderLoginRequired(message: String) {
        ownerPinnedCommentIDs = nil
        title = nil
        loginButton.isHidden = false
        showsReplyEntry = false
        replyComposerMode = .plain
        updateReplyContext(for: .plain)
        dismissReplyEditor()
        updateReplyButtonVisibility()
        hasRenderedDetailContent = true
        displayMode = .content
        let existing = currentHeaderContent
        let headerContent = PostDetailHeaderContent(
            postID: existing?.postID ?? "login-required",
            title: existing?.title ?? AppL10n.text("需要登录"),
            authorName: existing?.authorName ?? "NodeSeek",
            avatarURL: existing?.avatarURL,
            metadataText: existing?.metadataText,
            contentHTML: message
        )
        configureHeader(headerContent)
        authorFilter = nil
        resetAuthorFilterAutoLoad()
        pagination = nil
        comments = []
        loadedCommentPageRanges.removeAll()
        collectionList.headerSource = .init(html: message, visibleMarkdown: nil)
        collectionList.invalidate()
        updateLoadMoreCommentsFooter()
    }

    func finishReplySubmission() {
        replyTextView.text = nil
        replyComposerMode = .plain
        updateReplyContext(for: .plain)
        dismissReplyEditor()
    }
}

private extension PostDetailViewController {
    func shiftLoadedCommentPageRanges(after page: Int, delta: Int) {
        guard delta != 0 else { return }
        for key in loadedCommentPageRanges.keys where key > page {
            guard let range = loadedCommentPageRanges[key] else { continue }
            loadedCommentPageRanges[key] = (range.lowerBound + delta)..<(range.upperBound + delta)
        }
    }
}

extension PostDetailViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UITapGestureRecognizer else { return true }
        guard let touchedView = touch.view else { return true }
        if touchedView.isDescendant(of: collectionList.view) { return false }
        // 可点击提示由自身手势处理，空白收键盘手势不能抢走这次点击
        if touchedView.isDescendant(of: toastContainerView) { return false }
        return touchedView.isDescendant(of: replyEditorContainer) == false
    }
}
