//
//  PostDetailViewController+ReadLater.swift
//  nodeseek
//

import UIKit

extension PostDetailViewController {
    /// 帖子还没加载出来时没有标题，此时不提供稍后阅读。
    private var readLaterRecord: ReadLaterRecord? {
        guard let header = currentHeaderContent, Int(header.postID) != nil, !header.title.isEmpty else { return nil }
        // 无权查看时页面标题会变成「受限帖子」，沿用打开前的标题和头像才认得出是哪篇。
        let source = showsReplyEntry ? header : initialHeaderContent ?? header
        return ReadLaterRecord(
            postID: header.postID,
            title: source.title.isEmpty ? header.title : source.title,
            url: NodeSeekSite.postURL(id: header.postID, page: 1),
            avatarURL: source.avatarURL ?? header.avatarURL,
            page: visibleCommentPage
        )
    }

    func observeReadLaterBackgroundSave() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(saveReadLaterPageOnBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    @objc private func saveReadLaterPageOnBackground() {
        saveReadLaterPage()
    }

    /// 从清单打开、或本次刚加入的帖子，离开时记住看到第几页。
    /// 从别处打开已在清单里的帖子不更新，免得只看一眼首页就冲掉原来的页码。
    /// 需要登录或无权查看时没读到内容，也保留原来的页码。
    func saveReadLaterPage() {
        guard tracksReadLaterPage, showsReplyEntry, displayMode == .content,
              let record = readLaterRecord else { return }
        readLaterStore.updateProgress(
            postID: record.postID, page: record.page, title: record.title, avatarURL: record.avatarURL
        )
    }

    func beginReadLaterSwipeIfNeeded() {
        guard isMovingFromParent, readLaterSettings.showsSwipeZone,
              let transition = transitionCoordinator, transition.isInteractive,
              let record = readLaterRecord else { return }
        let isSaved = readLaterStore.contains(postID: record.postID)
        let store = readLaterStore
        readLaterSwipe.beginPop(with: transition, removesFromList: isSaved) { [weak navigationController] in
            let succeeded = isSaved ? store.remove(postID: record.postID) : store.add(record)
            guard let top = navigationController?.topViewController else { return }
            let page = (top as? UITabBarController)?.selectedViewController ?? top
            BottomToast.show(
                Self.readLaterMessage(removed: isSaved, succeeded: succeeded),
                style: succeeded ? .success : .failure,
                in: page.view
            )
        }
    }

    func makeReadLaterMenuElement() -> UIMenuElement {
        // 是否已在清单里会变，每次打开菜单时再判断。
        UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self, readLaterSettings.isEnabled, let postID = readLaterRecord?.postID else {
                completion([])
                return
            }
            let isSaved = readLaterStore.contains(postID: postID)
            completion([
                UIAction(
                    title: AppL10n.text(isSaved ? "移出稍后阅读" : "稍后阅读"),
                    image: UIImage(systemName: isSaved ? "minus.circle" : "eyeglasses")
                ) { [weak self] _ in self?.toggleReadLater() }
            ])
        }
    }

    func toggleReadLater() {
        guard let record = readLaterRecord else { return }
        let isSaved = readLaterStore.contains(postID: record.postID)
        let succeeded = isSaved ? readLaterStore.remove(postID: record.postID) : readLaterStore.add(record)
        if succeeded, !isSaved { tracksReadLaterPage = true }
        let message = Self.readLaterMessage(removed: isSaved, succeeded: succeeded)
        if succeeded { showToast(message: message) } else { showFailureToast(message: message) }
    }

    private static func readLaterMessage(removed: Bool, succeeded: Bool) -> String {
        guard succeeded else { return AppL10n.text("稍后阅读清单无法保存") }
        return AppL10n.text(removed ? "已移出稍后阅读" : "已加入稍后阅读")
    }
}
