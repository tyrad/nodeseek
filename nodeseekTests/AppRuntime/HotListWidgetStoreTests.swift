import Foundation
import Testing
@testable import nodeseek

struct HotListWidgetStoreTests {
    @Test func snapshotsKeepSixPostsPerRankingAndRejectOldSource() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HotListWidgetStore(defaults: defaults, directory: directory)
        let settings = HotListSourceSettings(userDefaults: defaults)
        let custom = try #require(URL(string: "https://example.com/ranking"))
        let now = Date()
        for (offset, kind) in HotListKind.allCases.enumerated() {
            let entries = (1...9).map { n in
                HotListEntry(postID: offset * 10 + n, title: "帖子", authorName: "作者", authorID: n,
                             postedAt: nil, viewCount: 1, commentCount: 2, categorySlug: "tech", score: 3)
            }
            store.save(.init(updatedAt: now, entries: entries), kind: kind, source: kind.defaultURL, fetchedAt: now)
        }
        for (offset, kind) in HotListKind.allCases.enumerated() {
            let cached = try #require(store.snapshot(for: kind))
            #expect(cached.entries.map(\.postID) == (1...6).map { offset * 10 + $0 })
        }
        settings.setURLs([.daily: custom])
        #expect(store.updateSources(from: settings))
        #expect(store.snapshot(for: .daily) == nil)
        #expect(store.snapshot(for: .weekly) != nil)
        #expect(store.save(.init(updatedAt: nil, entries: []), kind: .daily, source: HotListKind.daily.defaultURL, fetchedAt: now) == nil)
    }

    @Test func overlappingWritersKeepTheNewestAcceptedSnapshot() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let app = HotListWidgetStore(defaults: defaults, directory: directory)
        let widget = HotListWidgetStore(defaults: defaults, directory: directory)
        let url = HotListKind.weekly.defaultURL
        let now = Date()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let time = now.addingTimeInterval(Double(index))
                    let writer = index.isMultiple(of: 2) ? app : widget
                    writer.save(.init(updatedAt: time, entries: []), kind: .weekly, source: url, fetchedAt: time)
                }
            }
        }
        let newest = now.addingTimeInterval(11)
        #expect(widget.snapshot(for: .weekly)?.updatedAt == newest)
        #expect(widget.save(.init(updatedAt: nil, entries: []), kind: .weekly, source: url, fetchedAt: now) == nil)
        #expect(app.save(.init(updatedAt: now, entries: []), kind: .weekly, source: url, fetchedAt: newest.addingTimeInterval(1)) == nil)
        #expect(app.snapshot(for: .weekly)?.fetchedAt == newest)
    }

    @Test func legacyCustomSourceCanBeReadOfflineAndThenRefreshed() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let url = URL(string: "https://example.com/weekly")!
        let now = Date()
        defaults.set(["weekly": url.absoluteString], forKey: "hotWidget.sources")
        let legacy = HotListWidgetSnapshot(source: url, fetchedAt: now, updatedAt: now, entries: [])
        defaults.set(try JSONEncoder().encode(legacy), forKey: "hotWidget.weekly")

        let store = HotListWidgetStore(defaults: defaults, directory: directory)
        #expect(store.source(for: .weekly) == url)
        #expect(store.snapshot(for: .weekly)?.fetchedAt == now)
        let serverDate = now.addingTimeInterval(-300)
        store.save(.init(updatedAt: serverDate, entries: []), kind: .weekly, source: url, fetchedAt: now.addingTimeInterval(1))
        #expect(store.snapshot(for: .weekly)?.updatedAt == serverDate)
    }

    @Test func earlyTimelineReloadKeepsEachOriginalDeadline() {
        let start = Date()
        for (kind, seconds) in [(HotListKind.realtime, 1800.0), (.daily, 3600.0), (.weekly, 10800.0)] {
            let snapshot = HotListWidgetSnapshot(source: kind.defaultURL, fetchedAt: start, updatedAt: nil, entries: [])
            let deadline = start.addingTimeInterval(seconds)
            #expect(snapshot.nextRefresh(for: kind, now: start.addingTimeInterval(120)) == deadline)
            #expect(snapshot.nextRefresh(for: kind, now: deadline) == nil)
        }
    }
}
