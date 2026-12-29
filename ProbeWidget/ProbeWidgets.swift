import SwiftUI
import WidgetKit

@main
struct ProbeWidgetBundle: WidgetBundle {
    var body: some Widget {
        ProbeOverviewWidget()
        ProbeResourcesWidget()
        HotListWidget()
        ProbeServerWidget()
        ProbeAttentionWidget()
    }
}

// MARK: - 总览 / 关注列表

struct ProbeDigestEntry: TimelineEntry {
    let date: Date
    let data: ProbeWidgetData
    let digest: ProbeWidgetDigest
    var selectionID: String? = nil
}

struct ProbeDigestProvider: AppIntentTimelineProvider {
    var sample: () -> ProbeDigestEntry = { ProbeWidgetSample.digestEntry }

    func placeholder(in context: Context) -> ProbeDigestEntry {
        sample()
    }

    func snapshot(for configuration: ProbeScopeIntent, in context: Context) async -> ProbeDigestEntry {
        if context.isPreview { return sample() }
        return await entry(for: configuration, forceRefresh: false)
    }

    func timeline(for configuration: ProbeScopeIntent, in context: Context) async -> Timeline<ProbeDigestEntry> {
        let entry = await entry(for: configuration, forceRefresh: true)
        return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(entry.data.refreshInterval)))
    }

    private func entry(for configuration: ProbeScopeIntent, forceRefresh: Bool) async -> ProbeDigestEntry {
        let now = Date()
        let task = configuration.latency?.task
        let matches = configuration.probe == nil || configuration.probe?.id == task?.instanceID
        let data = await ProbeWidgetSource.load(instanceID: configuration.probe?.id, now: now, forceRefresh: forceRefresh,
                                                selection: matches && task?.nodeID == nil ? task : nil)
        return ProbeDigestEntry(date: now, data: data, digest: ProbeWidgetDigest(entries: data.entries, now: now),
                                selectionID: matches ? task?.id : nil)
    }
}

struct ProbeOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ProbeSharedStorage.WidgetKind.overview, intent: ProbeScopeIntent.self, provider: ProbeDigestProvider()) { entry in
            ProbeOverviewView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("服务器总览")
        .description("查看在线数量、地区分布、离线和告警，以及到期提醒。")
        .supportedFamilies([.systemSmall])
    }
}

struct ProbeResourcesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ProbeSharedStorage.WidgetKind.resources, intent: ProbeScopeIntent.self,
                               provider: ProbeDigestProvider(sample: { ProbeWidgetSample.resourcesEntry })) { entry in
            ProbeResourcesView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("资源总览")
        .description("在线服务器的平均 CPU、内存和硬盘使用率，以及离线或最忙的服务器。")
        .supportedFamilies([.systemSmall])
    }
}

struct ProbeAttentionWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ProbeSharedStorage.WidgetKind.attention, intent: ProbeScopeIntent.self, provider: ProbeDigestProvider()) { entry in
            ProbeAttentionView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("需要关注")
        .description("每台服务器的 CPU 和内存，离线、负载过高、快到期和流量快用完的排在前面。")
        .supportedFamilies([.systemMedium])
    }
}

// MARK: - 单台

struct ProbeServerEntry: TimelineEntry {
    enum State {
        case ready(ProbeListEntry)
        /// 选过的服务器已经不在面板上。
        case missing
        case noData(ProbeWidgetData)
    }

    let date: Date
    let state: State
    let updatedAt: Date?
    let trend: [Double]
    let refreshInterval: TimeInterval
    var latency: ProbeLatency? = nil
}

struct ProbeServerProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ProbeServerEntry {
        ProbeWidgetSample.serverEntry
    }

    func snapshot(for configuration: ProbeServerIntent, in context: Context) async -> ProbeServerEntry {
        if context.isPreview { return ProbeWidgetSample.serverEntry }
        return await entry(for: configuration, forTimeline: false)
    }

    func timeline(for configuration: ProbeServerIntent, in context: Context) async -> Timeline<ProbeServerEntry> {
        let entry = await entry(for: configuration, forTimeline: true)
        return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(entry.refreshInterval)))
    }

    private func entry(for configuration: ProbeServerIntent, forTimeline: Bool) async -> ProbeServerEntry {
        let now = Date()
        let picked = configuration.server
        let task = configuration.latency?.task
        let matches = picked != nil && picked?.instanceID == task?.instanceID && picked.flatMap { ProbeWidgetLink(entryID: $0.id)?.nodeID } == task?.nodeID
        let data = await ProbeWidgetSource.load(instanceID: picked?.instanceID, now: now, forceRefresh: forTimeline,
                                                selection: matches ? task : nil)
        guard data.state == .ready, let first = data.entries.first else {
            return ProbeServerEntry(date: now, state: .noData(data), updatedAt: nil, trend: [], refreshInterval: data.refreshInterval)
        }
        let entry: ProbeListEntry
        if let picked {
            guard let found = data.entries.first(where: { $0.id == picked.id }) else {
                return ProbeServerEntry(date: now, state: .missing, updatedAt: data.updatedAt, trend: [], refreshInterval: data.refreshInterval)
            }
            entry = found
        } else {
            entry = first
        }
        let trend = forTimeline && !entry.isStale && Date().timeIntervalSince(now) < 4
            ? await ProbeWidgetSource.cpuTrend(instanceID: entry.instanceID, nodeID: entry.server.node.id)
            : []
        let latency = picked == nil ? nil : entry.widgetLatency(selectionID: configuration.latency?.task?.id)
        return ProbeServerEntry(date: now, state: .ready(entry), updatedAt: entry.updatedAt, trend: trend,
                                refreshInterval: data.refreshInterval, latency: latency)
    }
}

struct ProbeServerWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ProbeSharedStorage.WidgetKind.server, intent: ProbeServerIntent.self, provider: ProbeServerProvider()) { entry in
            ProbeServerView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("单台服务器")
        .description("一台服务器的 CPU 趋势、内存、硬盘和到期。长按可选择服务器。")
        .supportedFamilies([.systemSmall])
    }
}
