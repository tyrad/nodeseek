import Foundation

/// 私信「对方未读」提示开关，默认开启。
final class DirectMessagePeerReadSettings {
    static let didChangeNotification = Notification.Name("DirectMessagePeerReadSettings.didChange")
    static let shared = DirectMessagePeerReadSettings()

    private let userDefaults: UserDefaults
    private let storageKey: String

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "directMessage.showsPeerUnread"
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    var showsPeerUnread: Bool {
        guard userDefaults.object(forKey: storageKey) != nil else { return true }
        return userDefaults.bool(forKey: storageKey)
    }

    func setShowsPeerUnread(_ shows: Bool) {
        guard showsPeerUnread != shows else { return }
        userDefaults.set(shows, forKey: storageKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
