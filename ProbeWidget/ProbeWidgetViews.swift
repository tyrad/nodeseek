import SwiftUI
import WidgetKit

/// 系统着色可能覆盖状态色，始终保留数值和失败文案。
enum ProbeWidgetStyle {
    static let critical = Color("ProbeCritical")
    static let warning = Color("ProbeWarning")

    static func color(_ level: ProbePlanSummary.Level) -> Color {
        switch level {
        case .normal: return .secondary
        case .warning: return warning
        case .critical: return critical
        }
    }

    static let caption = Font.system(size: 11, weight: .semibold)
}

/// 右上角的更新时间。小组件不会每分钟重绘，写“5 分钟前”会一直停住，所以写成具体时刻。
struct UpdatedTime: View {
    let date: Date?
    var cached = false

    var body: some View {
        if let date {
            HStack(spacing: 2) {
                if cached { Image(systemName: "clock.arrow.circlepath") }
                if Calendar.current.isDateInToday(date) {
                    Text(date, format: .dateTime.hour().minute())
                } else {
                    Text(date, format: .dateTime.month(.twoDigits).day(.twoDigits))
                }
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .fixedSize()
        }
    }
}

/// 没有数据时的统一提示。
struct ProbeWidgetMessage: View {
    let data: ProbeWidgetData

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "server.rack")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(title).font(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(ProbeWidgetLink().url)
    }

    private var title: String {
        switch data.state {
        case .needsAppLaunch: return NSLocalizedString("打开 App 一次", tableName: "ProbeWidget", comment: "")
        case .noProbe: return NSLocalizedString("还没有探针", tableName: "ProbeWidget", comment: "")
        case .ready: return NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "")
        }
    }

    private var detail: String? {
        switch data.state {
        case .needsAppLaunch: return NSLocalizedString("更新后需要先打开 App，小组件才能读到探针。", tableName: "ProbeWidget", comment: "")
        case .noProbe: return NSLocalizedString("在 App 的探针页添加后显示。", tableName: "ProbeWidget", comment: "")
        case .ready: return data.panelFailures.isEmpty ? nil : data.refreshFailureText
        }
    }
}

// MARK: - 小 · 总览

extension ProbeWidgetData {
    var refreshFailureText: String {
        guard let reason = panelFailures.first?.reason, panelFailures.allSatisfy({ $0.reason == reason }) else {
            return NSLocalizedString("刷新失败，点按重试", tableName: "ProbeWidget", comment: "")
        }
        switch reason {
        case .privateSite, .unauthorized, .forbidden:
            return NSLocalizedString("面板拒绝访问", tableName: "ProbeWidget", comment: "")
        case .credentialUnavailable:
            return NSLocalizedString("无法读取凭据", tableName: "ProbeWidget", comment: "")
        case .humanVerification:
            return NSLocalizedString("面板需要人机验证", tableName: "ProbeWidget", comment: "")
        case .decoding, .unsupported, .upgradeFailed:
            return NSLocalizedString("无法识别面板数据", tableName: "ProbeWidget", comment: "")
        case .unreachable:
            return NSLocalizedString("连不上面板，点按重试", tableName: "ProbeWidget", comment: "")
        case .nodeNotFound:
            return NSLocalizedString("刷新失败，点按重试", tableName: "ProbeWidget", comment: "")
        }
    }
}

struct ProbeOverviewView: View {
    let entry: ProbeDigestEntry

    var body: some View {
        if entry.data.state != .ready || entry.data.entries.isEmpty {
            ProbeWidgetMessage(data: entry.data)
        } else {
            content.widgetURL(ProbeWidgetLink().url)
        }
    }

