//
//  NodeSeekAvatarView.swift
//  nodeseek
//

import UIKit

/// 头像模块对外提供的统一头像视图组件：
/// 内置夜间柔化遮罩、回源保留旧图不闪白以及同 URL 头像更新自动同步。
@MainActor
final class NodeSeekAvatarView: UIImageView {
    private let loader: AvatarImageLoader
    nonisolated private let notificationCenter: NotificationCenter
    private var boundURL: URL?
    private var refreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var updateObserver: NSObjectProtocol?

    init(loader: AvatarImageLoader? = nil) {
        let loader = loader ?? .shared
        self.loader = loader
        self.notificationCenter = loader.notificationCenter
        super.init(frame: .zero)
        AvatarDimOverlayView.install(on: self)
        updateObserver = notificationCenter.addObserver(
            forName: AvatarImageLoader.didUpdateAvatarNotification,
            object: loader,
            queue: .main
        ) { [weak self] notification in
            guard let event = notification.userInfo?[AvatarImageLoader.updateEventUserInfoKey] as? AvatarImageLoader.UpdateEvent else {
                return
            }
            MainActor.assumeIsolated {
                self?.applyUpdateIfMatching(event)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        refreshTask?.cancel()
        if let updateObserver {
            notificationCenter.removeObserver(updateObserver)
        }
    }

    /// 常规按固定有效期缓存加载头像。
    func load(url: URL?, requestID: String, completion: AvatarImageLoader.Completion? = nil) {
        cancelLoad()
        boundURL = ImageURLResolver.resolve(url)
        loader.loadAvatar(into: self, postID: requestID, avatarURL: url, completion: completion)
    }

    /// 个人主页等强一致性场景：先展示已有缓存旧图不闪白，再直接无缓存回源拉取并更新缓存；
    /// 若网络失败，保留当前旧图不回退为空白。
    func loadRefreshingFromOrigin(url: URL?) {
        let resolvedURL = ImageURLResolver.resolve(url)
        let isSameURL = resolvedURL != nil && resolvedURL == boundURL
        cancelLoad()
        boundURL = resolvedURL
        AvatarDimOverlayView.install(on: self)

        guard let resolvedURL else {
            image = AvatarPlaceholderImage.image
            return
        }

        if let memoryImage = loader.memoryCachedAvatarImage(for: resolvedURL) {
            image = memoryImage
        } else if !isSameURL || image == nil {
            image = AvatarPlaceholderImage.image
        }

        let loader = self.loader
        refreshTask = Task { [weak self] in
            if let self, !isSameURL, self.image === AvatarPlaceholderImage.image,
               let cached = await loader.cachedAvatarImage(from: resolvedURL),
               !Task.isCancelled, self.boundURL == resolvedURL {
                self.image = cached
            }
            guard !Task.isCancelled else { return }
            guard let refreshed = await loader.avatarImage(from: resolvedURL, refreshFromOrigin: true),
                  !Task.isCancelled, let self, self.boundURL == resolvedURL else {
                return
            }
            self.image = refreshed
        }
    }

    func cancelLoad() {
        refreshTask?.cancel()
        refreshTask = nil
        loader.cancel(on: self)
    }

    private func applyUpdateIfMatching(_ event: AvatarImageLoader.UpdateEvent) {
        guard let boundURL, boundURL == event.url else { return }
        image = event.image
    }
}
