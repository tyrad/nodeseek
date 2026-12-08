import Charts
import SwiftUI

@MainActor
enum CheckInDateFormatters {
    private static var cache: [String: DateFormatter] = [:]

    static func string(from date: Date, template: String) -> String {
        let key = "\(Locale.autoupdatingCurrent.identifier)|\(template)"
        let formatter: DateFormatter
        if let existing = cache[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.calendar = CheckInLedger.calendar
            created.timeZone = CheckInLedger.calendar.timeZone
            created.setLocalizedDateFormatFromTemplate(template)
            cache[key] = created
            formatter = created
        }
        return formatter.string(from: date)
    }
}

struct CheckInChartPoint: Identifiable, Equatable {
    let date: Date
    let value: Double
    let total: Int
    let complete: Bool
    let series: Int

    var id: Date { date }
}

struct CheckInLineChart: View {
    let points: [CheckInChartPoint]
    let xRange: ClosedRange<Date>
    let unloadedRanges: [ClosedRange<Date>]
    let scope: CheckInStatisticsScope
    let highlightDate: Date?
    @Binding var selectedPoint: CheckInChartPoint?

    var body: some View {
        if #available(iOS 17.0, *) {
            CheckInSwiftChartView(
                points: points,
                xRange: xRange,
                unloadedRanges: unloadedRanges,
                scope: scope,
                highlightDate: highlightDate,
                selectedPoint: $selectedPoint
            )
        } else {
            CheckInFallbackAreaChart(
                points: points,
                xRange: xRange,
                unloadedRanges: unloadedRanges,
                scope: scope,
                highlightDate: highlightDate
            )
        }
    }

    static func selectNearestPoint(
        to target: Date,
        in points: [CheckInChartPoint],
        unloadedRanges: [ClosedRange<Date>],
        scope: CheckInStatisticsScope
    ) -> CheckInChartPoint? {
        if unloadedRanges.contains(where: { target >= $0.lowerBound && target < $0.upperBound }) {
            return nil
        }
        guard let nearest = points.min(by: {
            abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
        }) else { return nil }
        let maxDistance: TimeInterval = scope == .year ? 18 * 86400 : 3 * 86400
        return abs(nearest.date.timeIntervalSince(target)) <= maxDistance ? nearest : nil
    }

    static func yBounds(for points: [CheckInChartPoint], scope: CheckInStatisticsScope) -> (min: Double, max: Double, ticks: [Double]) {
        let baseline = Double(CheckInLuckDistribution.baselinePerDay)
        if scope == .year {
            let minVal = points.map(\.value).min() ?? 4.0
            let maxVal = points.map(\.value).max() ?? 6.5
            let minY = max(0, floor(min(3.0, minVal - 0.8)))
            let maxY = ceil(max(7.0, maxVal + 0.8))
            var ticks: [Double] = [minY, baseline, maxY]
            if maxY - baseline >= 5 {
                ticks.append(((baseline + maxY) / 2.0).rounded())
            }
            return (minY, maxY, Array(Set(ticks)).sorted())
        } else {
            let maxVal = points.map(\.value).max() ?? 8.0
            let step: Double = maxVal > 20 ? 10.0 : 5.0
            let maxY = max(10.0, ceil((maxVal + 1.0) / step) * step)
            var ticks: [Double] = [0, baseline]
            var v = 10.0
            while v <= maxY {
                ticks.append(v)
                v += step
            }
            if ticks.last != maxY { ticks.append(maxY) }
            return (0, maxY, Array(Set(ticks)).sorted())
        }
    }

    static func xTicks(for xRange: ClosedRange<Date>, scope: CheckInStatisticsScope) -> [Date] {
        let calendar = CheckInLedger.calendar
        let start = xRange.lowerBound
        let end = xRange.upperBound
        guard end > start else { return [start] }
        if scope == .year {
            let months = [1, 4, 7, 10, 12]
            let year = calendar.component(.year, from: start)
            let dates = months.compactMap { month -> Date? in
                let d = calendar.date(from: DateComponents(year: year, month: month, day: 1))
                guard let d, d >= start, d <= end else { return nil }
                return d
            }
            return dates.isEmpty ? [start, end] : dates
        } else {
            let span = end.timeIntervalSince(start)
            guard span >= 86400 * 3 else { return [start, end] }
            let d1 = calendar.startOfDay(for: start.addingTimeInterval(span / 3))
            let d2 = calendar.startOfDay(for: start.addingTimeInterval(span * 2 / 3))
            var list = [start]
            if d1 > start && d1 < end { list.append(d1) }
            if d2 > (list.last ?? start) && d2 < end { list.append(d2) }
            list.append(end)
            return list
        }
    }

    static func axisDateLabel(_ date: Date, scope: CheckInStatisticsScope) -> String {
        CheckInDateFormatters.string(from: date, template: scope == .year ? "MMM" : "Md")
    }
}

