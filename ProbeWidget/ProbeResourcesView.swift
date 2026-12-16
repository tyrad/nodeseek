import SwiftUI
import WidgetKit

struct ProbeResourcesView: View {
    let entry: ProbeDigestEntry

    var body: some View {
        if entry.data.state != .ready {
            ProbeWidgetMessage(data: entry.data)
        } else {
            let averages = ProbeResourceAverages(entries: entry.data.entries)
            VStack(spacing: 0) {
                header
                Spacer(minLength: 5)
                HStack(spacing: 5) {
                    ProbeResourceRing(title: "CPU", percent: averages.cpu, tint: .blue)
                    ProbeResourceRing(title: NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""),
                                      percent: averages.memory, tint: .indigo)
                    ProbeResourceRing(title: NSLocalizedString("硬盘", tableName: "ProbeWidget", comment: ""),
                                      percent: averages.disk, tint: .teal)
                }
                Spacer(minLength: 5)
                Divider().padding(.bottom, 7)
                footer
                    .font(ProbeWidgetStyle.caption.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .widgetURL(ProbeWidgetLink().url)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Circle().fill(statusColor).frame(width: 8, height: 8).widgetAccentable()
            Text(onlineText)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            UpdatedTime(date: entry.data.updatedAt, cached: entry.data.isCached)
        }
    }

    private var statusColor: Color {
        if entry.digest.offline > 0 { return .red }
        if entry.data.isCached || entry.digest.total == 0 { return .secondary }
        return entry.digest.online == entry.digest.total && entry.data.panelFailures.isEmpty ? .green : .orange
    }

    private var onlineText: String {
        let digest = entry.digest
        if entry.data.isCached { return NSLocalizedString("缓存数据", tableName: "ProbeWidget", comment: "") }
        guard digest.online + digest.offline > 0 else {
            return NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "")
        }
        if entry.data.hasIncompleteStatus {
            return String(format: NSLocalizedString("%ld 在线", tableName: "ProbeWidget", comment: ""), digest.online)
        }
        return String(format: NSLocalizedString("%ld/%ld 在线", tableName: "ProbeWidget", comment: ""), digest.online, digest.total)
    }

    @ViewBuilder
    private var footer: some View {
        switch ProbeResourceSpotlight.pick(from: entry.data.entries) {
        case let .offline(server, _):
            HStack(spacing: 4) {
                serverName(server)
                Text(ProbeWidgetDigest.offlineText(since: server.server.status?.sampledAt, now: entry.date))
                    .foregroundStyle(.red).layoutPriority(1)
            }
        case let .busiest(server, metric, percent):
            HStack(spacing: 3) {
                Text(NSLocalizedString("最忙", tableName: "ProbeWidget", comment: "")).foregroundStyle(.secondary)
                serverName(server)
                let name = NSLocalizedString(metric, tableName: "ProbeWidget", comment: "")
                let value = (percent / 100).formatted(.percent.precision(.fractionLength(0)))
                Text(String(format: NSLocalizedString("%@ %@", tableName: "ProbeWidget", comment: ""), name, value))
                    .foregroundStyle(usageColor(percent, normal: .primary)).layoutPriority(1)
            }
        case nil:
            Text(entry.data.panelFailures.isEmpty ? NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "")
                                                  : entry.data.refreshFailureText)
                .foregroundStyle(.secondary)
        }
    }

    private func serverName(_ server: ProbeListEntry) -> some View {
        Text(server.displayName)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func usageColor(_ percent: Double?, normal: Color) -> Color {
    switch ProbeUsageLevel(percent: percent) {
    case .normal: return normal
    case .warning: return .orange
    case .critical: return .red
    }
}

private struct ProbeResourceRing: View {
    let title: String
    let percent: Double?
    let tint: Color

    var body: some View {
        let fraction = min(max((percent ?? 0) / 100, 0), 1)
        let value = percent == nil ? "—" : fraction.formatted(.percent.precision(.fractionLength(0)))
        VStack(spacing: 4) {
            Circle()
                .strokeBorder(.quaternary, lineWidth: 4)
                .overlay {
                    Circle().inset(by: 2)
                        .trim(from: 0, to: fraction)
                        .stroke(usageColor(percent, normal: tint), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .widgetAccentable()
                }
                .overlay {
                    Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 5)
                }
                .aspectRatio(1, contentMode: .fit)
            Text(title).font(ProbeWidgetStyle.caption).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(percent == nil ? NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "") : value)
    }
}
