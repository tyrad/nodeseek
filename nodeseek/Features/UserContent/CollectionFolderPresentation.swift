//
//  CollectionFolderPresentation.swift
//  nodeseek
//
//  收藏页按分类筛选的纯逻辑，便于单测。
//

import Foundation

nonisolated enum CollectionFolderFilter: Hashable, Sendable {
    case all
    case uncategorized
    case folder(String)

    /// 只有自建分类支持拖动排序；全部和未分类沿用站点顺序。
    var allowsReorder: Bool {
        if case .folder = self { return true }
        return false
    }

    /// 自建分类直接读本地记录，不依赖站点分页。
    var usesLocalRecords: Bool { allowsReorder }
}

nonisolated enum CollectionFolderPresentation {
    static func displayTitle(_ entry: CollectionFolderEntry) -> String {
        entry.title.isEmpty ? String(format: UserContentL10n.text("帖子 #%ld"), entry.postID) : entry.title
    }

    /// 当前筛选下要显示的帖子。
    static func records(
        for filter: CollectionFolderFilter,
        siteRecords: [UserCollectionRecord],
        library: CollectionFolderLibrary?
    ) -> [UserCollectionRecord] {
        guard let library, library.hasFolders else { return siteRecords }
        switch filter {
        case .all:
            return siteRecords
        case .uncategorized:
            return siteRecords.filter { library.folderID(for: $0.postID) == nil }
        case .folder(let id):
            guard library.folder(id: id) != nil else { return siteRecords }
            return library.entries(in: id).enumerated().map { rank, entry in
                UserCollectionRecord(title: displayTitle(entry), postID: entry.postID, rank: rank)
            }
        }
    }

    /// 「全部」里在标题下标出所在分类，其他视图不标。
    static func folderName(
        for postID: Int,
        filter: CollectionFolderFilter,
        library: CollectionFolderLibrary?
    ) -> String? {
        guard filter == .all, let library,
              let id = library.folderID(for: postID) else { return nil }
        return library.folder(id: id)?.name
    }

    /// 分类被删除后，回落到「全部」。
    static func validated(_ filter: CollectionFolderFilter, library: CollectionFolderLibrary?) -> CollectionFolderFilter {
        guard let library, library.hasFolders else { return .all }
        if case .folder(let id) = filter, library.folder(id: id) == nil { return .all }
        return filter
    }
}
