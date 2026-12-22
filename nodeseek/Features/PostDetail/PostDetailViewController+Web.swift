//
//  PostDetailViewController+Web.swift
//  nodeseek
//
//  Created by Codex on 2026/4/30.
//

import SafariServices
import UIKit

private extension Comment {
    var isOriginalFloor: Bool { !isPinnedCopy && !isHot }
}

extension PostDetailViewController {
    @objc
    func openInBrowserTapped() {
        guard let targetURL = resolvedDetailURL() else {
            showError(message: AppL10n.text("当前帖子链接无效，暂时无法打开。"))
            return
        }

        if isNodeSeekHost(targetURL) {
            let webViewController = NodeSeekWebViewController(url: targetURL)
            if let navigationController {
                navigationController.pushViewController(webViewController, animated: true)
            } else {
                let navigationWrapper = UINavigationController(rootViewController: webViewController)
                present(navigationWrapper, animated: true)
            }
            return
        }

        let safariViewController = SFSafariViewController(url: targetURL)
        present(safariViewController, animated: true)
    }

    func shareCurrentPost(sourceItem: UIBarButtonItem?) {
        guard let targetURL = resolvedDetailURL() else {
            showError(message: AppL10n.text("当前帖子链接无效，暂时无法分享。"))
            return
        }

        let activityViewController = UIActivityViewController(activityItems: [targetURL], applicationActivities: nil)
        activityViewController.popoverPresentationController?.barButtonItem = sourceItem
        present(activityViewController, animated: true)
    }

    func copyCurrentPostLink() {
        guard let targetURL = resolvedDetailURL() else {
            showError(message: AppL10n.text("当前帖子链接无效，暂时无法复制。"))
            return
        }

        pasteboardStringWriter(targetURL.absoluteString)
        showToast(message: AppL10n.text("已复制链接"))
    }

    func handleContentLinkTap(_ url: URL, floor: Int? = nil) {
        if handleLoadedCommentAnchorIfNeeded(for: url) {
            return
        }

        guard let destination = PostDetailLinkResolver.destination(
            for: url,
            baseURL: baseURL,
            currentPostID: currentHeaderContent?.postID,
            currentPage: currentPage
        ) else { return }

        switch destination {
        case .stardust(let receipt):
            guard let postID = currentHeaderContent?.postID else { return }
            let page = floor.map(CommentComposerContentBuilder.commentPage(forFloor:)) ?? currentPage
            let postURL = NodeSeekSite.postURL(id: postID, page: page)
            showDetailDestination(StardustPaymentViewController(postURL: postURL, receipt: receipt))
        case .vote(let id):
            showDetailDestination(VoteViewController(voteID: id))
        case .currentPageAnchor(let anchorID):
            scrollToCurrentPageAnchor(anchorID)
        case .nativePost(let postID, let page, let url):
            let post = PostSummary(
                id: postID,
                title: AppL10n.format("帖子 #%@", postID),
                url: url,
                authorName: "",
                nodeName: nil,
                replyCount: 0,
                lastActivityText: nil
            )
            let viewController = PostDetailRouter.createModule(
                post: post,
                page: page,
                initialAnchorID: NodeSeekPostRouteResolver.route(for: url, baseURL: baseURL)?.anchorID
            )
            showDetailDestination(viewController)
        case .directMessage(let peerID):
            DirectMessageRouter.open(peerID: peerID, name: nil, from: self)
        case .userProfile(let url):
            openUserInfo(profileURL: url)
        case .memberName(let name, let url):
            openMember(named: name, fallbackURL: url)
        case .web(let url):
            let webViewController = NodeSeekWebViewController(url: url)
            showDetailDestination(webViewController)
        case .safari(let url):
            present(SFSafariViewController(url: url), animated: true)
        case .externalApp(let url):
            UIApplication.shared.open(url, options: [:]) { [weak self] success in
                guard success == false else { return }
                DispatchQueue.main.async {
                    self?.showError(message: AppL10n.text("无法打开这个链接。"))
                }
            }
        }
    }

