import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// 探针配置和最后一次成功快照的本地存储。只保存面板地址、显示偏好和监控数据，不保存任何凭证。
/// App 和小组件通过 App Group 共用同一份数据，见 `ProbeSharedStorage`。
@MainActor
final class ProbeInstanceStore {
    static let shared = ProbeInstanceStore(defaults: ProbeSharedStorage.currentProcessDefaults())
    static let didChangeNotification = Notification.Name("ProbeInstanceStore.didChange")

    private enum Key {
        static let instances = "probe.instances.v1"
        static let snapshotPrefix = "probe.snapshot.v1."
        static let density = "probe.list.density"
        static let sort = "probe.list.sort"
        static let refreshInterval = "probe.refresh.interval"
    }

    private let defaults: UserDefaults
    private let credentials: ProbeCredentialStoring
    private(set) var instances: [ProbeInstance]

    init(defaults: UserDefaults = .standard, credentials: ProbeCredentialStoring = ProbeKeychain.shared) {
        self.defaults = defaults
        self.credentials = credentials
        if let data = defaults.data(forKey: Key.instances),
           let decoded = try? JSONDecoder().decode([ProbeInstance].self, from: data) {
            instances = decoded
        } else {
            instances = []
        }
    }

    func instance(id: UUID) -> ProbeInstance? {
        instances.first { $0.id == id }
    }

    func apiKey(for instance: ProbeInstance) throws -> String? {
        guard instance.usesCredential else { return nil }
        return try credentials.apiKey(for: instance)
    }

    func save(_ instance: ProbeInstance, apiKey: String?) throws {
        if instance.usesCredential {
            if instance.adapterID == "nezha", apiKey?.isEmpty != false { throw ProbeFetchError.credentialUnavailable }
            try credentials.setAPIKey(apiKey, for: instance)
        } else if self.instance(id: instance.id)?.usesCredential == true {
            try credentials.removeAPIKey(instanceID: instance.id)
        }
        upsert(instance)
    }

    func upsert(_ instance: ProbeInstance) {
        if let index = instances.firstIndex(where: { $0.id == instance.id }) {
            let previous = instances[index]
            if previous.baseURL != instance.baseURL || previous.adapterID != instance.adapterID || previous.configurationID != instance.configurationID {
                previous.nezhaFailure = nil
                defaults.removeObject(forKey: cacheKey(previous))
                defaults.removeObject(forKey: Key.snapshotPrefix + instance.id.uuidString)
            }
            instances[index] = instance
        } else {
            instances.append(instance)
        }
        persist()
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        if instance(id: id)?.usesCredential == true {
            do {
                try credentials.removeAPIKey(instanceID: id)
            } catch {
                return false
            }
        }
        if let old = instance(id: id) {
            old.nezhaFailure = nil
            defaults.removeObject(forKey: cacheKey(old))
        }
        instances.removeAll { $0.id == id }
        defaults.removeObject(forKey: Key.snapshotPrefix + id.uuidString)
        persist()
        return true
    }

    func snapshot(for id: UUID) -> ProbeSnapshot? {
        guard let instance = instance(id: id), isCurrent(instance),
              let data = defaults.data(forKey: cacheKey(instance)),
              let snapshot = try? JSONDecoder().decode(ProbeSnapshot.self, from: data),
              snapshot.configurationID == instance.configurationID else { return nil }
        return snapshot
    }

    private func cacheKey(_ instance: ProbeInstance) -> String {
        Key.snapshotPrefix + instance.id.uuidString + (instance.configurationID.map { "." + $0.uuidString } ?? "")
    }

    func isCurrent(_ instance: ProbeInstance) -> Bool {
        guard let data = defaults.data(forKey: Key.instances),
              let current = try? JSONDecoder().decode([ProbeInstance].self, from: data).first(where: { $0.id == instance.id })
        else { return false }
        return current.configurationID == instance.configurationID && current.adapterID == instance.adapterID
            && current.baseURL == instance.baseURL && current.authMode == instance.authMode
    }

    @discardableResult
    func saveSnapshot(_ fetched: ProbeSnapshot, for id: UUID) -> ProbeSnapshot {
        guard let instance = instance(id: id) else { return fetched }
        guard fetched.configurationID == instance.configurationID, isCurrent(instance), instance.nezhaFailure == nil else { return fetched }
        if instance.adapterID == "nezha", let previous = snapshot(for: id),
           (previous.requestedAt ?? previous.fetchedAt) > (fetched.requestedAt ?? fetched.fetchedAt)
            || previous.fetchedAt > fetched.fetchedAt { return previous }
        var result = fetched
        if instance.adapterID == "nezha", let old = snapshot(for: id)?.nezhaCatalog {
            if result.nezhaCatalog == nil || result.nezhaCatalog?.fetchedAt == old.fetchedAt {
                result.nezhaCatalog = old
            }
            if var catalog = result.nezhaCatalog {
                catalog.coverage = catalog.coverage.filter { fetched.statuses[$0.key] != nil }
                result.nezhaCatalog = catalog
            }
        }
        if instance.adapterID == "komari", result.pingTasks == nil, let tasks = snapshot(for: id)?.pingTasks {
            result.inheritPingTasks(tasks)
        }
        if let data = try? JSONEncoder().encode(result) {
            defaults.set(data, forKey: cacheKey(instance))
        }
        return result
    }

    func confirmLatencies(_ samples: [ProbeLatency], for node: String, in instance: ProbeInstance) {
        guard instance.adapterID == "nezha", isCurrent(instance), instance.nezhaFailure == nil,
              var snapshot = snapshot(for: instance.id), snapshot.statuses[node] != nil else { return }
        var catalog = snapshot.nezhaCatalog ?? NezhaCatalog(tasks: [], fetchedAt: .distantPast)
        catalog.confirm(samples, for: node)
        guard snapshot.nezhaCatalog != catalog else { return }
        snapshot.nezhaCatalog = catalog
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: cacheKey(instance)) }
    }

    /// nil 表示按数量自动选择。
    var prefersCompactList: Bool? {
        get { defaults.object(forKey: Key.density) as? Bool }
        set { defaults.set(newValue, forKey: Key.density) }
    }

    var sort: ProbeListSort {
        get { defaults.string(forKey: Key.sort).flatMap(ProbeListSort.init(rawValue:)) ?? .problemsFirst }
        set { defaults.set(newValue.rawValue, forKey: Key.sort) }
    }

    static let refreshIntervalOptions: [TimeInterval] = [3, 5, 10, 30, 60]
    static let defaultRefreshInterval: TimeInterval = 10

    /// 自动刷新间隔（秒），只接受预设档位。
    var refreshInterval: TimeInterval {
        get {
            let value = defaults.double(forKey: Key.refreshInterval)
            return Self.refreshIntervalOptions.contains(value) ? value : Self.defaultRefreshInterval
        }
        set { defaults.set(newValue, forKey: Key.refreshInterval) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(instances) {
            defaults.set(data, forKey: Key.instances)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        // 增删改探针后小组件立即跟着变，不用等下一次定时刷新。
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