    private var digest: ProbeWidgetDigest { entry.digest }
    private var cached: Bool { entry.data.isCached }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(NSLocalizedString("在线服务器", tableName: "ProbeWidget", comment: ""))
                    .font(ProbeWidgetStyle.caption).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                UpdatedTime(date: entry.data.updatedAt, cached: cached)
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(cached ? "—" : "\(digest.online)").font(.system(size: 42, weight: .heavy).monospacedDigit())
                Text("/\(digest.total)").font(.system(size: 20, weight: .bold).monospacedDigit()).foregroundStyle(.secondary)
            }
            .foregroundStyle(cached ? .secondary : .primary)
            .padding(.top, 6)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            pills.padding(.top, 8)
            Spacer(minLength: 4)
            footer
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder
    private var pills: some View {
        if cached {
            ProbePill(symbol: nil, text: NSLocalizedString("缓存数据", tableName: "ProbeWidget", comment: ""))
        } else if digest.offline == 0 && digest.alerts == 0 {
            if entry.data.hasIncompleteStatus {
                ProbePill(symbol: nil, text: NSLocalizedString("部分数据不可用", tableName: "ProbeWidget", comment: ""))
            } else {
                ProbePill(symbol: "checkmark", text: NSLocalizedString("全部正常", tableName: "ProbeWidget", comment: ""))
            }
        } else {
            HStack(spacing: 5) {
                if digest.offline > 0 { ProbePill(symbol: "xmark", text: String(format: NSLocalizedString("离线 %ld", tableName: "ProbeWidget", comment: ""), digest.offline), tint: ProbeWidgetStyle.critical) }
                if digest.alerts > 0 { ProbePill(symbol: "exclamationmark", text: String(format: NSLocalizedString("告警 %ld", tableName: "ProbeWidget", comment: ""), digest.alerts), tint: ProbeWidgetStyle.warning) }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if cached {
            Text(entry.data.refreshFailureText).font(ProbeWidgetStyle.caption).foregroundStyle(.secondary)
                .lineLimit(2).minimumScaleFactor(0.85)
        } else {
            switch ProbeOverviewFooter(entries: entry.data.entries, digest: digest, hasIncompleteStatus: entry.data.hasIncompleteStatus) {
            case .issue(let issue):
                HStack(spacing: 4) {
                    if let flag = issue.flag { Text(flag) }
                    Text(issue.name).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(issue.compactValue ?? issue.value)
                        .accessibilityLabel(issue.value)
                        .foregroundStyle(issue.kind == .offline ? ProbeWidgetStyle.critical : ProbeWidgetStyle.warning)
                        .layoutPriority(1)
                }
            case .expiry(let expiry):
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                        .foregroundStyle(ProbeWidgetStyle.color(digest.nearestExpiryLevel))
                        .widgetAccentable()
                    Text(expiry.name).truncationMode(.middle)
                    Text(expiry.value).foregroundStyle(.secondary).layoutPriority(1)
                }
                .font(ProbeWidgetStyle.caption)
            case .regions(let regions):
                ViewThatFits(in: .horizontal) {
                    regionRow(regions, limit: 3)
                    regionRow(regions, limit: 3, compact: true)
                    regionRow(regions, limit: 2)
                    regionRow(regions, limit: 1)
                }
            case .none:
                EmptyView()
            }
        }
    }

    private func regionRow(_ regions: [ProbeOverviewFooter.Region], limit: Int, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 5 : (regions.count <= 2 ? 16 : 8)) {
            ForEach(regions.prefix(limit)) { region in
                HStack(spacing: compact ? 2 : 3) {
                    if let code = region.code {
                        Text(ProbeGeo.flag(for: code))
                            .font(.system(size: compact ? 12 : 14))
                    } else {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                            .accessibilityLabel(NSLocalizedString("未知地区", tableName: "ProbeWidget", comment: ""))
                    }
                    Text(region.count, format: .number)
                }
                .accessibilityElement(children: .combine)
            }
            if regions.count > limit {
                let remaining = regions.count - limit
                Text("+\(remaining.formatted())").foregroundStyle(.secondary)
                    .accessibilityLabel(String(format: NSLocalizedString("另有 %ld 个地区", tableName: "ProbeWidget", comment: ""), remaining))
            }
        }
        .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
    }
}

struct ProbePill: View {
    let symbol: String?
    let text: String
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .heavy)).foregroundStyle(tint ?? .secondary).widgetAccentable()
            }
            Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            if let tint {
                shape.fill(tint.opacity(0.16))
            } else {
                shape.fill(.quaternary)
            }
        }
    }
}

// MARK: - 中 · 负载列表

/// 每台服务器一行 CPU 和内存。离线、告警、快到期的排在前面；机器多时最后一行写其余服务器的上限。
struct ProbeAttentionView: View {
    let entry: ProbeDigestEntry

