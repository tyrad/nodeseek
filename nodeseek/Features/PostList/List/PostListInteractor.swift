//
//  PostListInteractor.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation

@MainActor
final class PostListInteractor: PostListHostInteractorInput {
    
    // MARK: - Properties
    weak var presenter: PostListHostInteractorOutput?
    private let service: NodeSeekService
    private let sessionStore: NodeSeekSessionStore
    
    // MARK: - Initialization
    init(
        service: NodeSeekService? = nil,
        sessionStore: NodeSeekSessionStore = .shared
    ) {
        self.service = service ?? NodeSeekService(htmlClient: HTMLLoadingStrategyFactory.makeDefaultClient())
        self.sessionStore = sessionStore
    }
    
    // MARK: - Methods
    func loadPosts(category: PostListCategoryItem, sortMode: PostListSortMode, generation: Int) {
        load(page: 1, category: category, sortMode: sortMode, isLoadMore: false, generation: generation)
    }

    func loadMorePosts(page: Int, category: PostListCategoryItem, sortMode: PostListSortMode, generation: Int) {
        load(page: max(2, page), category: category, sortMode: sortMode, isLoadMore: true, generation: generation)
    }

    private func load(page: Int, category: PostListCategoryItem, sortMode: PostListSortMode, isLoadMore: Bool, generation: Int) {
        Task {
            AppLog.info(.postList, "开始加载帖子列表，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page), isLoadMore=\(isLoadMore)")
            do {
                let posts = try await loadPosts(page: page, category: category, sortMode: sortMode)
                AppLog.info(.postList, "帖子列表加载成功，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page), 数量: \(posts.count)")
                await MainActor.run {
                    if isLoadMore {
                        presenter?.didLoadMorePosts(posts, page: page, category: category, sortMode: sortMode, generation: generation)
                    } else {
                        presenter?.didLoadPosts(posts, category: category, sortMode: sortMode, generation: generation)
                    }
                }
            } catch {
                AppLog.error(.postList, "帖子列表加载失败，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page): \(error.localizedDescription)")
                await MainActor.run {
                    if isLoadMore {
                        presenter?.didFailLoadMorePosts(error: error.localizedDescription, page: page, category: category, sortMode: sortMode, generation: generation)
                    } else {
                        presenter?.didFailLoadPosts(
                            error: error.localizedDescription,
                            recoveryURL: (error as? PostListLoadError)?.recoveryURL,
                            category: category, sortMode: sortMode, generation: generation
                        )
                    }
                }
            }
        }
    }

    private func loadPosts(page: Int, category: PostListCategoryItem, sortMode: PostListSortMode) async throws -> [PostSummary] {
        AppLog.info(.postList, "列表请求开始，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page)")
        let result = try await service.loadPostList(page: page, category: category, sortMode: sortMode)
        switch result {
        case .value(let posts):
            await sessionStore.recordSuccess()
            AppLog.info(.postList, "列表请求拿到有效结果，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page)")
            return posts
        case .challenge(let challenge):
            AppLog.warning(.postList, "列表请求命中验证，category=\(category.rawValue), sort=\(sortMode.rawValue), page=\(page): \(challenge.logDescription)")
            let message = await sessionStore.recordChallenge(challenge)
            if case .cloudflare = challenge {
                throw PostListLoadError(
                    message: NSLocalizedString("challenge.message", tableName: "PostList", comment: ""),
                    recoveryURL: service.postListURL(page: page, category: category, sortMode: sortMode)
                )
            }
            throw PostListLoadError(message: message, recoveryURL: nil)
        }
    }
}

private struct PostListLoadError: LocalizedError {
    let message: String
    let recoveryURL: URL?

    var errorDescription: String? { message }
}
