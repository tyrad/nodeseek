import Foundation

@MainActor
enum CollectionFolderCloudCopy {
    static var storageNote: String {
        if CollectionFolderCloudSync.shared.enabled {
            return UserContentL10n.text("分类保存在本机，支持 iCloud 同步")
        }
        return UserContentL10n.text("分类保存在本机")
    }

    static var managerFooter: String {
        var lines = [UserContentL10n.text("本机各账号共用分类，各自整理自己的收藏。")]
        if let status = CollectionFolderCloudSync.shared.status { lines.append(status) }
        return lines.joined(separator: "\n")
    }
}
