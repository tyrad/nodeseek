//
//  PostDetailViewController+PageJump.swift
//  nodeseek
//

import UIKit

extension PostDetailViewController {
    private enum PageIndicatorLayout {
        static let trailingInset: CGFloat = 16
        static let bottomInset: CGFloat = 12
        static let collapsedSpacing: CGFloat = 10
        static let hideDelay: TimeInterval = 1.5
    }

    func configurePageIndicator() {
        pageIndicatorButton.addTarget(self, action: #selector(pageIndicatorTapped), for: .touchUpInside)
        view.addSubview(pageIndicatorButton)
        pageIndicatorExpandedConstraints = [
            pageIndicatorButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -PageIndicatorLayout.trailingInset
            ),
            pageIndicatorButton.bottomAnchor.constraint(
                equalTo: replyBarView.topAnchor,
                constant: -PageIndicatorLayout.bottomInset
            )
        ]
        // 评论栏收成小圆钮时，页码贴到圆钮左侧，底部不再空出一块。
        pageIndicatorCollapsedConstraints = [
            pageIndicatorButton.trailingAnchor.constraint(
                equalTo: replyBarView.capsuleView.leadingAnchor,
                constant: -PageIndicatorLayout.collapsedSpacing
            ),
            pageIndicatorButton.centerYAnchor.constraint(equalTo: replyBarView.capsuleView.centerYAnchor)
        ]
        NSLayoutConstraint.activate(pageIndicatorExpandedConstraints)
    }

    func updatePageIndicatorPlacement(replyBarCollapsed: Bool) {
        if replyBarCollapsed {
            NSLayoutConstraint.deactivate(pageIndicatorExpandedConstraints)
            NSLayoutConstraint.activate(pageIndicatorCollapsedConstraints)
        } else {
            NSLayoutConstraint.deactivate(pageIndicatorCollapsedConstraints)
            NSLayoutConstraint.activate(pageIndicatorExpandedConstraints)
        }
    }

    /// 总页数取分页条里最大的页码；站点分页条会省略中间页，但总会给出最后一页。
    var totalCommentPages: Int {
        guard let pagination else { return 1 }
        let maxItemPage = pagination.items.map(\.page).max() ?? 1
        return max(maxItemPage, pagination.nextPage ?? 1, currentPage)
    }

    /// 平时按首条可见评论定位，滚到底部时按末条可见评论定位。
    var visibleCommentPage: Int {
        let firstLoadedPage = loadedCommentPageRanges.keys.min() ?? currentPage
        guard isViewLoaded else { return firstLoadedPage }
        let rows = collectionList.rows
        let list = collectionList.view
        let endY = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
        let atEnd = pagination?.nextPage == nil && endY > -list.adjustedContentInset.top && list.contentOffset.y >= endY - 1
        let visibleRows = list.indexPathsForVisibleItems.map(\.row).sorted(by: atEnd ? (>) : (<))
        for row in visibleRows where row < rows.count {
            guard case .comment(let commentIndex) = rows[row] else { continue }
            if let page = loadedCommentPageRanges.first(where: { $0.value.contains(commentIndex) })?.key {
                return page
            }
        }
        return firstLoadedPage
    }

    private var canShowPageIndicator: Bool {
        displayMode == .content
            && totalCommentPages > 1
            && replyEditorContainer.isHidden
            && presentedViewController == nil
            && toastAction == nil
    }

    func hidePageIndicator() {
        pageIndicatorHideWorkItem?.cancel()
        setPageIndicatorVisible(false)
    }

    func showPageIndicatorWhileScrolling() {
        pageIndicatorHideWorkItem?.cancel()
        guard canShowPageIndicator else {
            setPageIndicatorVisible(false)
            return
        }
        let page = visibleCommentPage
        let total = totalCommentPages
        let title = "\(page) / \(total)"
        if pageIndicatorButton.configuration?.title != title {
            pageIndicatorButton.configuration?.title = title
            pageIndicatorButton.accessibilityLabel = AppL10n.format("第 %1$@ 页，共 %2$@ 页", page, total)
            pageIndicatorButton.accessibilityHint = AppL10n.text("打开页码面板跳页")
        }
        setPageIndicatorVisible(true)
    }

