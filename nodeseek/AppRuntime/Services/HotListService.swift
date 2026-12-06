import WidgetKit

enum HotListService {
    static let shared = HotListRepository(settings: .shared, loader: HotListHTTPClient.load, didFetch: { snapshot, url in
        if HotListWidgetStore.shared.save(snapshot.response, kind: snapshot.kind, source: url, fetchedAt: snapshot.fetchedAt) != nil {
            WidgetCenter.shared.reloadTimelines(ofKind: HotListWidgetStore.widgetKind)
        }
    })

    static func syncWidgetSources() {
        if HotListWidgetStore.shared.updateSources(from: .shared) {
            WidgetCenter.shared.reloadTimelines(ofKind: HotListWidgetStore.widgetKind)
        }
    }
}
