import UIKit

/// 推送诊断的时间轴：左侧符号、中间一根线、右侧内容。
/// 线本身表达状态：通过为实线，异常处断开，尚未验证为虚线。
final class PushDiagnosisTimelineView: UIView {
    fileprivate enum Metrics {
        static let markCenter: CGFloat = 34
        static let railCenter: CGFloat = 62
        static let content: CGFloat = 84
        static let trailing: CGFloat = 20
    }

    var onAction: ((PushDiagnosisStep.Action) -> Void)?
    private(set) var steps: [PushDiagnosisStep] = []
    private(set) var stepViews: [PushDiagnosisStepView] = []
    /// 线上各节点的纵向位置，与标题首行中心一致。
    private(set) var nodeCenters: [CGFloat] = []
    private let stack = UIStackView()
    private let rail = PushDiagnosisRailView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = 26
        for view in [rail, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(_ steps: [PushDiagnosisStep]) {
        self.steps = steps
        if stepViews.count != steps.count {
            stepViews.forEach { $0.removeFromSuperview() }
            stepViews = steps.map { _ in
                let view = PushDiagnosisStepView()
                view.onAction = { [weak self] in self?.onAction?($0) }
                // 各项内部排版晚于时间轴自身，排完后再对齐圆点，否则首次显示会错位。
                view.onLayout = { [weak self] in self?.updateRail() }
                return view
            }
            stepViews.forEach(stack.addArrangedSubview)
        }
        zip(stepViews, steps).forEach { $0.configure($1) }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateRail()
    }

    private func updateRail() {
        nodeCenters = stepViews.map { $0.titleCenterY(in: rail) }
        rail.update(centers: nodeCenters, marks: steps.map(\.mark))
    }
}

final class PushDiagnosisStepView: UIView {
    private typealias Metrics = PushDiagnosisTimelineView.Metrics

    var onAction: ((PushDiagnosisStep.Action) -> Void)?
    var onLayout: (() -> Void)?
    let titleLabel = UILabel()
    let detailLabel = UILabel()
    private let captionLabel = UILabel()
    let tokenLabel = UILabel()
    private let markView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let column = UIStackView()
    private let buttonRow = UIStackView()
    private var step: PushDiagnosisStep?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.accessibilityTraits = .header
        titleLabel.textColor = .label
        tokenLabel.textColor = .label
        tokenLabel.lineBreakMode = .byCharWrapping
        tokenLabel.semanticContentAttribute = .forceLeftToRight
        tokenLabel.accessibilityIdentifier = "push-diagnosis-token"
        for label in [captionLabel, detailLabel] { label.textColor = .secondaryLabel }
        for label in [captionLabel, titleLabel, tokenLabel, detailLabel] { label.numberOfLines = 0 }
        buttonRow.spacing = 8
        column.axis = .vertical
        column.alignment = .leading
        column.spacing = 4
        [captionLabel, titleLabel, tokenLabel, detailLabel, buttonRow].forEach(column.addArrangedSubview)
        column.setCustomSpacing(16, after: captionLabel)
        column.setCustomSpacing(10, after: detailLabel)
        markView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        for view in [column, markView, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.content),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.trailing),
            markView.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.markCenter),
            markView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: markView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: markView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var buttons: [UIButton] { buttonRow.arrangedSubviews.compactMap { $0 as? UIButton } }

    func titleCenterY(in view: UIView) -> CGFloat {
        titleLabel.convert(CGPoint(x: 0, y: titleLabel.bounds.midY), to: view).y
    }

    func configure(_ step: PushDiagnosisStep) {
        captionLabel.font = AppTypography.font(basePointSize: 13)
        titleLabel.font = AppTypography.font(basePointSize: 17, weight: .semibold)
        tokenLabel.font = AppTypography.monospacedFont(basePointSize: 15)
        detailLabel.font = AppTypography.font(basePointSize: 15)
        captionLabel.text = step.caption
        captionLabel.isHidden = step.caption == nil
        titleLabel.text = step.title
        tokenLabel.text = step.token
        tokenLabel.isHidden = step.token == nil
        detailLabel.text = step.text

        let stateKey: String
        switch step.mark {
        case .ok: stateKey = "push.diagnosis.state.ok"
        case .bad: stateKey = "push.diagnosis.state.bad"
        case .busy: stateKey = "push.diagnosis.state.busy"
        case .none: stateKey = "push.diagnosis.state.none"
        }
        titleLabel.accessibilityValue = PushNotificationL10n.text(stateKey)
        markView.image = step.mark == .ok ? UIImage(systemName: "checkmark") : step.mark == .bad ? UIImage(systemName: "xmark") : nil
        markView.tintColor = step.mark == .bad ? .systemRed : .label
        step.mark == .busy ? spinner.startAnimating() : spinner.stopAnimating()

        if self.step?.actions != step.actions {
            buttonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
            step.actions.map(makeButton).forEach(buttonRow.addArrangedSubview)
            buttonRow.isHidden = step.actions.isEmpty
        }
        for button in buttons {
            button.isEnabled = step.actionsEnabled
            button.setNeedsUpdateConfiguration()
        }
        self.step = step
        setNeedsLayout()
    }

    private func makeButton(_ action: PushDiagnosisStep.Action) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        configuration.title = PushNotificationL10n.text(action.titleKey)
        // 标题保持单行，放不下时由外层改为上下排列。
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.setTitleFont(AppTypography.font(basePointSize: 15, weight: .medium))
        let button = PushDiagnosisButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.onAction?(action)
        })
        button.accessibilityIdentifier = "push-diagnosis-\(action)"
        return button
    }

    override func layoutSubviews() {
        if bounds.width > 0 { arrangeButtons(in: bounds.width - Metrics.content - Metrics.trailing) }
        super.layoutSubviews()
        column.layoutIfNeeded()
        onLayout?()
    }

    /// 优先等宽并排；译文较长时各用自己的宽度；大字号仍放不下时上下排列。
    private func arrangeButtons(in available: CGFloat) {
        let widths = buttons.map(\.intrinsicContentSize.width)
        guard let widest = widths.max() else { return }
        let spacing = buttonRow.spacing * CGFloat(widths.count - 1)
        let fitsEqually = widest * CGFloat(widths.count) + spacing <= available
        let fits = widths.reduce(0, +) + spacing <= available
        let axis: NSLayoutConstraint.Axis = fits ? .horizontal : .vertical
        let distribution: UIStackView.Distribution = fitsEqually ? .fillEqually : .fill
        guard buttonRow.axis != axis || buttonRow.distribution != distribution else { return }
        buttonRow.axis = axis
        buttonRow.distribution = distribution
        buttonRow.alignment = axis == .vertical ? .leading : .fill
    }
}

