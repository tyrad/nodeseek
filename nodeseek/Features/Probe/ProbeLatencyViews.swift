import UIKit

extension ProbeLatency {
    var latestText: String {
        if currentRound == .timeout { return NSLocalizedString("超时", tableName: "Probe", comment: "") }
        if hasFailed { return NSLocalizedString("失败", tableName: "Probe", comment: "") }
        guard let latest else { return NSLocalizedString("待采样", tableName: "Probe", comment: "") }
        return latest.formatted(.number.precision(.fractionLength(0...1)))
    }

    var latestWithUnit: String {
        guard latest != nil else { return latestText }
        return String(format: NSLocalizedString("%@ ms", tableName: "Probe", comment: ""), latestText)
    }

    var failureText: String {
        guard let failurePercent else { return "—" }
        return (failurePercent / 100).formatted(.percent.precision(.fractionLength(0...2)))
    }
}

/// 摘要只排一行，按实际可用宽度保留完整的数值和剩余任务数。
final class ProbeLatencySummaryView: UIStackView {
    private let more = ProbeStyle.label(ProbeStyle.digits(12, .semibold), .secondaryLabel)
    private var items: [UIStackView] = []
    private var taskCount = 0

    var visibleReadings: [String] {
        guard !isHidden else { return [] }
        var readings = items.filter { !$0.isHidden }.compactMap(\.accessibilityLabel)
        if !more.isHidden, let text = more.text { readings.append(text) }
        return readings
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        alignment = .center
        spacing = 12
        accessibilityIdentifier = "probe-latency-summary"
        addArrangedSubview(UIView())
        more.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        addArrangedSubview(more)
        isHidden = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ tasks: [ProbeLatency], dimmed: Bool) {
        items.forEach { $0.removeFromSuperview() }
        items.removeAll()
        let readings = tasks.filter(\.hasReading)
        taskCount = readings.count
        more.text = nil
        for task in readings.prefix(3) {
            let name = ProbeStyle.label(AppTypography.font(exactPointSize: 12), .secondaryLabel)
            name.text = task.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let value = ProbeStyle.label(ProbeStyle.digits(12, .semibold))
            value.text = task.latestWithUnit
            value.textColor = dimmed ? .secondaryLabel : task.latestLevel?.color
            value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let item = UIStackView(arrangedSubviews: [name, value])
            item.accessibilityLabel = "\(task.name) \(task.latestWithUnit)"
            item.spacing = 4
            insertArrangedSubview(item, at: items.count)
            items.append(item)
        }
        isHidden = items.isEmpty
        setNeedsLayout()
    }

    override func layoutSubviews() {
        if !items.isEmpty, bounds.width > 0 {
            var count = items.count
            while count > 1 {
                let remaining = taskCount - count
                let width = items.prefix(count).reduce(CGFloat.zero) { sum, item in
                    sum + item.arrangedSubviews.reduce(item.spacing) { $0 + $1.intrinsicContentSize.width }
                }
                let suffix = "+\(remaining.formatted())" as NSString
                let extra = remaining > 0 ? suffix.size(withAttributes: [.font: more.font!]).width + spacing : 0
                if width + CGFloat(count) * spacing + extra <= bounds.width { break }
                count -= 1
            }
            for (index, item) in items.enumerated() where item.isHidden != (index >= count) {
                item.isHidden = index >= count
            }
            let text = taskCount > count ? "+\((taskCount - count).formatted())" : nil
            if more.text != text { more.text = text }
            if more.isHidden != (text == nil) { more.isHidden = text == nil }
        }
        super.layoutSubviews()
    }
}

