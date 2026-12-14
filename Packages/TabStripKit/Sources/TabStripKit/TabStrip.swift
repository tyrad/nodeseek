import UIKit

public final class TabStrip: UIView {
    /// 点击后由调用方通过 select(id:) 提交选中状态。
    public var onTap: ((String) -> Void)?
    /// 重按当前项时优先回调此处。未设置时仍由 onTap 接收。
    public var onReselect: ((String) -> Void)?

    private var items: [Item] = []
    private let normalFont: UIFont
    private let selectedFont: UIFont
    public var trailingContentInset: CGFloat = 0 {
        didSet {
            guard trailingContentInset != oldValue else { return }
            scroll.contentInset.right = trailingContentInset
            setNeedsLayout()
        }
    }
    private let indicatorStyle: IndicatorStyle
    private let scroll = UIScrollView()
    private let row = UIStackView()
    private let slidingIndicator: TabStripIndicator?
    private var buttons: [TabStripButton] = []
    private var selected: Int?
    private var lastVisibleWidth: CGFloat?

    /// 未指定或找不到初始 ID 时选择第一项。空数组显示空栏。
    public init(items: [Item], selectedID: String? = nil, indicatorStyle: IndicatorStyle = .sliding,
                horizontalPadding: CGFloat = 16, itemSpacing: CGFloat = 18,
                normalFont: UIFont = .systemFont(ofSize: 17),
                selectedFont: UIFont = .systemFont(ofSize: 17, weight: .medium)) {
        self.normalFont = normalFont
        self.selectedFont = selectedFont
        self.indicatorStyle = indicatorStyle
        self.slidingIndicator = indicatorStyle == .sliding ? TabStripIndicator() : nil
        super.init(frame: .zero)
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        row.spacing = itemSpacing
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        // 导航栏按内容宽度居中。空间不足时允许标签栏收窄，标题本身仍可横向滚动。
        let contentWidth = widthAnchor.constraint(equalTo: row.widthAnchor, constant: 2 * horizontalPadding)
        contentWidth.priority = UILayoutPriority(249)
        NSLayoutConstraint.activate([
            contentWidth,
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: horizontalPadding),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -horizontalPadding),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
        slidingIndicator?.install(in: row)
        setItems(items, selectedID: selectedID)
    }

    public func setItems(_ items: [Item], selectedID: String?, trailingAccessory: UIView? = nil) {
        precondition(Set(items.map(\.id)).count == items.count, "Tab IDs must be unique")
        slidingIndicator?.align(to: nil)
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        self.items = items
        selected = items.firstIndex { $0.id == selectedID } ?? items.indices.first
        lastVisibleWidth = nil
        for (index, item) in items.enumerated() {
            let button = TabStripButton(item: item, indicatorStyle: indicatorStyle)
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if selected == index, let onReselect {
                    onReselect(item.id)
                } else {
                    onTap?(item.id)
                }
            }, for: .touchUpInside)
            row.addArrangedSubview(button)
            buttons.append(button)
            style(index)
        }
        if let trailingAccessory { row.addArrangedSubview(trailingAccessory) }
        if let selected { slidingIndicator?.align(to: buttons[selected]) }
        setNeedsLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: max(44, ceil(selectedFont.lineHeight) + 16))
    }

    private func style(_ index: Int) {
        let active = selected == index
        buttons[index].applySelection(active, font: active ? selectedFont : normalFont)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // 同宽时保留用户手动滚到的位置，开合或旋转后再让选中项回到可见区。
        let visibleWidth = scroll.bounds.inset(by: scroll.adjustedContentInset).width
        guard let selected, visibleWidth > 0, visibleWidth != lastVisibleWidth else { return }
        lastVisibleWidth = visibleWidth
        scroll.layoutIfNeeded()
        reveal(selected, animated: false)
    }

    private func reveal(_ index: Int, animated: Bool) {
        let button = buttons[index]
        let frame = button.convert(button.bounds, to: scroll)
        scroll.scrollRectToVisible(frame.insetBy(dx: -16, dy: 0), animated: animated)
    }

    public func select(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), let old = selected, index != old else { return }
        scroll.layoutIfNeeded()
        selected = index
        style(old)
        style(index)
        let animated = !UIAccessibility.isReduceMotionEnabled
        if let slidingIndicator {
            slidingIndicator.move(to: buttons[index], in: self, animated: animated)
        } else {
            scroll.layoutIfNeeded()
        }
        reveal(index, animated: animated)
    }
}
