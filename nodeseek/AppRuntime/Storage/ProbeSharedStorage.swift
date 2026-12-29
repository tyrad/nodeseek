import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// 扩展不能写入 App 沙盒。只在开启文件日志时保留最近的刷新记录，供 App 查看和复制。
nonisolated struct ProbeWidgetLog {
    /// 多个小组件可能同时请求同一面板，按刷新批次关联网络错误和缓存回退。
    @TaskLocal static var refreshID: String?
    private static let lock = NSLock()
    private static let enabledKey = "widgetLog.enabled"
    private static let linesKey = "widgetLog.lines"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = ProbeSharedStorage.widgetDefaults()) {
        self.defaults = defaults
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.linesKey)
    }

    var content: String {
        defaults.stringArray(forKey: Self.linesKey)?.joined() ?? ""
    }

    func append(_ message: String) {
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var lines = defaults.stringArray(forKey: Self.linesKey) ?? []
        lines.append("\(ISO8601DateFormatter().string(from: Date())) [ProbeWidget] \(message)\n")
        defaults.set(Array(lines.suffix(80)), forKey: Self.linesKey)
    }

    /// 只传入错误类别、状态码和统计值，避免将地址、凭据或响应体带入日志。
    static func record(_ message: String, failed: Bool = false) {
        let line = refreshID.map { "refresh=\($0) \(message)" } ?? message
        if failed {
            AppLog.error(.service, "probe \(line)")
        } else {
            AppLog.info(.service, "probe \(line)")
        }
        if Bundle.main.bundleURL.pathExtension == "appex" {
            ProbeWidgetLog().append(line)
        }
    }
}

/// App 与小组件共用的探针存储，放在 App Group 里。
enum ProbeSharedStorage {
    enum WidgetKind {
        static let overview = "ProbeOverview"
        static let resources = "ProbeResources"
        static let attention = "ProbeAttention"
        static let server = "ProbeServer"
    }

    static func reloadWidgets() {
        #if canImport(WidgetKit)
        for kind in [WidgetKind.overview, WidgetKind.resources, WidgetKind.attention, WidgetKind.server] {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
        #endif
    }

    nonisolated static let appGroupID = "group.com.mistj.nodeseek"
    nonisolated private static let migratedKey = "probe.migratedToAppGroup.v1"

    /// 签名里带了 App Group 才算共享；没有时 suite 只会落在本进程，等于没共享。
    nonisolated static var isAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    /// App 用共享存储（没有 App Group 权限时退回本机存储）；小组件只读共享存储。
    nonisolated static func currentProcessDefaults() -> UserDefaults {
        if Bundle.main.bundleURL.pathExtension == "appex" { return widgetDefaults() }
        guard isAvailable, let group = UserDefaults(suiteName: appGroupID) else { return .standard }
        return group
    }

    nonisolated static func widgetDefaults() -> UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// App 还没迁移过（升级后没打开过 App）时，小组件提示先打开一次。
    nonisolated static func hasMigrated(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: migratedKey)
    }

    /// App 启动时立即把旧版存在本机的探针配置和缓存搬到 App Group，不等进探针页；
    /// 第一次搬完通知小组件刷新，否则它要等下一次定时刷新才看得到数据。
    @MainActor
    static func prepareAtLaunch(legacy: UserDefaults = .standard) {
        guard isAvailable, let group = UserDefaults(suiteName: appGroupID) else { return }
        guard migrate(from: legacy, to: group) else { return }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// 只搬一次，返回这次是否真的搬了。旧数据保留在本机存储里不删，万一要回退版本还能用。
    @discardableResult
    nonisolated static func migrate(from legacy: UserDefaults, to group: UserDefaults) -> Bool {
        guard !group.bool(forKey: migratedKey) else { return false }
        for (key, value) in legacy.dictionaryRepresentation() where key.hasPrefix("probe.") && group.object(forKey: key) == nil {
            group.set(value, forKey: key)
        }
        group.set(true, forKey: migratedKey)
        return true
    }
}
