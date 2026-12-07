import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct PushNotificationRouteTests {
    @Test func parsesReplyFromNsApnsPayload() throws {
        let route = try #require(PushNotificationRoute(userInfo: [
            "type": "reply",
            "post_id": "758151",
            "floor": "13",
            "url": "https://www.nodeseek.com/post-758151-2#13",
        ]))
        guard case let .reply(postID, page, floor, url) = route else {
            Issue.record("expected reply")
            return
        }
        #expect(postID == "758151")
        #expect(page == 2)
        #expect(floor == "13")
        #expect(url.absoluteString == "https://www.nodeseek.com/post-758151-2#13")
    }

    @Test func infersPageFromFloorWhenURLHasNoPage() throws {
        let route = try #require(PushNotificationRoute(userInfo: [
            "type": "reply",
            "post_id": 100,
            "floor": 13,
        ]))
        guard case let .reply(_, page, floor, _) = route else {
            Issue.record("expected reply")
            return
        }
        #expect(page == 2)
        #expect(floor == "13")
    }

    @Test func mapsCheckinAndMessage() {
        #expect(PushNotificationRoute(userInfo: ["type": "checkin"]) == .checkin)
        #expect(PushNotificationRoute(userInfo: ["type": "message"]) == .messageList)
        #expect(PushNotificationRoute(userInfo: ["type": "at", "post_id": "1"]) != nil)
    }

    @Test(arguments: ["at", "atme", "mention", "notification", "system", "inbox"])
    func atMeListOpensNativeTab(type: String) {
        #expect(PushNotificationRoute(userInfo: [
            "type": type,
            "url": "https://www.nodeseek.com/notification#/atMe",
        ]) == .atMeList)
    }

    @Test(arguments: ["reply", "notification", "system", "inbox"])
    func replyListOpensNativeTab(type: String) {
        #expect(PushNotificationRoute(userInfo: [
            "type": type,
            "url": "https://nodeseek.com/notification#/reply",
        ]) == .replyList)
    }

    @Test func unrelatedURLsKeepExistingRouting() throws {
        for address in [
            "https://www.nodeseek.com/space/1#/atMe",
            "https://www.nodeseek.com/notification#/replyExtra",
            "https://www.nodeseek.com/notification#/message?mode=talking&to=123",
        ] {
            let url = try #require(URL(string: address))
            #expect(PushNotificationRoute(userInfo: ["type": "system", "url": address])
                == .webPage(url: url, title: address.contains("atMe") ? "提到我" : "系统提醒"))
        }
        #expect(PushNotificationRoute(userInfo: [
            "type": "system", "url": "https://example.com/notification#/reply",
        ]) == .inbox)
    }

    @Test func unknownTypeDoesNotNavigate() {
        #expect(PushNotificationRoute(userInfo: ["type": "other", "raw_text": "奇怪的通知"]) == .bannerOnly)
        #expect(PushNotificationRoute(userInfo: ["type": "unknown"]) == .bannerOnly)
    }

    @Test(arguments: ["message", "dm", "inbox", "notification", "system", "other", "unknown"])
    func opensNativeConversationForTalkURL(type: String) {
        #expect(PushNotificationRoute(userInfo: [
            "type": type,
            "author": "聊天用户",
            "url": "https://www.nodeseek.com/notification#/message?to=28302&mode=talk",
        ]) == .directMessage(peerID: 28302, name: "聊天用户"))
    }

    @Test(arguments: ["mode=talk", "mode=talk&to=0", "mode=talk&to=abc", "mode=list"])
    func opensMessageListWithoutPeer(query: String) {
        #expect(PushNotificationRoute(userInfo: [
            "type": "system", "url": "https://www.nodeseek.com/notification#/message?\(query)",
        ]) == .messageList)
    }

    @Test func recognizesDirectMessagePushSender() {
        let talk = "https://www.nodeseek.com/notification#/message?mode=talk&to=28302"
        #expect(PushNotificationRoute.directMessageTarget(from: ["type": "message", "url": talk]) == .peer(28302))
        // 旧版 ns-apns 把私信标成 other，靠对话链接识别。
        #expect(PushNotificationRoute.directMessageTarget(from: ["type": "other", "url": talk]) == .peer(28302))
        #expect(PushNotificationRoute.directMessageTarget(from: ["type": "dm"]) == .unknownPeer)
        #expect(PushNotificationRoute.directMessageTarget(from: [
            "type": "message", "url": "https://www.nodeseek.com/notification#/message?mode=talk",
        ]) == .unknownPeer)
    }

    @Test func otherPushesAreNotDirectMessages() {
        #expect(PushNotificationRoute.directMessageTarget(from: [
            "type": "reply", "url": "https://www.nodeseek.com/post-1-1#3",
        ]) == nil)
        #expect(PushNotificationRoute.directMessageTarget(from: ["type": "checkin"]) == nil)
        #expect(PushNotificationRoute.directMessageTarget(from: [
            "type": "other", "url": "https://example.com/notification#/message?mode=talk&to=1",
        ]) == nil)
    }
}
