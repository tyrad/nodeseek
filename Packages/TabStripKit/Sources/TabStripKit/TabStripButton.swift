import UIKit

final class TabStripButton: UIButton {
    private var fixedIndicator: TabStripIndicator?

    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        size.width += 6
        return size
    }

    init(item: TabStrip.Item, indicatorStyle: TabStrip.IndicatorStyle) {
        super.init(frame: .zero)
        setTitle(item.title, for: .normal)
        accessibilityIdentifier = item.accessibilityIdentifier
        if indicatorStyle == .fixed {
            let line = TabStripIndicator()
            line.install(in: self)
            line.align(to: self)
            fixedIndicator = line
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applySelection(_ selected: Bool, font: UIFont) {
        titleLabel?.font = font
        setTitleColor(selected ? .label : .secondaryLabel, for: .normal)
        accessibilityTraits = selected ? [.button, .selected] : .button
        fixedIndicator?.isHidden = !selected
    }
}