    func handleSignatureLinkCandidatesTap(_ candidates: [DetailLinkCandidate]) {
        let uniqueCandidates = Self.uniqueLinkCandidates(candidates)
        guard uniqueCandidates.count > 1 else {
            if let url = uniqueCandidates.first?.url {
                handleContentLinkTap(url)
            }
            return
        }

        let sheet = LinkSelectionSheetViewController(
            candidates: uniqueCandidates,
            presentingTraits: traitCollection,
            onSelect: { [weak self] url in
                self?.handleContentLinkTap(url)
            }
        )
        present(sheet, animated: true)
    }

    static func uniqueLinkCandidates(_ candidates: [DetailLinkCandidate]) -> [DetailLinkCandidate] {
        var uniqueCandidates: [DetailLinkCandidate] = []
        for candidate in candidates {
            guard uniqueCandidates.contains(candidate) == false else { continue }
            uniqueCandidates.append(candidate)
        }
        return uniqueCandidates
    }

    func handleLoadedCommentAnchorIfNeeded(for url: URL) -> Bool {
        guard let anchorID = currentPostCommentAnchorID(from: url),
              anchorID != "0",
              let (comment, indexPath) = loadedCommentLocation(matching: anchorID) else {
            return false
        }

        // 只有热评或置顶副本时允许阅读，但不能把副本当作原楼层定位。
        if comment.isOriginalFloor && isLoadedCommentVisible(anchorID: anchorID, indexPath: indexPath) {
            scrollToCurrentPageAnchor(anchorID, at: indexPath)
            return true
        }

        presentLoadedCommentPreview(comment: comment, anchorID: anchorID)
        return true
    }

    private func currentPostCommentAnchorID(from url: URL) -> String? {
        guard let resolvedURL = URL(string: url.relativeString, relativeTo: baseURL)?.absoluteURL,
              isNodeSeekHost(resolvedURL),
              let anchorID = normalizedAnchorID(from: resolvedURL),
              anchorID.isEmpty == false else {
            return nil
        }

        if resolvedURL.path.isEmpty || resolvedURL.path == "/" {
            return anchorID
        }

        guard let currentPostID = currentHeaderContent?.postID,
              let route = NodeSeekPostRouteResolver.route(for: resolvedURL, baseURL: baseURL),
              route.postID == currentPostID else {
            return nil
        }
        return route.anchorID
    }

    func revealOriginalFloor(_ floor: Int) {
        let anchor = String(floor)
        let page = CommentComposerContentBuilder.commentPage(forFloor: floor)
        if loadedCommentPageRanges[page] != nil,
           let (comment, _) = loadedCommentLocation(matching: anchor), comment.isOriginalFloor {
            collectionList.coverUntilSettled(timeout: initialContentRevealTimeout)
            scrollToCurrentPageAnchor(anchor)
        } else {
            jumpToCommentPage(page, anchorID: anchor)
        }
    }

    private func loadedCommentLocation(matching anchorID: String) -> (Comment, IndexPath)? {
        let target = normalizedAnchorText(anchorID)
        guard !target.isEmpty else { return nil }
        var match: (Comment, IndexPath)?
        for (row, detailRow) in detailRows.enumerated() {
            guard case .comment(let index) = detailRow else { continue }
            let comment = comments[index]
            guard normalizedAnchorText(comment.anchorID) == target || normalizedAnchorText(comment.floorText) == target else { continue }
            let location = (comment, IndexPath(row: row, section: 0))
            // 首页置顶副本也可能没有热评标记。续页后的同楼普通回复才处在连续的阅读位置。
            if comment.isOriginalFloor {
                match = location
            } else if match == nil {
                match = location
            }
        }
        return match
    }

    private func isLoadedCommentVisible(anchorID: String, indexPath: IndexPath) -> Bool {
        #if DEBUG
        if let testVisibleAnchorIDs {
            return testVisibleAnchorIDs.contains(normalizedAnchorText(anchorID))
        }
        #endif
        return collectionList.view.indexPathsForVisibleItems.contains(indexPath)
    }