@available(iOS 17.0, *)
private struct CheckInSwiftChartView: View {
    let points: [CheckInChartPoint]
    let xRange: ClosedRange<Date>
    let unloadedRanges: [ClosedRange<Date>]
    let scope: CheckInStatisticsScope
    let highlightDate: Date?
    @Binding var selectedPoint: CheckInChartPoint?

    @State private var rawSelectedDate: Date?
    @Environment(\.colorScheme) private var colorScheme

    private let baseline = Double(CheckInLuckDistribution.baselinePerDay)

    private var chartDomainEnd: Date {
        if xRange.upperBound > xRange.lowerBound {
            return xRange.upperBound
        }
        return xRange.lowerBound.addingTimeInterval(86400)
    }

    private func showsLabel(for range: ClosedRange<Date>) -> Bool {
        let total = chartDomainEnd.timeIntervalSince(xRange.lowerBound)
        guard total > 0 else { return false }
        return range.upperBound.timeIntervalSince(range.lowerBound) / total >= 0.22
    }

    /// 仅保留点数 >= 2 的分段用于画折线与面积，避免单点分段渲染异常且确保未读空档自然断线。
    private var connectedPoints: [CheckInChartPoint] {
        let counts = Dictionary(grouping: points, by: \.series).mapValues(\.count)
        return points.filter { (counts[$0.series] ?? 0) >= 2 }
    }

