import Testing
@testable import nodeseek

struct PushNotificationForegroundEchoTests {
    @Test func detectsEchoFlag() {
        #expect(PushNotificationForegroundEcho.isEcho(["ns_local_echo": 1]))
        #expect(PushNotificationForegroundEcho.isEcho(["ns_local_echo": true]))
        #expect(!PushNotificationForegroundEcho.isEcho(["type": "reply"]))
    }

    @Test func skipsBannerForMessageFromTheConversationOnScreen() {
        let talk = "https://www.nodeseek.com/notification#/message?mode=talk&to=14496"
        let fromPeer: [AnyHashable: Any] = ["type": "message", "url": talk]
        let showing = (peer: 14496, owner: 31037)
        #expect(!PushNotificationForegroundEcho.shouldEcho(fromPeer, visibleConversation: showing))
        // 其他人发来的、没在看会话时、发给另一个账号的，都照常弹横幅。
        #expect(PushNotificationForegroundEcho.shouldEcho(fromPeer, visibleConversation: (peer: 1, owner: 31037)))
        #expect(PushNotificationForegroundEcho.shouldEcho(fromPeer, visibleConversation: nil))
        var otherAccount = fromPeer
        otherAccount["account_uid"] = "999"
        #expect(PushNotificationForegroundEcho.shouldEcho(otherAccount, visibleConversation: showing))
        #expect(PushNotificationForegroundEcho.shouldEcho(["type": "reply"], visibleConversation: showing))
    }
}
