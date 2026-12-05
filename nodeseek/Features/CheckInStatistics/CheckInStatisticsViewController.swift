import SwiftUI
import UIKit

final class CheckInStatisticsViewController: UIHostingController<CheckInStatisticsRoot> {
    init() {
        super.init(rootView: CheckInStatisticsRoot())
        title = UserContentL10n.text("签到统计")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct CheckInStatisticsRoot: View {
    @State private var identity: CheckInIdentity?
    @State private var resolved = false
    @State private var revision = 0

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            if let identity {
                CheckInStatisticsScreen(model: .shared(for: identity)).id(identity.session)
            } else if resolved {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text(UserContentL10n.text("登录后可查看签到统计"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            } else {
                ProgressView()
            }
        }
        .task(id: revision) {
            let next = await CurrentAccountStore.shared.checkInIdentity()
            guard !Task.isCancelled else { return }
            identity = next
            resolved = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .nodeSeekAccountSessionDidChange)) { _ in
            identity = nil
            resolved = false
            revision += 1
        }
    }
}

struct CheckInStatisticsScreen: View {
    private struct SnapshotKey: Equatable {
        let revision: Int
        let scope: CheckInStatisticsScope
        let period: DateInterval
    }

    @ObservedObject var model: CheckInStatisticsModel
    @State private var scope: CheckInStatisticsScope = .last30Days
    @State private var anchor = Date()
    @State private var selectedPoint: CheckInChartPoint?
    @State private var cachedSnapshot: (key: SnapshotKey, snapshot: CheckInPeriodSnapshot)?
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.colorScheme) private var colorScheme
    @State private var pointOffset = AppTextSizeSettings.shared.pointOffset
    @ScaledMetric(relativeTo: .body) private var fontScale: CGFloat = 1
    private let calendar = CheckInLedger.calendar

