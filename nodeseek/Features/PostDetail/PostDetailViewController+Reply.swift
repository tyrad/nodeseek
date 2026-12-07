//
//  PostDetailViewController+Reply.swift
//  nodeseek
//
//  Created by Codex on 2026/4/30.
//

import UIKit

extension PostDetailViewController {
    @objc
    func replyButtonTapped() {
        AppLog.info(.postDetail, "回复入口点击: source=floatingReplyButton, editorHidden=\(replyEditorContainer.isHidden), displayMode=\(displayMode), showsReplyEntry=\(showsReplyEntry)")
        ensureNodeSeekLoggedIn(context: "openReplyEditor", allowCachedLogin: true) { [weak self] in
            AppLog.info(.postDetail, "回复入口登录检查完成，准备展示编辑器")
            self?.presentCommentEditor()
        }
    }

    @objc
    func dismissKeyboardFromBackgroundTap(_ recognizer: UITapGestureRecognizer) {
        view.endEditing(true)
    }

    @objc
    func keyboardWillChangeFrame(_ notification: Notification) {
        animateKeyboardTransition(with: notification)
    }

    @objc
    func keyboardWillHide(_ notification: Notification) {
        animateKeyboardTransition(with: notification)
    }

    func animateKeyboardTransition(with notification: Notification) {
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
        UIView.animate(withDuration: duration) {
            self.view.layoutIfNeeded()
        }
    }

    func handleReply(to comment: Comment) {
        AppLog.info(.postDetail, "评论回复入口点击: commentID=\(comment.id), floor=\(comment.floorText ?? "nil")")
        ensureNodeSeekLoggedIn(context: "replyComment", allowCachedLogin: true) { [weak self] in
            AppLog.info(.postDetail, "评论回复入口登录检查完成: commentID=\(comment.id)")
            self?.presentReplyEditor(action: "回复", for: comment)
        }
    }

    func handleReply(toPostHeader header: PostDetailHeaderContent) {
        let comment = Comment(
            id: header.postID,
            anchorID: "0",
            authorName: header.authorName,
            isPoster: true,
            avatarURL: header.avatarURL,
            authorProfileURL: header.authorProfileURL,
            floorText: "#0",
            createdAtText: header.metadataText,
            contentHTML: header.contentHTML
        )
        AppLog.info(.postDetail, "楼主回复入口点击: postID=\(header.postID)")
        ensureNodeSeekLoggedIn(context: "replyPostHeader", allowCachedLogin: true) { [weak self] in
            AppLog.info(.postDetail, "楼主回复入口登录检查完成: postID=\(header.postID)")
            self?.presentReplyEditor(action: "回复", for: comment)
        }
    }

    func handleQuote(_ comment: Comment) {
        AppLog.info(.postDetail, "评论引用入口点击: commentID=\(comment.id), floor=\(comment.floorText ?? "nil")")
        ensureNodeSeekLoggedIn(context: "quoteComment", allowCachedLogin: true) { [weak self] in
            AppLog.info(.postDetail, "评论引用入口登录检查完成: commentID=\(comment.id)")
            self?.presentReplyEditor(action: "引用", for: comment)
        }
    }

    func updateReplyButtonVisibility() {
        let isEntryHidden = showsReplyEntry == false || displayMode != .content || replyEditorContainer.isHidden == false
        // 竖排栏时（iPhone Duo 外屏等）评论入口改放进系统侧栏，底部评论栏不再占用本就不高的屏幕。
        let isHidden = isEntryHidden || usesVerticalBar
        updateVerticalReplyBarItem(visible: isEntryHidden == false && usesVerticalBar)
        replyButton.isHidden = isHidden
        replyBarView.isHidden = isHidden
        replyBarFadeView.isHidden = isHidden || replyBarFadeView.isEnabled == false
        if isHidden {
            // 编辑器打开或页面不可评论时复位，下次出现总是完整评论栏。
            setReplyBarCollapsed(false, animated: false)
        }
        updateReplyBarDraftPreview()
        view.setNeedsLayout()
    }

