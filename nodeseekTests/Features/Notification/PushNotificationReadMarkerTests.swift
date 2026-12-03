import Foundation
import Testing
@testable import nodeseek

@MainActor
struct PushNotificationReadMarkerTests {
    @Test func marksMentionAndReplyOfSameFloor() async {
        // 第 28 楼同时产生 @ 和回复；同帖其他楼层、其他帖子同楼层、已读记录都不动
        let client = MarkerStubClient(
            atMe: [record(id: 1, postID: 100, floor: 28), record(id: 2, postID: 100, floor: 29)],
            replies: [
                record(id: 11, postID: 100, floor: 28),
                record(id: 12, postID: 200, floor: 28),
                record(id: 13, postID: 100, floor: 28, viewed: 1)
            ]
        )
        await PushNotificationReadMarker.markRead(postID: "100", floor: "28", client: client)
        #expect(await client.calls() == [.init(ids: [1], tab: .atMe), .init(ids: [11], tab: .reply)])
    }

    @Test func skipsWhenFloorIsMissing() async {
        let client = MarkerStubClient(atMe: [record(id: 1, postID: 100, floor: 28)], replies: [])
        await PushNotificationReadMarker.markRead(postID: "100", floor: nil, client: client)
        #expect(await client.calls().isEmpty)
        #expect(await client.loadCount() == 0)
    }
}

private func record(id: Int, postID: Int, floor: Int, viewed: Int = 0) -> NodeSeekNotificationRecord {
    NodeSeekNotificationRecord(
        id: id, viewed: viewed, commentID: postID * 1000 + floor, floorID: floor,
        createdAt: Date(timeIntervalSince1970: 1_000), commenterID: 1, title: "标题",
        postID: postID, firstCommentID: 1, commenterName: "a"
    )
}

private actor MarkerStubClient: NodeSeekNotificationClientProtocol {
    struct Call: Equatable {
        let ids: [Int]
        let tab: NodeSeekNotificationTab
    }

    private let atMe: [NodeSeekNotificationRecord]
    private let replies: [NodeSeekNotificationRecord]
    private var callValues: [Call] = []
    private var loads = 0

    init(atMe: [NodeSeekNotificationRecord], replies: [NodeSeekNotificationRecord]) {
        self.atMe = atMe
        self.replies = replies
    }

    func calls() -> [Call] { callValues }
    func loadCount() -> Int { loads }

    func loadUnreadCount() async throws -> NodeSeekNotificationUnreadCount { .zero }
    func loadAtMe() async throws -> [NodeSeekNotificationRecord] { loads += 1; return atMe }
    func loadReplies() async throws -> [NodeSeekNotificationRecord] { loads += 1; return replies }
    func loadMessageConversations() async throws -> [NodeSeekMessageConversationRecord] { [] }
    func markViewed(ids: [Int], tab: NodeSeekNotificationTab) async throws {
        callValues.append(Call(ids: ids, tab: tab))
    }
    func markAllViewed(tab: NodeSeekNotificationTab) async throws {}
}