    private func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: AppTextSizeSettings.adjustedPointSize(basePointSize: size, pointOffset: pointOffset) * fontScale, weight: weight)
    }

    var body: some View {
        let now = Date()
        let activePeriod = CheckInLedger.period(for: scope, anchor: anchor, now: now)
        let snapshotKey = SnapshotKey(revision: model.ledgerRevision, scope: scope, period: activePeriod)
        let snap = cachedSnapshot?.key == snapshotKey
            ? cachedSnapshot!.snapshot
            : model.ledger.snapshot(in: activePeriod, scope: scope, now: now)
        let buckets = snap.buckets
        let summary = snap.summary
        let chartPoints = snap.chartPoints
        let chartRange = snap.chartRange
        let unloadedRanges = snap.unloadedRanges

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker(UserContentL10n.text("统计周期"), selection: $scope) {
                    Text(UserContentL10n.text("近 30 天")).tag(CheckInStatisticsScope.last30Days)
                    Text(UserContentL10n.text("月")).tag(CheckInStatisticsScope.month)
                    Text(UserContentL10n.text("年")).tag(CheckInStatisticsScope.year)
                }
                .pickerStyle(.segmented)
                .onChange(of: scope) { _ in selectedPoint = nil }

                if scope != .last30Days {
                    periodStepper(period: activePeriod, now: now)
                }

                statusBanner(period: activePeriod, summary: summary, now: now)

                if model.ledger.total == nil {
                    if model.loading {
                        initialLoadingCard
                    }
                } else {
                    heroChartCard(
                        period: activePeriod,
                        summary: summary,
                        points: chartPoints,
                        chartRange: chartRange,
                        unloadedRanges: unloadedRanges
                    )

                    if !scope.isYearly && summary.checkInDays > 0 {
                        luckDistributionCard(summary: summary)
                    }

                    detailSection(buckets: buckets, summary: summary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshable {
            await model.load(since: activePeriod.start, before: activePeriod.end, forceRefresh: true)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await model.load(since: activePeriod.start, before: activePeriod.end, forceRefresh: true) }
                } label: {
                    if model.loading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(model.loading)
                .accessibilityLabel(UserContentL10n.text("刷新统计"))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppTextSizeSettings.didChangeNotification)) { _ in
            pointOffset = AppTextSizeSettings.shared.pointOffset
        }
        .onAppear {
            cachedSnapshot = (snapshotKey, snap)
        }
        .onChange(of: snapshotKey) { newKey in
            cachedSnapshot = (newKey, model.ledger.snapshot(in: newKey.period, scope: newKey.scope, now: Date()))
        }
        .onChange(of: activePeriod) { target in
            selectedPoint = nil
            if !scope.isYearly {
                Task { await model.load(since: target.start, before: target.end) }
            }
        }
        .task {
            await model.load(since: activePeriod.start, before: activePeriod.end, onOpen: true)
        }
    }

    // MARK: - 顶部周期切换栏（月 / 年）

    private func periodStepper(period: DateInterval, now: Date) -> some View {
        HStack {
            Text(dateText(anchor, template: scope == .year ? "y" : "yMMMM"))
                .font(font(18, weight: .bold))
            Spacer()
            HStack(spacing: 8) {
                stepperButton(-1, period: period)
                stepperButton(1, period: period)
                    .disabled(period.end > now)
                    .opacity(period.end > now ? 0.35 : 1)
            }
        }
        .padding(.horizontal, 4)
    }

    private func stepperButton(_ direction: Int, period: DateInterval) -> some View {
        let component: Calendar.Component = scope == .year ? .year : .month
        return Button {
            if let next = calendar.date(byAdding: component, value: direction, to: period.start) {
                anchor = next
                selectedPoint = nil
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.backward" : "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(UserContentL10n.text(direction < 0 ? "上一周期" : "下一周期"))
    }

    // MARK: - 顶部内联状态横幅（未读完 / 限流 / 错误 / 同步中）

    @ViewBuilder
    private func statusBanner(period: DateInterval, summary: CheckInPeriodSummary, now: Date) -> some View {
        if model.loading && model.ledger.total != nil {
            HStack(spacing: 10) {
                ProgressView()
                Text(UserContentL10n.text("正在读取鸡腿明细"))
                    .font(font(13))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if let until = model.ledger.cooldown, until > now {
            TimelineView(.periodic(from: now, by: 1)) { context in
                if context.date < until {
                    let seconds = Int(ceil(until.timeIntervalSince(context.date)))
                    bannerCard(
                        title: String.localizedStringWithFormat(UserContentL10n.text("请求频繁，%ld 秒后可继续"), seconds),
                        subtitle: UserContentL10n.text("已保留当前已读进度"),
                        buttonTitle: nil,
                        action: {}
                    )
                } else if !summary.isComplete {
                    partialLoadBanner(period: period, summary: summary)
                }
            }
        } else if let error = model.error {
            bannerCard(
                title: error,
                subtitle: nil,
                buttonTitle: UserContentL10n.text("重试")
            ) {
                Task { await model.load(since: period.start, before: period.end) }
            }
        } else if model.ledger.total != nil && !summary.isComplete {
            partialLoadBanner(period: period, summary: summary)
        }
    }

    @ViewBuilder
    private func partialLoadBanner(period: DateInterval, summary: CheckInPeriodSummary) -> some View {
        let reachedLimit = (model.ledger.missingPage(since: period.start, before: period.end) ?? 0) > 100
        let title: String = {
            if let oldest = summary.oldestLoadedDate {
                return String(format: UserContentL10n.text("已读取至 %@"), dateText(oldest, template: "MMMd"))
            }
            return UserContentL10n.text("尚有更早流水未读取")
        }()
        let subtitle = reachedLimit
            ? UserContentL10n.text("已达到可查询的流水上限")
            : UserContentL10n.text("更早流水尚未拉取，当前为部分统计")
        bannerCard(
            title: title,
            subtitle: subtitle,
            buttonTitle: reachedLimit ? nil : UserContentL10n.text("继续统计")
        ) {
            Task { await model.load(since: period.start, before: period.end) }
        }
    }

    private func bannerCard(title: String, subtitle: String?, buttonTitle: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(font(13, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.orange : Color(red: 0.60, green: 0.33, blue: 0))
                if let subtitle {
                    Text(subtitle)
                        .font(font(11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let buttonTitle {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(font(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.orange, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.orange.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 1)
                )
        )
    }

    // MARK: - 首次加载占位卡

    private var initialLoadingCard: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(UserContentL10n.text("正在读取鸡腿明细"))
                .font(font(14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 主卡（日均主指标 + 渐变折线图 + 4 格副指标）

    private func heroChartCard(
        period: DateInterval,
        summary: CheckInPeriodSummary,
        points: [CheckInChartPoint],
        chartRange: ClosedRange<Date>,
        unloadedRanges: [ClosedRange<Date>]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heroHeader(period: period, summary: summary)

            if points.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text(UserContentL10n.text(summary.isComplete ? "暂无签到收益" : "已读取范围内暂无签到收益"))
                        .font(font(13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 128)
            } else {
                let highlight = scope.isYearly ? summary.bestMonth?.date : summary.highestDay?.date
                CheckInLineChart(
                    points: points,
                    xRange: chartRange,
                    unloadedRanges: unloadedRanges,
                    scope: scope,
                    highlightDate: highlight,
                    selectedPoint: $selectedPoint
                )
                .frame(height: sizeCategory.isAccessibilityCategory ? 200 : 146)
            }

            Divider()

            footerMetricStrip(summary: summary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func heroHeader(period: DateInterval, summary: CheckInPeriodSummary) -> some View {
        if let selected = selectedPoint {
            let delta = selected.value - Double(CheckInLuckDistribution.baselinePerDay)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedKicker(for: selected))
                        .font(font(12, weight: .semibold))
                        .foregroundStyle(.orange)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if scope.isYearly {
                            Text(formattedDecimal(selected.value))
                                .font(font(34, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                            Text(UserContentL10n.text("个/天"))
                                .font(font(14, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(selected.total.formatted(.number.sign(strategy: .always(includingZero: false))))
                                .font(font(34, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                            Text(UserContentL10n.text("个鸡腿"))
                                .font(font(14, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                deltaPill(delta: delta, isInteger: !scope.isYearly)
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(restingKicker(summary: summary))
                            .font(font(12, weight: .medium))
                            .foregroundStyle(.secondary)
                        if scope == .last30Days {
                            Text(shortRangeText(period: period))
                                .font(font(12))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(summary.dailyAverage.map(formattedDecimal) ?? "—")
                            .font(font(34, weight: .bold))
                            .monospacedDigit()
                        if summary.dailyAverage != nil {
                            Text(UserContentL10n.text("个/天"))
                                .font(font(14, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                if let delta = summary.averageDeltaVsBaseline {
                    deltaPill(delta: delta, isInteger: false)
                }
            }
        }
    }

    private func deltaPill(delta: Double, isInteger: Bool) -> some View {
        let rounded = isInteger ? delta.rounded() : (delta * 10).rounded() / 10
        let text: String
        let fg: Color
        let bg: Color
        if rounded > 0 {
            let num = isInteger ? "+\(Int(rounded))" : "+\(formattedDecimal(rounded))"
            text = String(format: UserContentL10n.text("高于保底 %@"), num)
            fg = colorScheme == .dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.11, green: 0.54, blue: 0.26)
            bg = Color.green.opacity(colorScheme == .dark ? 0.18 : 0.12)
        } else if rounded < 0 {
            let num = isInteger ? "\(Int(rounded))" : formattedDecimal(rounded)
            text = String(format: UserContentL10n.text("低于保底 %@"), num)
            fg = .secondary
            bg = Color.secondary.opacity(colorScheme == .dark ? 0.22 : 0.12)
        } else {
            text = UserContentL10n.text("持平保底")
            fg = .secondary
            bg = Color.secondary.opacity(colorScheme == .dark ? 0.22 : 0.12)
        }

        return Text(text)
            .font(font(12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(bg, in: Capsule())
    }

    private func footerMetricStrip(summary: CheckInPeriodSummary) -> some View {
        let columnCount = sizeCategory.isAccessibilityCategory ? 2 : 4
        let columns = Array(repeating: GridItem(.flexible(), alignment: .leading), count: columnCount)
        let positiveGreen = colorScheme == .dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.11, green: 0.54, blue: 0.26)

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            miniMetric(
                label: UserContentL10n.text(summary.isComplete ? (scope.isYearly ? "全年累计" : "累计") : "已读累计"),
                value: String.localizedStringWithFormat(UserContentL10n.text("%ld 个"), summary.totalDrumsticks),
                valueColor: .primary
            )
            miniMetric(
                label: UserContentL10n.text("较保底"),
                value: summary.checkInDays == 0
                    ? "—"
                    : String(format: UserContentL10n.text("%@ 个"), summary.totalDeltaVsBaseline.formatted(.number.sign(strategy: .always(includingZero: false)))),
                valueColor: summary.totalDeltaVsBaseline > 0 ? positiveGreen : .secondary
            )
            miniMetric(
                label: UserContentL10n.text(summary.isComplete ? "签到" : "已读签到"),
                value: String.localizedStringWithFormat(UserContentL10n.text("%ld 天"), summary.checkInDays),
                valueColor: .primary
            )
            if scope.isYearly {
                let bestText: String = {
                    guard let best = summary.bestMonth else { return "—" }
                    return "\(dateText(best.date, template: "MMM")) \(formattedDecimal(best.average))"
                }()
                miniMetric(label: UserContentL10n.text("最佳月"), value: bestText, valueColor: .primary)
            } else {
                let peakText = summary.highestDay.map { String.localizedStringWithFormat(UserContentL10n.text("%ld 个"), $0.amount) } ?? "—"
                miniMetric(label: UserContentL10n.text("最高"), value: peakText, valueColor: .primary)
            }
        }
    }

    private func miniMetric(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(font(11.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(font(14.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    // MARK: - 手气分布卡（近 30 天 / 月）

    private func luckDistributionCard(summary: CheckInPeriodSummary) -> some View {
        let dist = summary.distribution
        let beatPercent = Int((dist.beatingBaselineRatio * 100).rounded())
        let segments: [(label: String, count: Int, color: Color)] = [
            ("≥10", dist.jackpotDays, colorScheme == .dark ? Color.orange : Color(red: 0.88, green: 0.43, blue: 0)),
            ("6–9", dist.aboveBaselineDays, colorScheme == .dark ? Color(red: 1.0, green: 0.72, blue: 0.30) : Color(red: 1.0, green: 0.62, blue: 0.04)),
            ("=5", dist.baselineDays, Color(uiColor: colorScheme == .dark ? .systemGray2 : .systemGray3)),
            ("<5", dist.belowBaselineDays, Color(uiColor: colorScheme == .dark ? .systemGray4 : .systemGray5))
        ]
        let nonZero = segments.filter { $0.count > 0 }
        let columnCount = sizeCategory.isAccessibilityCategory ? 2 : 4
        let columns = Array(repeating: GridItem(.flexible(), alignment: .leading), count: columnCount)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                Text(UserContentL10n.text(summary.isComplete ? "手气分布" : "手气分布（已读部分）"))
                    .font(font(14, weight: .semibold))
                Spacer()
                Text(String.localizedStringWithFormat(UserContentL10n.text("%ld%% 跑赢保底"), beatPercent))
                    .font(font(12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            GeometryReader { proxy in
                let gap: CGFloat = 2
                let availableWidth = max(0, proxy.size.width - gap * CGFloat(max(0, nonZero.count - 1)))
                HStack(spacing: gap) {
                    ForEach(Array(nonZero.enumerated()), id: \.offset) { _, seg in
                        let width = availableWidth * CGFloat(seg.count) / CGFloat(max(1, dist.totalDays))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(seg.color)
                            .frame(width: max(4, width))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(seg.color)
                                .frame(width: 7, height: 7)
                            Text(seg.label)
                                .font(font(11.5))
                                .foregroundStyle(.secondary)
                        }
                        Text(String.localizedStringWithFormat(UserContentL10n.text("%ld 天"), seg.count))
                            .font(font(13, weight: .semibold))
                            .monospacedDigit()
                            .padding(.leading, 12)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 明细 / 按月手气列表

    @ViewBuilder
    private func detailSection(buckets: [CheckInLedger.Bucket], summary: CheckInPeriodSummary) -> some View {
        let rows = buckets.reversed().filter { scope.isYearly || !$0.records.isEmpty }

        HStack(alignment: .firstTextBaseline) {
            Text(UserContentL10n.text(scope.isYearly ? "按月手气" : "签到明细"))
                .font(font(13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if selectedPoint != nil {
                Text(UserContentL10n.text("松手恢复周期均值"))
                    .font(font(12))
                    .foregroundStyle(.tertiary)
            } else if scope.isYearly {
                Text(UserContentL10n.text("日均 / 累计"))
                    .font(font(12))
                    .foregroundStyle(.tertiary)
            } else if let refreshed = model.ledger.refreshedAt {
                Text(String(format: UserContentL10n.text("更新于 %@"), dateText(refreshed, template: "jmm")))
                    .font(font(12))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)

        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, bucket in
                    if scope.isYearly {
                        yearlyRow(bucket: bucket, summary: summary)
                    } else {
                        dailyRow(bucket: bucket, summary: summary)
                    }
                    if index < rows.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func dailyRow(bucket: CheckInLedger.Bucket, summary: CheckInPeriodSummary) -> some View {
        let isPeak = summary.checkInDays >= 2 && summary.highestDay?.date == bucket.start
        let isScrubbed = selectedPoint?.date == bucket.start
        let deepOrange = colorScheme == .dark ? Color.orange : Color(red: 0.88, green: 0.43, blue: 0)
        let amountColor: Color = bucket.sum >= 10 ? deepOrange : (bucket.sum < CheckInLuckDistribution.baselinePerDay ? .secondary : .primary)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(dateText(bucket.start, template: "MMMdEEE"))
                            .font(font(15, weight: .medium))
                            .foregroundStyle(isScrubbed ? Color.orange : Color.primary)
                        if !bucket.complete {
                            Text(UserContentL10n.text("部分"))
                                .font(font(10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    if bucket.records.count == 1, let record = bucket.records.first {
                        Text([dateText(record.date, template: "jmm"), record.checkInReason ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(font(12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if bucket.records.count > 1 {
                        Text(String.localizedStringWithFormat(UserContentL10n.text("共 %ld 笔签到"), bucket.records.count))
                            .font(font(12))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    if isPeak {
                        Text(UserContentL10n.text("最高"))
                            .font(font(11, weight: .semibold))
                            .foregroundStyle(deepOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Text(bucket.sum.formatted(.number.sign(strategy: .always(includingZero: false))))
                        .font(font(17, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(amountColor)
                }
            }

            if bucket.records.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(bucket.records.enumerated()), id: \.offset) { _, record in
                        HStack {
                            Text([dateText(record.date, template: "jmm"), record.checkInReason ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(font(12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(record.change.formatted(.number.sign(strategy: .always())))
                                .font(font(12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func yearlyRow(bucket: CheckInLedger.Bucket, summary: CheckInPeriodSummary) -> some View {
        let days = bucket.checkInDayCount
        let avg = bucket.dailyAverage
        let isBest = summary.bestMonth?.date == bucket.start && (avg ?? 0) > 0
        let deepOrange = colorScheme == .dark ? Color.orange : Color(red: 0.88, green: 0.43, blue: 0)
        let avgColor: Color = {
            guard let avg else { return .secondary }
            if isBest { return deepOrange }
            return avg < Double(CheckInLuckDistribution.baselinePerDay) ? .secondary : .primary
        }()

        return Button {
            anchor = bucket.start
            scope = .month
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(dateText(bucket.start, template: "MMMM"))
                            .font(font(15, weight: .medium))
                            .foregroundStyle(.primary)
                        if !bucket.complete {
                            Text(UserContentL10n.text("部分"))
                                .font(font(10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    if days > 0 {
                        Text(String.localizedStringWithFormat(UserContentL10n.text("签到 %ld 天 · 累计 %ld 个"), days, bucket.sum))
                            .font(font(12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text(UserContentL10n.text(bucket.complete ? "暂无签到收益" : "未读取"))
                            .font(font(12))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    if isBest {
                        Text(UserContentL10n.text("最佳"))
                            .font(font(11, weight: .semibold))
                            .foregroundStyle(deepOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(colorScheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Text(avg.map(formattedDecimal) ?? "—")
                        .font(font(17, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(avgColor)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 格式化辅助

    private func restingKicker(summary: CheckInPeriodSummary) -> String {
        if !summary.isComplete {
            return UserContentL10n.text("已读部分日均")
        }
        return UserContentL10n.text(scope.isYearly ? "全年日均收益" : "日均签到收益")
    }

    private func selectedKicker(for point: CheckInChartPoint) -> String {
        let label = dateText(point.date, template: scope.isYearly ? "yMMMM" : "MMMdEEE")
        return String(format: UserContentL10n.text("%@ · 已选中"), label)
    }

    private func shortRangeText(period: DateInterval) -> String {
        let end = period.end.addingTimeInterval(-1)
        return "\(dateText(period.start, template: "Md")) – \(dateText(end, template: "Md"))"
    }

    private func formattedDecimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func dateText(_ date: Date, template: String) -> String {
        CheckInDateFormatters.string(from: date, template: template)
    }
}