    private func presentLoadedCommentPreview(comment: Comment, anchorID: String) {
        #if DEBUG
        testPresentedLoadedCommentID = comment.id
        testHighlightedAnchorID = nil
        testPresentedPreviewUsesCommentCellRendering = true
        testPresentedPreviewKeepsCloseButtonOutsideContent = true
        testPresentedPreviewUsesBottomSheet = true
        testPresentedPreviewShowsFullPostButton = wasOpenedFromInitialAnchor
        #endif
        let previewController = LoadedCommentPreviewViewController(
            comment: comment,
            baseURL: baseURL,
            showsFullPostButton: wasOpenedFromInitialAnchor,
            onOpenFullPost: { [weak self] in
                self?.openFullPostFromFloorPreview()
            },
            onReveal: comment.isOriginalFloor ? { [weak self, commentID = comment.id] in
                self?.dismiss(animated: true) {
                    // 收起预览期间可能刷新或筛选过列表，楼号相同也可能只剩副本。
                    guard let self, let (current, path) = self.loadedCommentLocation(matching: anchorID),
                          current.isOriginalFloor, current.id == commentID else { return }
                    self.scrollToCurrentPageAnchor(anchorID, at: path)
                }
            } : nil
        )
        let preferredSize = LoadedCommentPreviewViewController.preferredSize(
            comment: comment,
            containerSize: view.bounds.size,
            showsFooter: previewController.showsFooter
        )
        previewController.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
        previewController.modalPresentationStyle = .pageSheet
        previewController.preferredContentSize = preferredSize
        #if DEBUG
        testPresentedPreviewPreferredHeight = preferredSize.height
        #endif
        if let sheet = previewController.sheetPresentationController {
            let detentID = UISheetPresentationController.Detent.Identifier("floor-preview")
            if #available(iOS 16.0, *) {
                sheet.detents = [
                    .custom(identifier: detentID) { [weak previewController] _ in
                        previewController?.preferredContentSize.height ?? preferredSize.height
                    }
                ]
                sheet.selectedDetentIdentifier = detentID
            } else {
                sheet.detents = [.medium(), .large()]
                sheet.selectedDetentIdentifier = .medium
            }
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.preferredCornerRadius = 18
        }
        present(previewController, animated: true)
    }

    private func openFullPostFromBeginning() {
        guard let header = currentHeaderContent else { return }
        let page = 1
        #if DEBUG
        testOpenedFullPostPage = page
        testOpenedFullPostAnchorWasNil = true
        #endif
        let post = PostSummary(
            id: header.postID,
            title: header.title,
            url: NodeSeekSite.postURL(id: header.postID, page: page),
            authorName: header.authorName,
            nodeName: nil,
            replyCount: 0,
            lastActivityText: header.metadataText,
            avatarURL: header.avatarURL
        )
        let viewController = PostDetailRouter.createModule(
            post: post,
            page: page,
            initialAnchorID: nil
        )
        if presentedViewController != nil {
            dismiss(animated: true) { [weak self] in
                self?.showDetailDestination(viewController)
            }
        } else {
            showDetailDestination(viewController)
        }
    }

    private func openFullPostFromFloorPreview() {
        guard wasOpenedFromInitialAnchor else { return }
        openFullPostFromBeginning()
    }

    /// 提示行显示的起始页：跳页前是进入时的页码，跳页后是当前已加载的第一页。
    var entryHintPage: Int {
        guard hasJumpedCommentPage else { return initialPage }
        return loadedCommentPageRanges.keys.min() ?? currentPage
    }

    var shouldShowInitialPageHint: Bool {
        entryHintPage > 1
    }

    func openFullPostFromEntryHint() {
        guard shouldShowInitialPageHint else { return }
        if hasJumpedCommentPage {
            jumpToCommentPage(1)
            return
        }
        openFullPostFromBeginning()
    }

    func openUserInfo(profileURL: URL) {
        let viewController = UserProfileRouter.makeViewController(profileURL: profileURL)
        showDetailDestination(viewController)
    }

    /// 本页楼主或回复者里有同名用户时直接用其主页链接；否则按名字查 uid，查不到再打开网页。
    func openMember(named name: String, fallbackURL: URL) {
        let authors = [(currentHeaderContent?.authorName, currentHeaderContent?.authorProfileURL)]
            + comments.map { ($0.authorName, $0.authorProfileURL) }
        // 只认最后一次点击：之前还在查的名字作废，晚到的结果不再打开页面。
        memberLookupTask?.cancel()
        memberLookupTask = nil
        if let url = authors.first(where: { $0.0?.caseInsensitiveCompare(name) == .orderedSame && $0.1.flatMap(UserProfileRouter.nativeUID) != nil })?.1 {
            openUserInfo(profileURL: url)
            return
        }
        let finder = memberFinder
        memberLookupTask = Task { [weak self] in
            let records = try? await finder.findMembers(keyword: name)
            guard let self, !Task.isCancelled else { return }
            memberLookupTask = nil
            // 查询期间用户已离开详情页或打开了别的页面，就不再跳转。
            guard (navigationController?.topViewController ?? self) === self, presentedViewController == nil else { return }
            // 搜索是模糊匹配，只认名字完全相同（忽略大小写）的那一位。
            if let uid = records?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.uid {
                showDetailDestination(UserProfileViewController(uid: uid))
            } else {
                showDetailDestination(NodeSeekWebViewController(url: fallbackURL))
            }
        }
    }

    func consumeInitialAnchorIfNeeded() {
        guard let anchorID = pendingInitialAnchorID else { return }
        pendingInitialAnchorID = nil
        DispatchQueue.main.async { [weak self] in
            self?.scrollToCurrentPageAnchor(anchorID)
        }
    }

    func scrollToCurrentPageAnchor(_ anchorID: String) {
        guard let indexPath = indexPathForCurrentPageAnchor(anchorID) else { return }
        scrollToCurrentPageAnchor(anchorID, at: indexPath)
    }

    private func scrollToCurrentPageAnchor(_ anchorID: String, at indexPath: IndexPath) {
        guard displayMode == .content else { return }

        #if DEBUG
        testHighlightedAnchorID = normalizedAnchorText(anchorID)
        testPresentedLoadedCommentID = nil
        #endif
        collectionList.scrollToAnchor(at: indexPath.row)
    }

    func indexPathForCurrentPageAnchor(_ anchorID: String) -> IndexPath? {
        if let (_, path) = loadedCommentLocation(matching: anchorID) {
            return path
        }

        guard anchorID == "0", currentHeaderContent != nil,
              let row = detailRows.firstIndex(where: { if case .header = $0 { return true }; return false }) else {
            return nil
        }
        return IndexPath(row: row, section: 0)
    }

    #if DEBUG
    func testCurrentPageAnchorRow(for anchorID: String) -> Int? {
        indexPathForCurrentPageAnchor(anchorID)?.row
    }
    #endif

    func showDetailDestination(_ viewController: UIViewController) {
        if let navigationController {
            navigationController.pushViewController(viewController, animated: true)
        } else {
            present(UINavigationController(rootViewController: viewController), animated: true)
        }
    }

    func resolvedDetailURL() -> URL? {
        if let postID = currentHeaderContent?.postID, postID.isEmpty == false {
            return NodeSeekSite.postURL(id: postID, page: initialPage)
        }

        return sourcePostURL
    }

    func isNodeSeekHost(_ url: URL) -> Bool {
        NodeSeekSite.isNodeSeekHost(url)
    }

    #if DEBUG
    func testOpenFullPostFromFloorPreview() {
        openFullPostFromFloorPreview()
    }
    #endif

    private func normalizedAnchorID(from url: URL) -> String? {
        guard let fragment = url.fragment?.removingPercentEncoding else { return nil }
        return normalizedAnchorText(fragment)
    }

    private func normalizedAnchorText(_ text: String?) -> String {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.isEmpty == false else {
            return ""
        }
        while text.hasPrefix("#") {
            text.removeFirst()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
