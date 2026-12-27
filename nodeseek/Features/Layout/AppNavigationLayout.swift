//
//  AppNavigationLayout.swift
//  nodeseek
//

import Foundation

/// App 整体布局：阅读模式把入口收在侧边栏，多 Tab 模式用底部标签栏切换首页、通知、我的。
enum AppNavigationLayout: String, CaseIterable {
    case reading
    case tabs

    var title: String {
        switch self {
        case .reading:
            return SettingsL10n.text("阅读模式")
        case .tabs:
            return SettingsL10n.text("多 Tab 模式")
        }
    }

    var subtitle: String {
        switch self {
        case .reading:
            return AppL10n.text("入口收在侧边栏，\n列表满屏，专心看帖")
        case .tabs:
            return AppL10n.text("首页、通知、我的\n在底部一点即达")
        }
    }
}

/// 多 Tab 模式底部栏可放的入口。
enum MainTabItem: String, CaseIterable {
    case home
    case notification
    case recent
    case readLater
    case hot
    case discussions
    case collections
    case comments
    case search
    case probe
    case mail
    case me

    /// 默认组合，和最初的多 Tab 模式一致。
    static let defaultItems: [MainTabItem] = [.home, .notification, .me]
    /// 超过 5 个系统会折叠成「更多」，标签也会过挤。
    static let maximumCount = 5

    var title: String {
        switch self {
        case .home: return AppL10n.text("首页")
        case .notification: return AppL10n.text("通知")
        case .recent: return AppL10n.text("最近浏览")
        case .readLater: return AppL10n.text("稍后阅读")
        case .hot: return HotListL10n.text("热榜")
        case .discussions: return AppL10n.text("我的帖子")
        case .collections: return AppL10n.text("我的收藏")
        case .comments: return AppL10n.text("我的评论")
        case .search: return AppL10n.text("搜一搜")
        case .probe: return AppL10n.text("探针")
        case .mail: return SeekMailL10n.text("邮箱")
        case .me: return AppL10n.text("我的")
        }
    }

    var symbolName: String {
        switch self {
        case .home: return "house"
        case .notification: return "bell"
        case .recent: return "clock"
        case .readLater: return "eyeglasses"
        case .hot: return "flame"
        case .discussions: return "doc.text"
        case .collections: return "star"
        case .comments: return "bubble.left"
        case .search: return "magnifyingglass"
        case .probe: return "waveform.path.ecg"
        case .mail: return "envelope"
        case .me: return "person"
        }
    }

    /// 首页固定最左、我的固定最右；设置入口在「我的」，不能移除。
    var isFixed: Bool {
        self == .home || self == .me
    }

    var accessibilityIdentifier: String {
        "main-tab-\(rawValue)"
    }

    /// 纠正存储或编辑结果：首页在前、我的在后、去重、最多 5 项。
    static func normalized(_ items: [MainTabItem]) -> [MainTabItem] {
        var seen: Set<MainTabItem> = [.home, .me]
        var middle: [MainTabItem] = []
        for item in items where seen.insert(item).inserted {
            middle.append(item)
        }
        return [.home] + middle.prefix(maximumCount - 2) + [.me]
    }
}

final class AppNavigationLayoutSettings {
    static let didChangeNotification = Notification.Name("AppNavigationLayoutSettings.didChange")
    static let tabItemsDidChangeNotification = Notification.Name("AppNavigationLayoutSettings.tabItemsDidChange")
    static let shared = AppNavigationLayoutSettings()

    /// 从这个版本起，升级后弹一次布局选择页。
    static let choicePromptVersion = "1.2.0"

    private enum Keys {
        static let layout = "appNavigationLayout.layout"
        static let hasConfirmedChoice = "appNavigationLayout.hasConfirmedChoice"
        static let tabItems = "appNavigationLayout.tabItems"
        static let minimizesHomeTabBar = "appNavigationLayout.minimizesHomeTabBar"
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    var layout: AppNavigationLayout {
        guard let rawValue = userDefaults.string(forKey: Keys.layout),
              let layout = AppNavigationLayout(rawValue: rawValue) else {
            // 旧版确认默认阅读模式时只保存了确认标记。
            return hasConfirmedChoice ? .reading : .tabs
        }
        return layout
    }

    var hasConfirmedChoice: Bool {
        userDefaults.bool(forKey: Keys.hasConfirmedChoice)
    }

    func setLayout(_ layout: AppNavigationLayout) {
        guard self.layout != layout else { return }
        userDefaults.set(layout.rawValue, forKey: Keys.layout)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// 多 Tab 模式底部栏；切回阅读模式时保留。
    var tabItems: [MainTabItem] {
        guard let rawValues = userDefaults.stringArray(forKey: Keys.tabItems) else {
            return MainTabItem.defaultItems
        }
        // 稍后阅读关闭时只是不显示，保存的组合不动，重新打开后回到原位。
        return MainTabItem.normalized(rawValues.compactMap(MainTabItem.init(rawValue:)).filter(isAvailable))
    }

    /// 可以放进底部栏的入口；稍后阅读关闭时不提供。
    func isAvailable(_ item: MainTabItem) -> Bool {
        item != .readLater || ReadLaterSettings(userDefaults: userDefaults).isEnabled
    }

    func setTabItems(_ items: [MainTabItem]) {
        let normalized = MainTabItem.normalized(items)
        guard normalized != tabItems else { return }
        userDefaults.set(normalized.map(\.rawValue), forKey: Keys.tabItems)
        NotificationCenter.default.post(name: Self.tabItemsDidChangeNotification, object: self)
    }

    var minimizesHomeTabBar: Bool {
        get { userDefaults.bool(forKey: Keys.minimizesHomeTabBar) }
        set { userDefaults.set(newValue, forKey: Keys.minimizesHomeTabBar) }
    }

    func markChoiceConfirmed() {
        userDefaults.set(layout.rawValue, forKey: Keys.layout)
        userDefaults.set(true, forKey: Keys.hasConfirmedChoice)
    }

    func needsChoicePrompt(currentVersion: String) -> Bool {
        guard hasConfirmedChoice == false else { return false }
        return currentVersion.compare(Self.choicePromptVersion, options: .numeric) != .orderedAscending
    }
}
