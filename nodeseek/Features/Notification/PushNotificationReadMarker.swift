import Foundation

/// 点推送横幅直达帖子时，把这条评论对应的 @ 和回复通知标为已读，与在通知列表里点开保持一致。
/// 推送不带通知 ID，只能现查列表按帖子和楼层匹配；缺少楼层时定位不到具体评论，保持未读。
@MainActor
enum PushNotificationReadMarker {
    static func markRead(
        postID: String,
        floor: String?,
        client: NodeSeekNotificationClientProtocol? = nil
    ) async {
        guard let post = Int(postID), let floor = floor.flatMap(Int.init) else {
            AppLog.info(.service, "[通知已读] 推送缺少帖子或楼层，跳过标记 post=\(postID), floor=\(floor ?? "nil")")
            return
        }
        let client = client ?? NodeSeekNotificationClient()
        var didMark = false
        for tab in [NodeSeekNotificationTab.atMe, .reply] {
            do {
                let records = tab == .atMe ? try await client.loadAtMe() : try await client.loadReplies()
                let ids = records
                    .filter { $0.postID == post && $0.floorID == floor && !$0.isViewed }
                    .map(\.id)
                guard !ids.isEmpty else { continue }
                AppLog.info(.service, "[通知已读] 推送打开帖子 tab=\(tab.title), post=\(post), floor=\(floor), records=\(ids)")
                try await client.markViewed(ids: ids, tab: tab)
                didMark = true
            } catch {
                AppLog.warning(.service, "[通知已读] 推送打开帖子标记失败 tab=\(tab.title), post=\(post), floor=\(floor): \(error.localizedDescription)")
            }
        }
        if didMark {
            NotificationCenter.default.post(name: .nodeSeekNotificationReadStateDidChange, object: nil)
        }
    }
}