    var body: some View {
        let bounds = CheckInLineChart.yBounds(for: points, scope: scope)
        let xTicks = CheckInLineChart.xTicks(for: xRange, scope: scope)
        let cardBG = Color(uiColor: .secondarySystemGroupedBackground)
        let linePoints = connectedPoints
        let areaGradient = LinearGradient(
            colors: [
                Color.orange.opacity(colorScheme == .dark ? 0.34 : 0.26),
                Color.orange.opacity(colorScheme == .dark ? 0.04 : 0.03),
                Color.orange.opacity(0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        Chart {
            ForEach(Array(unloadedRanges.enumerated()), id: \.offset) { _, unloaded in
                RectangleMark(
                    xStart: .value("未读取起", unloaded.lowerBound),
                    xEnd: .value("未读取止", unloaded.upperBound),
                    yStart: .value("下限", bounds.min),
                    yEnd: .value("上限", bounds.max)
                )
                .foregroundStyle(Color.secondary.opacity(colorScheme == .dark ? 0.12 : 0.07))
                .annotation(position: .overlay) {
                    if showsLabel(for: unloaded) {
                        Text(UserContentL10n.text("未读取区间"))
                            .font(.fixed(.caption2))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            ForEach(linePoints) { point in
                AreaMark(
                    x: .value("日期", point.date),
                    yStart: .value("底线", bounds.min),
                    yEnd: .value("收益", point.value),
                    series: .value("分段", point.series)
                )
                .interpolationMethod(.linear)
                .foregroundStyle(areaGradient)
            }

            RuleMark(y: .value("保底", baseline))
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3.5, 3.5]))
                .foregroundStyle(Color.secondary.opacity(0.75))

            ForEach(linePoints) { point in
                LineMark(
                    x: .value("日期", point.date),
                    y: .value("收益", point.value),
                    series: .value("分段", point.series)
                )
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(Color.orange)
            }

            ForEach(points) { point in
                let isSelected = point.id == selectedPoint?.id
                let isHighlight = point.date == highlightDate
                let isLatest = point.id == points.last?.id
                let showDot = isSelected || scope == .year || points.count <= 7 || isHighlight || isLatest || !point.complete
                if showDot && !isSelected {
                    PointMark(
                        x: .value("日期", point.date),
                        y: .value("收益", point.value)
                    )
                    .symbol {
                        Circle()
                            .fill(point.complete ? Color.orange : cardBG)
                            .overlay(
                                Circle()
                                    .stroke(point.complete ? cardBG : Color.orange, lineWidth: 1.6)
                            )
                            .frame(width: isHighlight ? 7.5 : 6, height: isHighlight ? 7.5 : 6)
                    }
                }
            }

            if let selected = selectedPoint {
                RuleMark(x: .value("选中", selected.date))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [2.5, 2.5]))
                    .foregroundStyle(Color.orange.opacity(0.65))

                PointMark(
                    x: .value("选中", selected.date),
                    y: .value("收益", selected.value)
                )
                .symbol {
                    ZStack {
                        Circle()
                            .fill(Color.orange.opacity(0.24))
                            .frame(width: 16, height: 16)
                        Circle()
                            .fill(Color.orange)
                            .overlay(Circle().stroke(cardBG, lineWidth: 2))
                            .frame(width: 8.5, height: 8.5)
                    }
                }
            }
        }
        .chartXScale(domain: xRange.lowerBound...chartDomainEnd)
        .chartYScale(domain: bounds.min...bounds.max)
        .chartYAxis {
            AxisMarks(position: .trailing, values: bounds.ticks) { value in
                if let num = value.as(Double.self) {
                    let isBaseline = abs(num - baseline) < 0.001
                    if !isBaseline {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color.secondary.opacity(colorScheme == .dark ? 0.16 : 0.14))
                    }
                    AxisValueLabel {
                        if isBaseline {
                            Text(UserContentL10n.text("保底5"))
                                .font(.fixed(.caption2).weight(.semibold))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(num.formatted(.number.precision(.fractionLength(0))))
                                .font(.fixed(.caption2))
                                .monospacedDigit()
                                .foregroundStyle(colorScheme == .dark ? Color.secondary.opacity(0.8) : Color.secondary.opacity(0.65))
                        }
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: xTicks) { value in
                if let date = value.as(Date.self) {
                    let isLast = date == xTicks.last && xTicks.count > 1
                    let isFirst = date == xTicks.first
                    AxisValueLabel(anchor: isLast ? .topTrailing : (isFirst ? .topLeading : .top)) {
                        Text(CheckInLineChart.axisDateLabel(date, scope: scope))
                            .font(.fixed(.caption2))
                            .monospacedDigit()
                            .foregroundStyle(colorScheme == .dark ? Color.secondary.opacity(0.8) : Color.secondary.opacity(0.65))
                    }
                }
            }
        }
        .chartXSelection(value: $rawSelectedDate)
        .onChange(of: rawSelectedDate) { _, newValue in
            guard let target = newValue else {
                selectedPoint = nil
                return
            }
            selectedPoint = CheckInLineChart.selectNearestPoint(
                to: target,
                in: points,
                unloadedRanges: unloadedRanges,
                scope: scope
            )
        }
        .sensoryFeedback(.selection, trigger: selectedPoint?.id)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // 下方明细列表提供完整的 VoiceOver 逐条浏览能力
        .accessibilityHidden(true)
    }
}

/// iOS 15–16 兜底渐变面积折线图（展示趋势与保底虚线，不抢占纵向滚动）
private struct CheckInFallbackAreaChart: View {
    let points: [CheckInChartPoint]
    let xRange: ClosedRange<Date>
    let unloadedRanges: [ClosedRange<Date>]
    let scope: CheckInStatisticsScope
    let highlightDate: Date?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let bounds = CheckInLineChart.yBounds(for: points, scope: scope)
        let xTicks = CheckInLineChart.xTicks(for: xRange, scope: scope)
        let baseline = Double(CheckInLuckDistribution.baselinePerDay)
        let cardBG = Color(uiColor: .secondarySystemGroupedBackground)
        let segments = Dictionary(grouping: points, by: \.series)
            .sorted(by: { $0.key < $1.key })
            .map(\.value)

        GeometryReader { proxy in
            let padL: CGFloat = 4
            let padR: CGFloat = 40
            let padT: CGFloat = 10
            let padB: CGFloat = 22
            let plotW = max(1, proxy.size.width - padL - padR)
            let plotH = max(1, proxy.size.height - padT - padB)
            let span = max(86400, xRange.upperBound.timeIntervalSince(xRange.lowerBound))
            let xOf: (Date) -> CGFloat = { date in
                let ratio = date.timeIntervalSince(xRange.lowerBound) / span
                return padL + plotW * CGFloat(min(max(ratio, 0), 1))
            }
            let yOf: (Double) -> CGFloat = { value in
                let ratio = (bounds.max - value) / max(0.001, bounds.max - bounds.min)
                return padT + plotH * CGFloat(min(max(ratio, 0), 1))
            }

            ZStack(alignment: .topLeading) {
                ForEach(Array(unloadedRanges.enumerated()), id: \.offset) { _, unloaded in
                    let startX = xOf(unloaded.lowerBound)
                    let endX = xOf(unloaded.upperBound)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.secondary.opacity(colorScheme == .dark ? 0.12 : 0.07))
                        .frame(width: max(0, endX - startX), height: plotH)
                        .offset(x: startX, y: padT)
                }

                ForEach(bounds.ticks, id: \.self) { tick in
                    let isBaseline = abs(tick - baseline) < 0.001
                    Path { p in
                        p.move(to: CGPoint(x: padL, y: yOf(tick)))
                        p.addLine(to: CGPoint(x: padL + plotW, y: yOf(tick)))
                    }
                    .stroke(
                        Color.secondary.opacity(isBaseline ? 0.72 : 0.14),
                        style: isBaseline ? StrokeStyle(lineWidth: 1.2, dash: [3.5, 3.5]) : StrokeStyle(lineWidth: 0.6)
                    )
                    Text(isBaseline ? UserContentL10n.text("保底5") : tick.formatted(.number.precision(.fractionLength(0))))
                        .font(.fixed(.caption2).weight(isBaseline ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isBaseline ? .secondary : .tertiary)
                        .position(x: padL + plotW + 20, y: yOf(tick))
                }

                ForEach(Array(segments.enumerated()), id: \.offset) { _, segPoints in
                    if segPoints.count >= 2 {
                        Path { p in
                            for (idx, point) in segPoints.enumerated() {
                                let pt = CGPoint(x: xOf(point.date), y: yOf(point.value))
                                if idx == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                            }
                            p.addLine(to: CGPoint(x: xOf(segPoints.last!.date), y: yOf(bounds.min)))
                            p.addLine(to: CGPoint(x: xOf(segPoints.first!.date), y: yOf(bounds.min)))
                            p.closeSubpath()
                        }
                        .fill(
                            LinearGradient(
                                colors: [Color.orange.opacity(0.26), Color.orange.opacity(0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        Path { p in
                            for (idx, point) in segPoints.enumerated() {
                                let pt = CGPoint(x: xOf(point.date), y: yOf(point.value))
                                if idx == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                            }
                        }
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    }
                }

                ForEach(points) { point in
                    let isHighlight = point.date == highlightDate
                    if isHighlight || points.count <= 7 || scope == .year || !point.complete {
                        Circle()
                            .fill(point.complete ? Color.orange : cardBG)
                            .overlay(Circle().stroke(point.complete ? cardBG : Color.orange, lineWidth: 1.6))
                            .frame(width: isHighlight ? 7.5 : 6, height: isHighlight ? 7.5 : 6)
                            .position(x: xOf(point.date), y: yOf(point.value))
                    }
                }

                ForEach(xTicks, id: \.self) { tick in
                    Text(CheckInLineChart.axisDateLabel(tick, scope: scope))
                        .font(.fixed(.caption2))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .position(x: xOf(tick), y: proxy.size.height - 9)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
    }
}