    var body: some View {
        if entry.data.state != .ready || entry.data.entries.isEmpty {
            ProbeWidgetMessage(data: entry.data)
        } else {
            content.widgetURL(ProbeWidgetLink().url)
        }
    }

    private var digest: ProbeWidgetDigest { entry.digest }
    private var board: ProbeLoadBoard {
        ProbeLoadBoard(entries: entry.data.entries, digest: digest, selectionID: entry.selectionID, now: entry.date)
    }

    private var content: some View {
        GeometryReader { proxy in
            let board = self.board
            let width = Self.meterWidth(for: proxy.size.width)
            list(board: board, meterWidth: board.latencyName == nil ? width : width - 18)
        }
    }

    /// 两组读数合计约占内容宽度的一半，其余留给名字和角标；数字列固定 36，缩的是进度条。
    /// 内容宽度：4.7 英寸约 297，6.1 英寸约 314，Pro Max 约 332。
    private static func meterWidth(for contentWidth: CGFloat) -> CGFloat {
        contentWidth >= 330 ? 82 : contentWidth >= 310 ? 76 : 72
    }

    /// 窄屏（如 4.7 英寸机型）收窄进度条，给名字和角标留位置；各行同宽，数字仍上下对齐。
    private func list(board: ProbeLoadBoard, meterWidth: CGFloat) -> some View {
        // 不足四行时每行用固定高度靠上排，满四行再均分高度。
        let compact = board.rows.count + (board.rest == nil ? 0 : 1) < 4
        return VStack(alignment: .leading, spacing: 0) {
            header(board: board).padding(.bottom, 4)
            if board.rows.isEmpty {
                Text(entry.data.panelFailures.isEmpty ? NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "")
                                                      : entry.data.refreshFailureText)
                    .font(ProbeWidgetStyle.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(board.rows) { row in
                    Link(destination: ProbeWidgetLink(instanceID: row.instanceID, nodeID: row.nodeID).url) {
                        ProbeLoadRow(row: row, meterWidth: meterWidth, latencyName: board.latencyName)
                            .loadRowHeight(compact: compact)
                    }
                }
                if let rest = board.rest {
                    Rectangle().fill(.quaternary).frame(height: 0.5)
                    ProbeLoadRestRow(rest: rest, meterWidth: meterWidth).loadRowHeight(compact: compact)
                }
                if compact { Spacer(minLength: 0) }
            }
        }
    }

    private func header(board: ProbeLoadBoard) -> some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 7, height: 7).widgetAccentable()
            Text(onlineText)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if let name = board.latencyName {
                Text(name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 76, alignment: .trailing)
                    .layoutPriority(-1)
            }
            if board.hasMetrics {
                ProbeLoadLegend(title: "CPU", tint: ProbeLoadStyle.cpu)
                ProbeLoadLegend(title: NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""), tint: ProbeLoadStyle.memory)
            } else if !board.rows.isEmpty && !entry.data.panelFailures.isEmpty {
                // 只剩缓存里的到期提醒时，图例没有意义，换成刷新失败的原因。
                Text(entry.data.refreshFailureText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            UpdatedTime(date: entry.data.updatedAt, cached: entry.data.isCached).padding(.leading, 4)
        }
    }

    private var statusColor: Color {
        if digest.offline > 0 { return ProbeWidgetStyle.critical }
        if entry.data.isCached || digest.total == 0 { return .secondary }
        return digest.online == digest.total && entry.data.panelFailures.isEmpty ? .green : ProbeWidgetStyle.warning
    }

    private var onlineText: String {
        if entry.data.isCached { return NSLocalizedString("缓存数据", tableName: "ProbeWidget", comment: "") }
        guard digest.online + digest.offline > 0 else {
            return NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: "")
        }
        if entry.data.hasIncompleteStatus {
            return String(format: NSLocalizedString("%ld 在线", tableName: "ProbeWidget", comment: ""), digest.online)
        }
        return String(format: NSLocalizedString("%ld/%ld 在线", tableName: "ProbeWidget", comment: ""), digest.online, digest.total)
    }
}

