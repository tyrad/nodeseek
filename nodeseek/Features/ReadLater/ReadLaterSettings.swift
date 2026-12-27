//
//  ReadLaterSettings.swift
//  nodeseek
//

import Foundation

/// 稍后阅读的总开关和侧滑子开关。
///
/// 总开关默认关闭，关闭时各处入口都不出现，清单数据保留。
final class ReadLaterSettings {
    static let didChangeNotification = Notification.Name("ReadLaterSettings.didChange")
    static let shared = ReadLaterSettings()

    private enum Keys {
        static let isEnabled = "readLater.isEnabled"
        static let addsOnSwipeBack = "readLater.showsSwipeZone"
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    var isEnabled: Bool {
        get { userDefaults.bool(forKey: Keys.isEnabled) }
        set {
            guard newValue != isEnabled else { return }
            userDefaults.set(newValue, forKey: Keys.isEnabled)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// 子开关的值，默认打开；总开关关闭时不起作用。
    var addsOnSwipeBack: Bool {
        get { userDefaults.object(forKey: Keys.addsOnSwipeBack) as? Bool ?? true }
        set { userDefaults.set(newValue, forKey: Keys.addsOnSwipeBack) }
    }

    /// 侧滑返回时是否显示扇形区。
    var showsSwipeZone: Bool { isEnabled && addsOnSwipeBack }
}