    func updateVerticalReplyBarItem(visible: Bool) {
        var items = navigationItem.rightBarButtonItems ?? []
        let index = items.firstIndex { $0 === verticalReplyBarItem }
        switch (visible, index) {
        case (true, nil):
            // rightBarButtonItems 首项竖排时在最下方，靠近拇指。
            items.insert(verticalReplyBarItem, at: 0)
        case (false, let index?):
            items.remove(at: index)
        default:
            return
        }
        navigationItem.rightBarButtonItems = items
    }

    /// 收起编辑器后评论栏显示草稿首行，提醒还有未发送的内容。
    func updateReplyBarDraftPreview() {
        let draft = replyTextView.text?
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.isEmpty == false }
        replyBarView.setDraft(draft.map { String($0) })
    }

    func presentReplyEditor(mode: CommentComposerMode) {
        AppLog.info(.postDetail, "准备展示回复编辑器: showsReplyEntry=\(showsReplyEntry), displayMode=\(displayMode), replies=\(mode.replies.count), quotes=\(mode.quotes.count)")
        guard showsReplyEntry, displayMode == .content else {
            AppLog.warning(.postDetail, "跳过展示回复编辑器: showsReplyEntry=\(showsReplyEntry), displayMode=\(displayMode)")
            return
        }
        replyComposerMode = mode
        updateReplyContext(for: mode)
        replyEditorBackdrop.isHidden = false
        replyEditorContainer.isHidden = false
        updateReplyEditorSize()
        view.bringSubviewToFront(replyEditorBackdrop)
        view.bringSubviewToFront(replyEditorContainer)
        replyEditorContainer.setNeedsLayout()
        replyEditorContainer.layoutIfNeeded()
        updateReplyButtonVisibility()
        if view.window != nil {
            replyTextView.becomeFirstResponder()
            AppLog.info(.postDetail, "回复编辑器已展示并请求键盘: editorFrame=\(replyEditorContainer.frame), textLength=\(replyTextView.text?.count ?? 0)")
        } else {
            AppLog.warning(.postDetail, "回复编辑器已展示但 view.window 为空，未请求键盘")
        }
    }

    func updateReplyEditorSize() {
        guard !replyEditorContainer.isHidden else { return }
        replyPreviewButton.isEnabled = replyTextView.isEditable && Self.trimmedNonEmpty(replyTextView.text) != nil
        let width = replyTextView.bounds.width
        guard width > 0, let font = replyTextView.font else { return }
        let inset = replyTextView.textContainerInset
        let padding = inset.top + inset.bottom
        let fitted = replyTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = ceil(min(max(fitted, 2 * font.lineHeight + padding), 8 * font.lineHeight + padding))
        if replyTextHeight.constant != height { replyTextHeight.constant = height }
    }

    @objc func previewReply() {
        guard let navigationController, let text = Self.trimmedNonEmpty(replyTextView.text),
              replyTextView.isEditable else { return }
        let preview = ReplyPreviewViewController(markdown: resolvedReplyContent(from: text),
                                                 baseURL: resolvedDetailURL() ?? baseURL)
        restoreReplyFocusAfterPreview = replyTextView.isFirstResponder
        replyTextView.resignFirstResponder()
        navigationController.pushViewController(preview, animated: true)
    }

    func presentReplyEditor(action: String, for comment: Comment) {
        let mode: CommentComposerMode = action == "引用" ? .quote([comment]) : .reply([comment])
        presentReplyEditor(mode: mergedReplyComposerMode(with: mode))
    }

    func presentCommentEditor() {
        presentReplyEditor(mode: replyComposerMode)
    }

    func ensureNodeSeekLoggedIn(
        context: String = "default",
        allowCachedLogin: Bool = false,
        _ action: @escaping @MainActor () -> Void
    ) {
        checkLogin(context: context, allowCachedLogin: allowCachedLogin, afterLogin: false, action: action)
    }

    private func checkLogin(
        context: String,
        allowCachedLogin: Bool,
        afterLogin: Bool,
        action: @escaping @MainActor () -> Void
    ) {
        guard loginCheckTask == nil else { return }
        loginCheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled { loginCheckTask = nil }
            }
            if allowCachedLogin, await accountRefresher.cachedAccount()?.isLoggedIn == true {
                guard !Task.isCancelled else { return }
                action()
                refreshCachedAccountInBackground(context: context)
                return
            }

            let account = await accountRefresher.refreshIfNeeded(force: afterLogin, maxAge: afterLogin ? 0 : 60)
            guard !Task.isCancelled else { return }
            if account?.isLoggedIn == true {
                action()
            } else if afterLogin {
                showError(message: "请先登录 NodeSeek 后再继续。")
            } else {
                showToast(message: "请先登录 NodeSeek")
                LoginWebViewController.open(from: self) { [weak self] in
                    // 登录页关闭前已保存确认过的账号，直接恢复最初的操作。
                    self?.checkLogin(context: context, allowCachedLogin: true, afterLogin: true, action: action)
                }
            }
        }
    }

    func refreshCachedAccountInBackground(context: String = "default") {
        let accountRefresher = accountRefresher
        AppLog.debug(.account, "后台刷新缓存账号已调度: context=\(context)")
        Task {
            let startedAt = Date()
            _ = await accountRefresher.refreshIfNeeded(force: false, maxAge: 60)
            AppLog.debug(.account, "后台刷新缓存账号完成: context=\(context), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        }
    }

    nonisolated static func trimmedNonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func updateReplyContext(for mode: CommentComposerMode) {
        let rows = replyContextRows(for: mode)
        rebuildReplyContextRows(rows)
        if rows.isEmpty == false {
            replyContextBar.isHidden = false
            replyContextBarHeightConstraint?.constant = replyContextBarHeight(rowCount: rows.count)
        } else {
            replyContextBar.isHidden = true
            replyContextBarHeightConstraint?.constant = 0
        }
    }

    func mergedReplyComposerMode(with incomingMode: CommentComposerMode) -> CommentComposerMode {
        replyComposerMode
            .appendingReplies(incomingMode.replies)
            .appendingQuotes(incomingMode.quotes)
    }

    func replyContextRows(for mode: CommentComposerMode) -> [String] {
        replyContextRows(action: "回复", comments: mode.replies)
            + replyContextRows(action: "引用", comments: mode.quotes)
    }

    func replyContextRows(action: String, comments: [Comment]) -> [String] {
        let targetTexts = comments.map(replyContextTargetText(comment:))
            .filter { $0.isEmpty == false }
        guard targetTexts.isEmpty == false else { return [] }

        return targetTexts.map { "\(action) \($0)" }
    }

    func replyContextTargetText(comment: Comment) -> String {
        let authorName = AuthorDisplayPolicy.displayName(from: comment.authorName) ?? comment.authorName
        let contextParts = [
            Self.trimmedNonEmpty(authorName),
            comment.floorText.flatMap(Self.trimmedNonEmpty)
        ]
            .compactMap(\.self)
        return contextParts.joined(separator: " ")
    }

    func rebuildReplyContextRows(_ rows: [String]) {
        for view in replyContextStackView.arrangedSubviews {
            replyContextStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (index, text) in rows.enumerated() {
            let rowView = makeReplyContextRow(text: text, index: index)
            replyContextStackView.addArrangedSubview(rowView)
        }
    }

    func makeReplyContextRow(text: String, index: Int) -> UIView {
        let rowStackView = UIStackView()
        rowStackView.axis = .horizontal
        rowStackView.alignment = .center
        rowStackView.distribution = .fill
        rowStackView.spacing = 6
        rowStackView.accessibilityIdentifier = "post-detail-reply-context-row-\(index)"

        let label = UILabel()
        label.font = AppTypography.preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.text = text
        label.accessibilityIdentifier = index == 0
            ? "post-detail-reply-context-label"
            : "post-detail-reply-context-label-\(index)"
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark")
        configuration.baseForegroundColor = .tertiaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
        button.configuration = configuration
        button.tag = index
        button.accessibilityIdentifier = "post-detail-reply-context-remove-button-\(index)"
        button.accessibilityLabel = "取消引用"
        button.addTarget(self, action: #selector(removeReplyContextTarget(_:)), for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true

        rowStackView.addArrangedSubview(label)
        rowStackView.addArrangedSubview(button)
        return rowStackView
    }

    func replyContextBarHeight(rowCount: Int) -> CGFloat {
        min(replyContextBarMaximumHeight, max(32, CGFloat(rowCount) * 26 + 8))
    }

    @objc
    func dismissReplyEditor() {
        replyTextView.resignFirstResponder()
        hideReplyStickers(animated: false)
        replyEditorBackdrop.isHidden = true
        replyEditorContainer.isHidden = true
        updateReplyButtonVisibility()
    }

    @objc
    func clearReplyContext() {
        replyComposerMode = .plain
        updateReplyContext(for: .plain)
    }

    @objc
    func removeReplyContextTarget(_ sender: UIButton) {
        replyComposerMode = replyComposerMode.removingTarget(at: sender.tag)
        updateReplyContext(for: replyComposerMode)
    }

    func setReplyContextControlsEnabled(_ isEnabled: Bool) {
        for row in replyContextStackView.arrangedSubviews {
            let buttons = (row as? UIStackView)?.arrangedSubviews.compactMap { $0 as? UIButton } ?? []
            for button in buttons {
                button.isEnabled = isEnabled
            }
        }
    }

    @objc
    func sendReplyTapped() {
        let startedAt = Date()
        let rawText = replyTextView.text ?? ""
        AppLog.info(.postDetail, "发送回复按钮点击: rawLength=\(rawText.count), trimmedLength=\(rawText.trimmingCharacters(in: .whitespacesAndNewlines).count), replies=\(replyComposerMode.replies.count), quotes=\(replyComposerMode.quotes.count), buttonEnabled=\(inlineReplySendButton.isEnabled), buttonUserInteraction=\(inlineReplySendButton.isUserInteractionEnabled), editorEditable=\(replyTextView.isEditable)")
        guard let content = Self.trimmedNonEmpty(replyTextView.text) else {
            AppLog.warning(.postDetail, "发送回复中止: 内容为空, elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            showError(message: "回复内容不能为空。")
            return
        }

        ensureNodeSeekLoggedIn(context: "sendReply", allowCachedLogin: true) { [weak self] in
            guard let self else { return }
            AppLog.info(.postDetail, "发送回复登录检查完成: elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            let resolvedContent = resolvedReplyContent(from: content)
            AppLog.info(.postDetail, "发送回复内容构建完成: inputLength=\(content.count), resolvedLength=\(resolvedContent.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            presenter.didTapSendReply(content: resolvedContent)
        }
    }

    func resolvedReplyContent(from text: String) -> String {
        CommentComposerContentBuilder.content(
            text: text,
            mode: replyComposerMode,
            postURL: resolvedDetailURL() ?? baseURL
        )
    }

    @objc
    func toggleStickerPicker() {
        if replyStickerLoadTask != nil || !replyStickerPickerView.isHidden {
            hideReplyStickers(animated: true)
            return
        }
        guard !replyTextView.isFirstResponder || replyTextView.resignFirstResponder() else { return }
        replyStickerLoadTask = Task { [weak self, stickerCookieSession] in
            await stickerCookieSession.prepareMediaRequest()
            guard !Task.isCancelled, let self else { return }
            replyStickerLoadTask = nil
            setStickerPickerVisible(true, animated: true)
        }
    }

    func cancelPendingReplyStickers() {
        replyStickerLoadTask?.cancel()
        replyStickerLoadTask = nil
    }

    private func hideReplyStickers(animated: Bool) {
        cancelPendingReplyStickers()
        setStickerPickerVisible(false, animated: animated)
    }

    func insertStickerToken(_ token: String) {
        let result = StickerTokenInsertion.inserting(
            token: token,
            into: replyTextView.text ?? "",
            selectedRange: replyTextView.selectedRange
        )
        replyTextView.text = result.text
        replyTextView.selectedRange = result.selectedRange
        updateReplyEditorSize()
    }

    private func setStickerPickerVisible(_ isVisible: Bool, animated: Bool) {
        guard replyStickerPickerView.isHidden == isVisible else { return }
        replyStickerPickerView.isHidden = !isVisible
        replyStickerPickerHeightConstraint?.constant = isVisible ? 260 : 0
        replyStickerButton.tintColor = isVisible ? .systemBlue : nil

        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
        } else {
            view.layoutIfNeeded()
        }
    }
}

extension PostDetailViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        updateReplyEditorSize()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        hideReplyStickers(animated: false)
    }
}