final class ProbeLatencyDetailView: UIStackView {
    private var displayed: [ProbeLatency] = []
    private var isDimmed = false
    private var isCurrent = false
    private var isInterval = false
    private var showsAverage = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 10
        accessibilityIdentifier = "probe-latency-detail"
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ tasks: [ProbeLatency], dimmed: Bool) {
        guard displayed != tasks || isDimmed != dimmed else { return }
        isDimmed = dimmed
        alpha = dimmed ? 0.6 : 1
        displayed = tasks
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !tasks.isEmpty else { return }
        isInterval = tasks.first?.isInterval == true
        isCurrent = tasks.first?.currentRound != nil
        showsAverage = !isCurrent || tasks.contains { $0.average != nil }

        let title = ProbeStyle.label(AppTypography.font(exactPointSize: 16, weight: .semibold))
        title.text = NSLocalizedString("延迟监测", tableName: "Probe", comment: "")
        let period = ProbeStyle.label(AppTypography.font(exactPointSize: 11), .secondaryLabel)
        period.text = isCurrent ? "ms" : NSLocalizedString(isInterval ? "近 24 小时 · ms" : "近 1 小时 · ms", tableName: "Probe", comment: "")
        addArrangedSubview(UIStackView(arrangedSubviews: [title, UIView(), period]))
        addArrangedSubview(row(nil))
        for task in tasks {
            let divider = UIView()
            divider.backgroundColor = .separator
            divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            addArrangedSubview(divider)
            addArrangedSubview(row(task, dimmed: dimmed))
        }
    }

    private func row(_ task: ProbeLatency?, dimmed: Bool = false) -> UIView {
        let caption = AppTypography.font(exactPointSize: 11)
        let name = ProbeStyle.label(AppTypography.font(exactPointSize: 13, weight: .semibold), lines: 0)
        let labels = UIStackView(arrangedSubviews: [name])
        labels.axis = .vertical
        labels.spacing = 2
        let latest = ProbeStyle.label(ProbeStyle.digits(15, .semibold), lines: 0)
        let average = ProbeStyle.label(ProbeStyle.digits(13), lines: 0)
        let failure = ProbeStyle.label(ProbeStyle.digits(13), lines: 0)
        let values = isInterval ? [latest, average] : showsAverage ? [latest, average, failure] : [latest, failure]
        let row = UIStackView(arrangedSubviews: [labels] + values)
        row.alignment = .center
        row.spacing = 4
        for label in values {
            label.textAlignment = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .left : .right
            label.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: label === latest ? 0.24 : 0.21).isActive = true
        }
        let lastTitle = NSLocalizedString(isInterval ? "最近区间" : isCurrent ? "本次延迟" : "最近成功", tableName: "Probe", comment: "")
        let averageTitle = NSLocalizedString(isInterval ? "样本均值" : isCurrent ? "抽样均值" : "平均", tableName: "Probe", comment: "")
        let failureTitle = NSLocalizedString(isCurrent ? "丢包率" : "失败率", tableName: "Probe", comment: "")
        guard let task else {
            for label in [name, latest, average, failure] {
                label.font = caption
                label.textColor = .secondaryLabel
            }
            name.text = NSLocalizedString(isCurrent ? "线路" : "任务", tableName: "Probe", comment: "")
            latest.text = lastTitle
            average.text = averageTitle
            failure.text = failureTitle
            return row
        }
        name.text = task.name
        if let type = task.type {
            let typeLabel = ProbeStyle.label(caption, .secondaryLabel)
            typeLabel.text = type
            labels.addArrangedSubview(typeLabel)
        }
        latest.text = task.latestText
        average.text = task.average?.formatted(.number.precision(.fractionLength(0...1))) ?? "—"
        failure.text = task.failureText
        if !dimmed {
            latest.textColor = task.latestLevel?.color ?? .secondaryLabel
            average.textColor = task.averageLevel?.color ?? .secondaryLabel
            failure.textColor = task.failureLevel?.color ?? .secondaryLabel
        }
        row.isAccessibilityElement = true
        var spoken = [task.name, task.type, lastTitle, task.latestWithUnit]
        if showsAverage { spoken += [averageTitle, average.text] }
        if !isInterval { spoken += [failureTitle, failure.text] }
        row.accessibilityLabel = spoken.compactMap { $0 }.joined(separator: ", ")
        return row
    }
}