/// 负载列表的配色和阈值。
enum ProbeLoadStyle {
    static let cpu = Color.blue
    static let memory = Color.indigo
    /// 小组件只采一次样，70% 常是瞬时尖峰；80% 起才标橙，90% 标红，与关注列表的告警线一致。
    static let warningThreshold = 80.0
    static func color(_ percent: Double?, normal: Color) -> Color {
        guard let percent else { return normal }
        if percent >= ProbeWidgetDigest.alertThreshold { return ProbeWidgetStyle.critical }
        return percent >= warningThreshold ? ProbeWidgetStyle.warning : normal
    }
}

private struct ProbeLoadLegend: View {
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 8, height: 3).widgetAccentable()
            Text(title).lineLimit(1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.secondary)
    }
}

/// 一根细条加右侧百分比。拿不到数据时显示“—”。
private struct ProbeLoadMeter: View {
    let title: String
    let percent: Double?
    let tint: Color
    let width: CGFloat
    var dimmed = false

    var body: some View {
        let fraction = min(max((percent ?? 0) / 100, 0), 1)
        let color = ProbeLoadStyle.color(percent, normal: tint)
        HStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if percent != nil {
                        Capsule().fill(color).frame(width: max(3, proxy.size.width * fraction)).widgetAccentable()
                    }
                }
            }
            .frame(height: 4)
            Text(percent.map { "\(ProbeFormat.percent($0, decimals: 0))%" } ?? "—")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle((percent ?? 0) >= ProbeLoadStyle.warningThreshold ? color : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 36, alignment: .trailing)
        }
        .opacity(dimmed ? 0.6 : 1)
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(percent.map { "\(ProbeFormat.percent($0, decimals: 0))%" }
                            ?? NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: ""))
    }
}

private struct ProbeLatencyReading: View {
    let task: ProbeLatency

    var body: some View {
        let failure = NSLocalizedString(task.currentRound == .timeout ? "超时" : "失败", tableName: "ProbeWidget", comment: "")
        let value = task.latest.map {
            String(format: NSLocalizedString("%@ ms", tableName: "ProbeWidget", comment: ""),
                   $0.formatted(.number.precision(.fractionLength(0...1))))
        } ?? (task.hasFailed ? failure : "—")
        Text(value)
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color(uiColor: task.latestLevel?.color ?? .secondaryLabel))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityLabel(task.name)
            .accessibilityValue(task.hasReading ? value : NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: ""))
    }
}

private struct ProbeLoadRow: View {
    let row: ProbeLoadBoard.Row
    let meterWidth: CGFloat
    let latencyName: String?

