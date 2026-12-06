//
//  CollectionFolderCleanup.swift
//  nodeseek
//
//  分类不按站点列表自动删帖，由用户在「管理分类」里主动清理已取消的收藏。
//

import Foundation

nonisolated enum CollectionFolderCleanupError: Error, Equatable {
    /// 核对期间收藏有增减，拉到的列表可能不完整。
    case listChanged
}

/// 清理前独立拉一遍完整收藏列表，再找出分类里有、站点上没有的帖子。
nonisolated struct CollectionFolderCleanup {
    struct Result: Equatable {
        /// 站点当前的收藏总数。
        let total: Int
        /// 分类里有、站点上已没有的帖子，按分类内顺序排列。
        let stale: [CollectionFolderEntry]
    }

    /// 防止接口异常时无限翻页。
    static let maxPages = 2000

    let loadPage: @Sendable (Int) async throws -> [UserCollectionRecord]
    let loadTotal: @Sendable () async throws -> Int?
    var attempts = 2

    /// 拉取前后各取一次个人资料里的收藏数，三者一致才认为列表完整；不一致自动重拉。
    func fetchAllPostIDs(progress: @MainActor (Int) -> Void = { _ in }) async throws -> (ids: Set<Int>, total: Int) {
        for _ in 0..<max(attempts, 1) {
            let before = try await loadTotal()
            var ids: Set<Int> = []
            var page = 1
            while page <= Self.maxPages {
                try Task.checkCancellation()
                let records = try await loadPage(page)
                if records.isEmpty { break }
                ids.formUnion(records.map(\.postID))
                await progress(page)
                page += 1
            }
            try Task.checkCancellation()
            let after = try await loadTotal()
            if let before, let after, before == after, after == ids.count {
                return (ids, after)
            }
        }
        throw CollectionFolderCleanupError.listChanged
    }

    func scan(library: CollectionFolderLibrary, progress: @MainActor (Int) -> Void = { _ in }) async throws -> Result {
        let (ids, total) = try await fetchAllPostIDs(progress: progress)
        let stale = library.activeFolders.flatMap { library.entries(in: $0.id) }.filter { !ids.contains($0.postID) }
        return Result(total: total, stale: stale)
    }
}
