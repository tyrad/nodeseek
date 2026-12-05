import UserNotifications

/// 前台收到远程推送时，再发一条本地通知，保证横幅能出来。
enum PushNotificationForegroundEcho {
    static let flagKey = "ns_local_echo"

    static func isEcho(_ userInfo: [AnyHashable: Any]) -> Bool {
        switch userInfo[flagKey] {
        case let value as Int:
            return value != 0
        case let value as Bool:
            return value
        case let value as String:
            return value == "1" || value.lowercased() == "true"
        default:
            return false
        }
    }

    /// 正在看的会话对方发来的私信已经直接刷新出来，不再弹横幅；推送指明发给别的账号时照常提醒。
    nonisolated static func shouldEcho(_ userInfo: [AnyHashable: Any], visibleConversation: (peer: Int, owner: Int?)?) -> Bool {
        guard let visibleConversation,
              case let .peer(sender)? = PushNotificationRoute.directMessageTarget(from: userInfo),
              sender == visibleConversation.peer else { return true }
        if let target = PushNotificationRoute.targetAccountUID(from: userInfo),
           let owner = visibleConversation.owner, target != owner {
            return true
        }
        return false
    }

    static func schedule(from notification: UNNotification) {
        let source = notification.request.content
        let content = UNMutableNotificationContent()
        content.title = source.title
        content.subtitle = source.subtitle
        content.body = source.body
        content.sound = source.sound ?? .default
        var userInfo = source.userInfo
        userInfo[flagKey] = 1
        content.userInfo = userInfo
        content.threadIdentifier = source.threadIdentifier

        let request = UNNotificationRequest(
            identifier: "local-\(notification.request.identifier)-\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }
}