    var body: some View {
        HStack(spacing: 7) {
            // 名字和角标单独一组占满剩余宽度，不用 Spacer，省下两段间距留给名字。
            HStack(spacing: 6) {
                if let flag = row.flag { Text(flag).font(.system(size: 12)).fixedSize() }
                Text(row.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(row.offline == nil ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let badge = row.badge { badgeView(badge).fixedSize() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let offline = row.offline {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.circle.fill").widgetAccentable().accessibilityHidden(true)
                    Text(offline).lineLimit(1)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ProbeWidgetStyle.critical)
                // 离线时长比名字更要紧，不让长名字挤掉。
                .fixedSize()
            } else {
                if let latencyName {
                    Group {
                        if let task = row.latency {
                            ProbeLatencyReading(task: task)
                        } else {
                            Text("—").font(ProbeWidgetStyle.caption).foregroundStyle(.secondary)
                                .accessibilityLabel(latencyName)
                                .accessibilityValue(NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: ""))
                        }
                    }
                    .frame(width: 50, alignment: .trailing)
                }
                ProbeLoadMeter(title: "CPU", percent: row.cpu, tint: ProbeLoadStyle.cpu, width: meterWidth)
                ProbeLoadMeter(title: NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""), percent: row.memory,
                               tint: ProbeLoadStyle.memory, width: meterWidth)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func badgeView(_ badge: ProbeLoadBoard.Row.Badge) -> some View {
        switch badge {
        case let .expiry(days):
            let text = days > 0 ? String(format: NSLocalizedString("%ld 天", tableName: "ProbeWidget", comment: ""), days)
                : days == 0 ? NSLocalizedString("今天", tableName: "ProbeWidget", comment: "")
                : NSLocalizedString("已过期", tableName: "ProbeWidget", comment: "")
            let spoken = days > 0 ? String(format: NSLocalizedString("%ld 天后到期", tableName: "ProbeWidget", comment: ""), days)
                : days == 0 ? NSLocalizedString("今天到期", tableName: "ProbeWidget", comment: "")
                : String(format: NSLocalizedString("已过期 %ld 天", tableName: "ProbeWidget", comment: ""), -days)
            label(symbol: "clock", text: text, spoken: spoken, tint: days < 0 ? ProbeWidgetStyle.critical : ProbeWidgetStyle.warning)
        case let .traffic(percent, isOver):
            let value = ProbeFormat.percent(percent, decimals: 0)
            let text = isOver ? NSLocalizedString("超额", tableName: "ProbeWidget", comment: "") : "\(value)%"
            // 超额时不沿用 0…100 的钳位结果，避免旁白把超额读成 100%。
            let spokenValue = isOver && percent.isFinite ? String(format: "%.0f", max(percent.rounded(), 101)) : value
            label(symbol: "chart.pie.fill", text: text,
                  spoken: String(format: NSLocalizedString("流量 %@%%", tableName: "ProbeWidget", comment: ""), spokenValue),
                  tint: isOver ? ProbeWidgetStyle.critical : ProbeWidgetStyle.warning)
        case let .disk(percent):
            let value = "\(ProbeFormat.percent(percent, decimals: 0))%"
            label(symbol: "internaldrive", text: value,
                  spoken: String(format: NSLocalizedString("%@ %@", tableName: "ProbeWidget", comment: ""),
                                 NSLocalizedString("硬盘", tableName: "ProbeWidget", comment: ""), value),
                  tint: ProbeWidgetStyle.critical)
        }
    }

    private func label(symbol: String, text: String, spoken: String, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).widgetAccentable()
            Text(text).monospacedDigit()
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}

/// 列表放不下的服务器：有需要关注的只提示台数，否则给出 CPU 和内存的上限。
private struct ProbeLoadRestRow: View {
    let rest: ProbeLoadBoard.Rest
    let meterWidth: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            if rest.attention > 0 {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ProbeWidgetStyle.warning).widgetAccentable().accessibilityHidden(true)
                Text(String(format: NSLocalizedString("另有 %ld 台需要关注", tableName: "ProbeWidget", comment: ""), rest.attention))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ProbeWidgetStyle.warning)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                Text(String(format: NSLocalizedString("其余 %ld 台都不超过", tableName: "ProbeWidget", comment: ""), rest.count))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                ProbeLoadMeter(title: "CPU", percent: rest.cpuMax, tint: ProbeLoadStyle.cpu, width: meterWidth, dimmed: true)
                ProbeLoadMeter(title: NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""), percent: rest.memoryMax,
                               tint: ProbeLoadStyle.memory, width: meterWidth, dimmed: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func loadRowHeight(compact: Bool) -> some View {
        Group {
            if compact { frame(height: 26) } else { frame(minHeight: 22, maxHeight: .infinity) }
        }
    }
}

// MARK: - 小 · 单台

struct ProbeServerView: View {
    let entry: ProbeServerEntry

    var body: some View {
        switch entry.state {
        case let .noData(data):
            ProbeWidgetMessage(data: data)
        case .missing:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "questionmark.circle").font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(NSLocalizedString("这台服务器已不在面板上", tableName: "ProbeWidget", comment: "")).font(.system(size: 13, weight: .semibold))
                Text(NSLocalizedString("长按小组件重新选择。", tableName: "ProbeWidget", comment: "")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(ProbeWidgetLink().url)
        case let .ready(server):
            ProbeServerContent(server: server, updatedAt: entry.updatedAt, trend: entry.trend, now: entry.date, latency: entry.latency)
                .widgetURL(ProbeWidgetLink(instanceID: server.instanceID, nodeID: server.server.node.id).url)
        }
    }
}

private struct ProbeServerContent: View {
    let server: ProbeListEntry
    let updatedAt: Date?
    let trend: [Double]
    let now: Date
    let latency: ProbeLatency?

    private var metrics: ProbeMetrics? { server.server.status?.metrics }
    private var plan: ProbePlanSummary? { ProbePlanSummary(plan: server.server.node.plan, metrics: metrics, now: now) }
    private var historical: Bool { server.isStale && server.showsWidgetMetrics }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text([server.flag, server.displayName].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1).truncationMode(.middle)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                UpdatedTime(date: updatedAt, cached: server.isStale && !historical)
            }
            Spacer(minLength: 4)
            if server.showsWidgetMetrics {
                cpu(compact: (historical || latency != nil) && plan?.expiry != nil)
                ProbeMeterRow(title: NSLocalizedString("内存", tableName: "ProbeWidget", comment: ""), percent: metrics?.memPercent).padding(.top, 6)
                ProbeMeterRow(title: NSLocalizedString("硬盘", tableName: "ProbeWidget", comment: ""), percent: metrics?.diskPercent).padding(.top, 4)
            } else {
                status
            }
            Spacer(minLength: 4)
            if historical {
                Label(NSLocalizedString("数据已过期", tableName: "ProbeWidget", comment: ""), systemImage: "clock.arrow.circlepath")
                    .font(ProbeWidgetStyle.caption)
                    .foregroundStyle(ProbeWidgetStyle.warning)
                    .lineLimit(1)
                if plan?.expiry != nil { footer.padding(.top, 3) }
            } else if let latency {
                HStack(spacing: 4) {
                    Text(latency.name)
                        .font(ProbeWidgetStyle.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    ProbeLatencyReading(task: latency).layoutPriority(1)
                }
                if plan?.expiry != nil { footer.padding(.top, 3) }
            } else {
                footer
            }
        }
    }

    private func cpu(compact: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            let layout = compact
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                Text("CPU").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(ProbeFormat.percent(metrics?.cpuPercent)).font(.system(size: compact ? 19 : 28, weight: .heavy).monospacedDigit())
                    if metrics?.cpuPercent != nil {
                        Text("%").font(.system(size: 13, weight: .bold))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .fixedSize(horizontal: true, vertical: false)
            if trend.count >= 2 {
                ProbeSparkline(values: trend)
                    .stroke(.primary.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(height: compact ? 16 : 26)
                    .padding(.bottom, 4)
            }
        }
    }

    /// 只有新快照才能确认离线。
    private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            let offline = !server.isStale && server.server.availability == .offline
            Image(systemName: offline ? "xmark" : "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(offline ? ProbeWidgetStyle.critical : .secondary)
                .widgetAccentable()
            Text(offline ? ProbeWidgetDigest.offlineText(since: server.server.status?.sampledAt, now: now)
                         : server.isStale ? NSLocalizedString("连不上面板", tableName: "ProbeWidget", comment: "") : NSLocalizedString("暂无数据", tableName: "ProbeWidget", comment: ""))
                .font(.system(size: 17, weight: .bold))
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let plan, let expiry = plan.expiry {
            HStack(spacing: 3) {
                if plan.expiryLevel != .normal {
                    Image(systemName: "clock").foregroundStyle(ProbeWidgetStyle.color(plan.expiryLevel)).widgetAccentable()
                }
                Text(expiry).foregroundStyle(.secondary)
            }
            .font(ProbeWidgetStyle.caption)
            .lineLimit(1)
        } else {
            Text(server.instanceName).font(ProbeWidgetStyle.caption).foregroundStyle(.tertiary).lineLimit(1)
        }
    }
}

private struct ProbeMeterRow: View {
    let title: String
    let percent: Double?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary).frame(minWidth: 26, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.primary).frame(width: proxy.size.width * min(max((percent ?? 0) / 100, 0), 1))
                }
            }
            .frame(height: 5)
            Text(percent.map { "\(ProbeFormat.percent($0, decimals: 0))%" } ?? "—")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .frame(width: 30, alignment: .trailing)
        }
    }
}

/// 折线按自身的最小、最大值拉伸，只看形状。
struct ProbeSparkline: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2, let low = values.min(), let high = values.max() else { return path }
        let span = max(high - low, 1)
        for (index, value) in values.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let y = rect.maxY - rect.height * CGFloat((value - low) / span)
            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}