    func schedulePageIndicatorHide() {
        pageIndicatorHideWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.setPageIndicatorVisible(false)
        }
        pageIndicatorHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + PageIndicatorLayout.hideDelay, execute: workItem)
    }

    private func setPageIndicatorVisible(_ isVisible: Bool) {
        let isShowing = pageIndicatorButton.isHidden == false && pageIndicatorButton.alpha > 0
        guard isShowing != isVisible else { return }
        if isVisible {
            view.bringSubviewToFront(pageIndicatorButton)
            pageIndicatorButton.isHidden = false
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.pageIndicatorButton.alpha = isVisible ? 1 : 0
        } completion: { _ in
            if self.pageIndicatorButton.alpha == 0 {
                self.pageIndicatorButton.isHidden = true
            }
        }
    }

    @objc
    func pageIndicatorTapped() {
        pageIndicatorHideWorkItem?.cancel()
        setPageIndicatorVisible(false)
        presentPagePicker()
    }

    func presentPagePicker() {
        guard totalCommentPages > 1 else { return }
        let picker = PostDetailPagePickerViewController(
            totalPages: totalCommentPages,
            currentPage: visibleCommentPage,
            loadedPages: Set(loadedCommentPageRanges.keys),
            exitsAuthorFilter: authorFilter != nil
        ) { [weak self] page in
            self?.jumpToCommentPage(page)
        }
        present(picker, animated: true)
    }

    func jumpToCommentPage(_ page: Int, anchorID: String? = nil) {
        AppLog.info(.postDetail, "页码面板选中: page=\(page), visiblePage=\(visibleCommentPage), total=\(totalCommentPages)")
        pendingInitialAnchorID = anchorID
        prepareCommentPageJump()
        showPageJumpToast(page: page)
        presenter.didSelectCommentPage(page)
    }

    /// 发评论后从提示前往末页：末页已在列表里就直接滚到底，否则加载末页并停在底部。
    /// lastPageLoaded 沿用 Presenter 按站点分页判定的结果，列表分页条再确认一次。
    func goToLatestReply(lastPageLoaded: Bool) {
        if lastPageLoaded, pagination?.nextPage == nil, authorFilter == nil, displayMode == .content {
            AppLog.info(.postDetail, "提示中点击前往末页: 末页已加载，直接滚到底")
            dismissToast()
            replyRefreshEndPinDeadline = Date().addingTimeInterval(5)
            collectionList.scrollToEndUntilSettled(timeout: 1.5)
            return
        }
        jumpToLastCommentPage()
    }

    private func jumpToLastCommentPage() {
        AppLog.info(.postDetail, "提示中点击前往末页: visiblePage=\(visibleCommentPage), total=\(totalCommentPages)")
        pendingInitialAnchorID = nil
        prepareCommentPageJump()
        pendingPageJumpScrollsToEnd = true
        showPageJumpToast(message: NSLocalizedString("last-page-loading", tableName: "DetailPrototype", comment: ""))
        presenter.didTapJumpToLastCommentPage()
    }

    func reloadAfterCommentPin() {
        ownerPinnedCommentIDs = nil
        collectionList.refreshReplyActions()
        pendingInitialAnchorID = nil
        prepareCommentPageJump()
        presenter.reloadAfterCommentPin()
    }

    private func prepareCommentPageJump() {
        let oldRowCount = detailRows.count
        let clearsAuthorFilter = authorFilter != nil
        // 筛选结果只覆盖已加载的页，跳页后已加载范围被清空，直接退出只看楼主更直观。
        if clearsAuthorFilter {
            authorFilter = nil
            resetAuthorFilterAutoLoad()
        }
        hasJumpedCommentPage = true
        pendingPageJumpScrollsToEnd = false
        // 行变了要立刻刷新，否则跳页结果回来前表格和数据源对不上。
        if clearsAuthorFilter || detailRows.count != oldRowCount {
            reloadTableData()
        }
        pendingPageJumpScroll = true
    }
}
