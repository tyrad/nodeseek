import AppIntents
import SwiftUI
import WidgetKit

extension HotListKind: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "榜单" }
    static var caseDisplayRepresentations: [HotListKind: DisplayRepresentation] {
        [.realtime: "实时榜", .daily: "日榜", .weekly: "周榜"]
    }

    var displayTitle: LocalizedStringKey {
        switch self {
        case .realtime: "实时榜"
        case .daily: "日榜"
        case .weekly: "周榜"
        }
    }

    var widgetURL: URL { URL(string: "nsconnect://hot/\(rawValue)")! }
}

struct HotListWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择榜单"
    @Parameter(title: "榜单", default: .daily) var kind: HotListKind
}

struct HotListWidgetEntry: TimelineEntry {
    let date: Date
    let kind: HotListKind
    let snapshot: HotListWidgetSnapshot?
    let avatars: [Int: Data]

    static func sample(kind: HotListKind) -> Self {
        let now = Date()
        let entries = (1...6).map { index in
            HotListEntry(postID: index, title: NSLocalizedString("hot.sample.\(index)", comment: ""),
                         authorName: ["North", "Orion", "Pine", "Netwalker", "Mikan", "Lin"][index - 1],
                         authorID: nil, postedAt: nil, viewCount: 0, commentCount: 24 - index * 3, categorySlug: "tech", score: 0)
        }
        return Self(date: now, kind: kind, snapshot: .init(source: kind.defaultURL, fetchedAt: now, updatedAt: now, entries: entries), avatars: [:])
    }
}

struct HotListWidgetProvider: AppIntentTimelineProvider {
    private let store = HotListWidgetStore.shared

    func placeholder(in context: Context) -> HotListWidgetEntry { .sample(kind: .daily) }

    func snapshot(for configuration: HotListWidgetIntent, in context: Context) async -> HotListWidgetEntry {
        if context.isPreview { return .sample(kind: configuration.kind) }
        return entry(for: configuration.kind, now: Date(), family: context.family)
    }

    func timeline(for configuration: HotListWidgetIntent, in context: Context) async -> Timeline<HotListWidgetEntry> {
        let kind = configuration.kind
        let now = Date()
        let cached = entry(for: kind, now: now, family: context.family)
        if let deadline = cached.snapshot?.nextRefresh(for: kind, now: now) {
            return Timeline(entries: [cached], policy: .after(deadline))
        }
        let url = store.source(for: kind)
        do {
            let data = try await HotListHTTPClient.load(url)
            let response = try HotListDecoder.decode(data)
            store.save(response, kind: kind, source: url, fetchedAt: now)
        } catch {
            // 离线或接口失败时继续展示缓存。
        }
        let finishedAt = Date()
        let result = entry(for: kind, now: finishedAt, family: context.family)
        let deadline = result.snapshot?.nextRefresh(for: kind, now: finishedAt) ?? finishedAt.addingTimeInterval(15 * 60)
        return Timeline(entries: [result], policy: .after(deadline))
    }

    private func entry(for kind: HotListKind, now: Date, family: WidgetFamily) -> HotListWidgetEntry {
        let snapshot = store.snapshot(for: kind)
        var avatars: [Int: Data] = [:]
        if family == .systemLarge, let snapshot {
            for (index, post) in snapshot.entries.enumerated() {
                if let id = post.authorID, let data = store.avatar(for: id, kind: kind, rank: index + 1) {
                    avatars[id] = data
                }
            }
        }
        return .init(date: now, kind: kind, snapshot: snapshot, avatars: avatars)
    }
}

struct HotListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: HotListWidgetStore.widgetKind, intent: HotListWidgetIntent.self, provider: HotListWidgetProvider()) { entry in
            HotListWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("NodeSeek 热榜")
        .description("在桌面查看热门帖子，点按标题直接阅读。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct HotListWidgetView: View {
    let entry: HotListWidgetEntry
    @Environment(\.widgetFamily) private var family
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 14.0
    @ScaledMetric(relativeTo: .caption2) private var infoSize = 11.0
    private var large: Bool { family == .systemLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Link(destination: entry.kind.widgetURL) {
                HStack(spacing: 6) {
                    Image("HotListMark").resizable().frame(width: 17, height: 17).accessibilityHidden(true)
                    Text(entry.kind.displayTitle).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    if let snapshot = entry.snapshot {
                        Text(snapshot.updatedAt ?? snapshot.fetchedAt, style: .time).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            if let snapshot = entry.snapshot, !snapshot.entries.isEmpty {
                GeometryReader { bounds in
                    let height = large ? ceil(titleSize * 1.25 + max(infoSize * 1.3, 16) + 4) : ceil(titleSize * 1.35 + 2)
                    let count = min(large ? 6 : 4, max(1, Int(bounds.size.height / height)), snapshot.entries.count)
                    VStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { index in
                            let post = snapshot.entries[index]
                            Link(destination: URL(string: "nsconnect://post/\(post.postID)-1")!) {
                                row(post, rank: index + 1)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            if index + 1 < count { Divider() }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            } else {
                Text(entry.snapshot == nil ? LocalizedStringKey("热榜暂时无法更新") : LocalizedStringKey("暂无热门帖子"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .widgetURL(entry.kind.widgetURL)
    }

    private func row(_ post: HotListEntry, rank: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(rank.formatted()).font(.caption.monospacedDigit().weight(.semibold))
                .frame(minWidth: 18).foregroundStyle(rank == 1 ? Color(uiColor: .systemTeal) : .secondary)
                .background(rank == 1 ? Color(uiColor: .systemTeal).opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: post.title).font(.system(size: titleSize, weight: large ? .semibold : .medium))
                if large {
                    HStack(spacing: 4) {
                        if let id = post.authorID, let data = entry.avatars[id], let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 16, height: 16)
                                .clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
                        }
                        if !post.authorName.isEmpty { Text(verbatim: post.authorName) }
                        if let slug = post.categorySlug, !slug.isEmpty {
                            if !post.authorName.isEmpty { Text(verbatim: "·").accessibilityHidden(true) }
                            Text(verbatim: Bundle.main.localizedString(forKey: "hot.category.\(slug)", value: slug, table: nil))
                                .layoutPriority(1)
                        }
                        Spacer(minLength: 3)
                        Text("\(post.commentCount) 回复").monospacedDigit().layoutPriority(2)
                    }
                    .font(.system(size: infoSize)).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
    }
}
