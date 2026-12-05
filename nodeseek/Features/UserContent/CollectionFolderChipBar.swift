//
//  CollectionFolderChipBar.swift
//  nodeseek
//

import UIKit

/// 收藏页顶部的分类切换栏：全部、未分类，再接自建分类。选中态用 label 反色。
final class CollectionFolderChipBar: UIView {
    struct Item: Equatable {
        let filter: CollectionFolderFilter
        let title: String
        let count: Int?
    }

    var onSelect: ((CollectionFolderFilter) -> Void)?
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private var items: [Item] = []
    private var selected: CollectionFolderFilter = .all
    private var buttons: [UIButton] = []

    var isSelectionEnabled = true {
        didSet {
            buttons.forEach { $0.isEnabled = isSelectionEnabled }
            alpha = isSelectionEnabled ? 1 : 0.4
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemGroupedBackground
        accessibilityIdentifier = "collection-folder-chip-bar"
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(items: [Item], selected: CollectionFolderFilter) {
        let itemsChanged = items != self.items
        self.items = items
        self.selected = selected
        if itemsChanged { rebuildButtons() }
        applySelection()
        scrollSelectedIntoView()
    }

    private func rebuildButtons() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = items.enumerated().map { index, item in
            let button = UIButton(type: .system)
            button.tag = index
            button.isEnabled = isSelectionEnabled
            button.addAction(UIAction { [weak self] _ in self?.tapped(index) }, for: .touchUpInside)
            button.accessibilityIdentifier = "collection-folder-chip-\(index)"
            stack.addArrangedSubview(button)
            return button
        }
    }

    private func applySelection() {
        for (index, button) in buttons.enumerated() {
            let item = items[index]
            let isOn = item.filter == selected
            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .capsule
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            configuration.baseBackgroundColor = isOn ? .label : .tertiarySystemFill
            configuration.baseForegroundColor = isOn ? .systemBackground : .label
            var title = AttributedString(item.title)
            title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: 14, weight: isOn ? .semibold : .regular)
            )
            if let count = item.count {
                var suffix = AttributedString(" \(count.formatted())")
                suffix.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 12))
                suffix.foregroundColor = (isOn ? UIColor.systemBackground : UIColor.secondaryLabel)
                title.append(suffix)
            }
            configuration.attributedTitle = title
            button.configuration = configuration
            button.accessibilityLabel = item.title
            button.accessibilityValue = item.count.map { $0.formatted() }
            button.accessibilityTraits = isOn ? [.button, .selected] : .button
        }
    }

    private func scrollSelectedIntoView() {
        guard let index = items.firstIndex(where: { $0.filter == selected }), buttons.indices.contains(index) else { return }
        layoutIfNeeded()
        scrollView.scrollRectToVisible(buttons[index].frame.insetBy(dx: -16, dy: 0), animated: false)
    }

    private func tapped(_ index: Int) {
        guard items.indices.contains(index), isSelectionEnabled else { return }
        let filter = items[index].filter
        guard filter != selected else { return }
        onSelect?(filter)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applySelection()
        }
    }
}