/// 外观保持小巧，触摸范围补足到 44 点。
private final class PushDiagnosisButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

private final class PushDiagnosisRailView: UIView {
    private struct Segment {
        let solid = CAShapeLayer()
        let dotted = CAShapeLayer()
        var isSolid = false
    }

    private var segments: [Segment] = []
    private var nodes: [CAShapeLayer] = []
    private var marks: [PushDiagnosisStep.Mark] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(centers: [CGFloat], marks: [PushDiagnosisStep.Mark]) {
        guard centers.count == marks.count, !centers.isEmpty, bounds.width > 0 else { return }
        let isFirstLayout = nodes.isEmpty
        if nodes.count != centers.count { rebuildLayers(count: centers.count) }
        self.marks = marks
        let offset = PushDiagnosisTimelineView.Metrics.railCenter
        let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - offset : offset

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in segments.indices {
            let from = marks[index], to = marks[index + 1]
            let path = UIBezierPath()
            path.move(to: CGPoint(x: x, y: centers[index] + Self.clearance(from)))
            path.addLine(to: CGPoint(x: x, y: centers[index + 1] - Self.clearance(to)))
            segments[index].solid.path = path.cgPath
            segments[index].dotted.path = path.cgPath
            // 通过后线继续往下延伸，直到第一处还没验证的地方。
            let isSolid = from == .ok && to != .none
            segments[index].solid.isHidden = !isSolid
            segments[index].dotted.isHidden = isSolid
            if isSolid, !segments[index].isSolid, !isFirstLayout, !UIAccessibility.isReduceMotionEnabled {
                let animation = CABasicAnimation(keyPath: "strokeEnd")
                animation.fromValue = 0
                animation.duration = 0.25
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                segments[index].solid.add(animation, forKey: "extend")
            }
            segments[index].isSolid = isSolid
        }
        for (index, node) in nodes.enumerated() {
            node.path = Self.nodePath(marks[index], center: CGPoint(x: x, y: centers[index])).cgPath
        }
        applyColors()
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    private func rebuildLayers(count: Int) {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        segments = (0..<max(0, count - 1)).map { _ in Segment() }
        nodes = (0..<count).map { _ in CAShapeLayer() }
        for segment in segments {
            for line in [segment.solid, segment.dotted] {
                line.lineWidth = 2
                line.lineCap = .round
                layer.addSublayer(line)
            }
            segment.dotted.lineDashPattern = [0.1, 6]
        }
        for node in nodes {
            node.lineCap = .round
            layer.addSublayer(node)
        }
    }

    /// CALayer 不会自动跟随明暗切换，颜色按当前外观重新取值。
    private func applyColors() {
        traitCollection.performAsCurrent {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for segment in segments {
                segment.solid.strokeColor = UIColor.label.cgColor
                segment.dotted.strokeColor = UIColor.tertiaryLabel.cgColor
            }
            for (node, mark) in zip(nodes, marks) {
                node.fillColor = mark == .ok ? UIColor.label.cgColor : UIColor.clear.cgColor
                node.lineWidth = mark == .bad ? 2 : mark == .ok ? 0 : 1.5
                switch mark {
                case .ok: node.strokeColor = nil
                case .bad: node.strokeColor = UIColor.systemRed.cgColor
                case .busy: node.strokeColor = UIColor.label.cgColor
                case .none: node.strokeColor = UIColor.tertiaryLabel.cgColor
                }
            }
            CATransaction.commit()
        }
    }

    /// 线与节点中心之间留出的距离。
    private static func clearance(_ mark: PushDiagnosisStep.Mark) -> CGFloat {
        switch mark {
        case .ok: return 0
        case .bad: return 15
        case .busy, .none: return 9
        }
    }

    private static func nodePath(_ mark: PushDiagnosisStep.Mark, center: CGPoint) -> UIBezierPath {
        switch mark {
        case .ok:
            return UIBezierPath(ovalIn: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
        case .bad:
            // 断口：上下两端各收一道短横，中间空开。
            let path = UIBezierPath()
            for y in [center.y - 13, center.y + 13] {
                path.move(to: CGPoint(x: center.x - 5, y: y))
                path.addLine(to: CGPoint(x: center.x + 5, y: y))
            }
            return path
        case .busy, .none:
            return UIBezierPath(ovalIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
        }
    }
}
