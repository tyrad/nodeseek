import Foundation

extension HotListKind {
    nonisolated var widgetReloadInterval: TimeInterval {
        switch self {
        case .realtime: 30 * 60
        case .daily: 60 * 60
        case .weekly: 3 * 60 * 60
        }
    }
}

nonisolated struct HotListWidgetSnapshot: Codable, Sendable {
    let source: URL
    let fetchedAt: Date
    let updatedAt: Date?
    let entries: [HotListEntry]

    func nextRefresh(for kind: HotListKind, now: Date) -> Date? {
        let deadline = fetchedAt.addingTimeInterval(kind.widgetReloadInterval)
        return fetchedAt <= now && now < deadline ? deadline : nil
    }
}

nonisolated final class HotListWidgetStore: @unchecked Sendable {
    static let widgetKind = "HotListWidget"
    static let maxEntries = 6
    static let shared = HotListWidgetStore(
        defaults: ProbeSharedStorage.currentProcessDefaults(),
        directory: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProbeSharedStorage.appGroupID)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    )

    private struct Ranking: Codable {
        var source: URL
        var snapshot: HotListWidgetSnapshot?
    }

    private let defaults: UserDefaults
    private let directory: URL

    init(defaults: UserDefaults, directory: URL) {
        self.defaults = defaults
        self.directory = directory.appendingPathComponent("HotListWidget", isDirectory: true)
    }

    private func file(for kind: HotListKind) -> URL {
        directory.appendingPathComponent(kind.rawValue + ".json")
    }

    private func ranking(for kind: HotListKind, at url: URL) -> Ranking {
        if let data = try? Data(contentsOf: url),
           let ranking = try? JSONDecoder().decode(Ranking.self, from: data) {
            return ranking
        }
        // 升级后的首次读取沿用旧版共享偏好，离线也能显示已有榜单。
        let urls = defaults.dictionary(forKey: "hotWidget.sources") as? [String: String]
        let source = urls?[kind.rawValue].flatMap(HotListSourceSettings.validatedURL(from:)) ?? kind.defaultURL
        let legacy = defaults.data(forKey: "hotWidget.\(kind.rawValue)").flatMap {
            try? JSONDecoder().decode(HotListWidgetSnapshot.self, from: $0)
        }
        guard let legacy, legacy.source == source else { return Ranking(source: source) }
        // 旧版在接口缺少版本时把抓取时间同时写入了两个字段。
        let version = legacy.updatedAt == legacy.fetchedAt ? nil : legacy.updatedAt
        return Ranking(source: source, snapshot: .init(source: source, fetchedAt: legacy.fetchedAt,
                                                      updatedAt: version, entries: legacy.entries))
    }

    // App 和扩展共用同一份文件。把来源、版本判断和原子替换放在同一个跨进程写操作内。
    private func update(_ kind: HotListKind, transform: (inout Ranking) -> Bool) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch { return false }
        var saved = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file(for: kind), options: [], error: &error) { url in
            var ranking = self.ranking(for: kind, at: url)
            guard transform(&ranking), let data = try? JSONEncoder().encode(ranking) else { return }
            saved = (try? data.write(to: url, options: .atomic)) != nil
        }
        return saved
    }

    func source(for kind: HotListKind) -> URL {
        ranking(for: kind, at: file(for: kind)).source
    }

    func updateSources(from settings: HotListSourceSettings) -> Bool {
        var changed = false
        for kind in HotListKind.allCases {
            let source = settings.url(for: kind)
            guard source != self.source(for: kind) else { continue }
            let saved = update(kind) { ranking in
                ranking = Ranking(source: source)
                return true
            }
            if saved { changed = true }
        }
        return changed
    }

    func snapshot(for kind: HotListKind) -> HotListWidgetSnapshot? {
        ranking(for: kind, at: file(for: kind)).snapshot
    }

    @discardableResult
    func save(_ response: HotListResponse, kind: HotListKind, source: URL, fetchedAt: Date) -> HotListWidgetSnapshot? {
        let snapshot = HotListWidgetSnapshot(source: source, fetchedAt: fetchedAt, updatedAt: response.updatedAt,
                                             entries: Array(response.entries.prefix(Self.maxEntries)))
        let saved = update(kind) { ranking in
            guard ranking.source == source else { return false }
            if let current = ranking.snapshot {
                guard fetchedAt >= current.fetchedAt else { return false }
                if let version = response.updatedAt, let previous = current.updatedAt, version < previous {
                    return false
                }
            }
            ranking.snapshot = snapshot
            return true
        }
        return saved ? snapshot : nil
    }

    // 按榜单和名次只留最多 18 张缩略图，名次换人后按作者 ID 校验。
    func avatar(for id: Int, kind: HotListKind, rank: Int) -> Data? {
        let slot = defaults.dictionary(forKey: "hotWidget.avatar.\(kind.rawValue).\(rank)")
        guard slot?["id"] as? Int == id else { return nil }
        return slot?["data"] as? Data
    }

    func saveAvatar(_ data: Data, for id: Int, kind: HotListKind, rank: Int) {
        guard (1...Self.maxEntries).contains(rank) else { return }
        defaults.set(["id": id, "data": data], forKey: "hotWidget.avatar.\(kind.rawValue).\(rank)")
    }
}
