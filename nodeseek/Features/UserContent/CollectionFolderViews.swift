//
//  CollectionFolderViews.swift
//  nodeseek
//
//  收藏分类的展示组件：微色点、顶部标签栏、自建分类上下文条、轻量引导条。
//

import UIKit

@MainActor
enum CollectionFolderStyle {
    static func color(forName name: String) -> UIColor {
        color(at: CollectionFolderPalette.index(for: name))
    }

    static func color(at index: Int) -> UIColor {
        UIColor(named: "CollectionFolder\(index)") ?? .systemGray
    }

    static var allColors: [UIColor] {
        (0..<CollectionFolderPalette.count).map(color(at:))
    }

    static let uncategorizedColor = UIColor.systemGray

    /// 跟随应用内字号设置，再按系统动态字号缩放；数字可选等宽，便于上下对齐。
    static func scaledFont(
        _ base: CGFloat,
        weight: UIFont.Weight,
        style: UIFont.TextStyle,
        traits: UITraitCollection,
        monospacedDigits: Bool = false
    ) -> UIFont {
        let size = AppTextSizeSettings.adjustedPointSize(basePointSize: base)
        let font = monospacedDigits
            ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: AppTypography.fixedContentSizeTraits(traits))
    }

    /// 列表与面板里的小图标：轻柔半透明彩底 + 分类色符号，深浅色下都保持通透。
    static func listIcon(color: UIColor, symbolName: String = "folder.fill") -> UIImage? {
        let side: CGFloat = 28
        let format = UIGraphicsImageRendererFormat.preferred()
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            color.withAlphaComponent(0.15).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: 8).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            guard let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
            let size = symbol.size
            symbol.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
    }
}

/// 轻柔彩底 + 分类色符号徽章，用在新建/重命名面板的输入框左侧。
final class CollectionFolderBadgeIconView: UIView {
    private let imageView = UIImageView()
    private let side: CGFloat
    private var badgeColor: UIColor = CollectionFolderStyle.uncategorizedColor

    init(side: CGFloat = 28) {
        self.side = side
        super.init(frame: .zero)
        layer.cornerRadius = side * 0.28
        layer.cornerCurve = .continuous
        imageView.contentMode = .center
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: UIColor, symbolName: String = "folder.fill") {
        badgeColor = color
        applyAppearance()
        imageView.image = UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.48, weight: .semibold)
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyAppearance()
        }
    }

    private func applyAppearance() {
        backgroundColor = badgeColor.withAlphaComponent(0.16)
        imageView.tintColor = badgeColor
    }
}

/// 极简圆形微色点，用于标签栏、上下文条和帖子元信息行。
final class CollectionFolderDotView: UIView {
    init(diameter: CGFloat = 6.5) {
        super.init(frame: .zero)
        layer.cornerRadius = diameter / 2
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
        isAccessibilityElement = false
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 顶部单行极简色点分类标签栏：原地切换全部、未分类和各个自建分类，长按自建分类可改名或删除。
final class CollectionFolderTabStrip: UIView, UIScrollViewDelegate {
    struct Item: Equatable {
        let filter: CollectionFolderFilter
        let title: String
        let countText: String?
        let colorIndex: Int?
        let accessibilityIdentifier: String
        let folderID: String?
    }

    var onSelect: ((CollectionFolderFilter) -> Void)?
    var onRenameFolder: ((String) -> Void)?
    var onDeleteFolder: ((String) -> Void)?
    var onManageFolders: (() -> Void)?

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let separator = UIView()
    private let fadeLayer = CAGradientLayer()
    private var tabButtons: [CollectionFolderTabButton] = []
    private var items: [Item] = []
    private var selectedFilter: CollectionFolderFilter = .all
    private var renderedPointOffset: CGFloat?
    private var renderedSizeCategory: UIContentSizeCategory?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        stackView.axis = .horizontal
        stackView.alignment = .fill
        stackView.spacing = 20
        stackView.translatesAutoresizingMaskIntoConstraints = false

        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        scrollView.addSubview(stackView)
        addSubview(scrollView)
        addSubview(separator)

        fadeLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fadeLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fadeLayer.locations = [0, 1]
        layer.addSublayer(fadeLayer)

        let hairline = 1 / max(UIScreen.main.scale, 2)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor),

            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: hairline)
        ])
        updateFadeAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(items: [Item], selected: CollectionFolderFilter, animatedSelectionScroll: Bool = false) {
        let pointOffset = AppTextSizeSettings.shared.pointOffset
        let category = traitCollection.preferredContentSizeCategory
        if self.items == items, selectedFilter == selected,
           renderedPointOffset == pointOffset, renderedSizeCategory == category {
            if animatedSelectionScroll { scrollSelectedTabIntoView(animated: true) }
            return
        }
        renderedPointOffset = pointOffset
        renderedSizeCategory = category
        let previousOffset = scrollView.contentOffset
        self.items = items
        self.selectedFilter = selected
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons.removeAll()

        for item in items {
            let dotColor = item.colorIndex.map(CollectionFolderStyle.color(at:))
            let button = CollectionFolderTabButton(
                title: item.title,
                countText: item.countText,
                reservesCountWidth: item.folderID == nil,
                dotColor: dotColor,
                isSelected: item.filter == selected,
                traits: traitCollection
            )
            button.accessibilityIdentifier = item.accessibilityIdentifier
            button.addAction(UIAction { [weak self] _ in
                self?.onSelect?(item.filter)
            }, for: .touchUpInside)
            if let folderID = item.folderID {
                button.configureContextMenu { [weak self] in
                    UIMenu(children: [
                        UIAction(title: UserContentL10n.text("重命名分类"), image: UIImage(systemName: "pencil")) { _ in
                            self?.onRenameFolder?(folderID)
                        },
                        UIAction(title: UserContentL10n.text("管理分类"), image: UIImage(systemName: "folder")) { _ in
                            self?.onManageFolders?()
                        },
                        UIAction(
                            title: UserContentL10n.text("删除分类"),
                            image: UIImage(systemName: "trash"),
                            attributes: .destructive
                        ) { _ in
                            self?.onDeleteFolder?(folderID)
                        }
                    ])
                }
            }
            stackView.addArrangedSubview(button)
            tabButtons.append(button)
        }
        setNeedsLayout()
        layoutIfNeeded()
        if animatedSelectionScroll {
            scrollSelectedTabIntoView(animated: true)
        } else {
            let maxOffset = max(0, scrollView.contentSize.width - scrollView.bounds.width)
            let clampedX = min(max(previousOffset.x, 0), maxOffset)
            scrollView.setContentOffset(CGPoint(x: clampedX, y: 0), animated: false)
        }
        updateFadeVisibility()
    }

    func setInteractionEnabled(_ enabled: Bool) {
        isUserInteractionEnabled = enabled
        alpha = enabled ? 1 : 0.45
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fadeWidth: CGFloat = 28
        fadeLayer.frame = CGRect(
            x: max(0, bounds.width - fadeWidth),
            y: 0,
            width: fadeWidth,
            height: max(0, bounds.height - 1)
        )
        updateFadeVisibility()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateFadeAppearance()
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            configure(items: items, selected: selectedFilter)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateFadeVisibility()
    }

    private func scrollSelectedTabIntoView(animated: Bool) {
        guard let index = items.firstIndex(where: { $0.filter == selectedFilter }),
              tabButtons.indices.contains(index) else { return }
        let button = tabButtons[index]
        let target = button.convert(button.bounds, to: scrollView).insetBy(dx: -16, dy: 0)
        scrollView.scrollRectToVisible(target, animated: animated)
    }

    private func updateFadeAppearance() {
        let bg = UIColor.systemBackground.resolvedColor(with: traitCollection)
        fadeLayer.colors = [bg.withAlphaComponent(0).cgColor, bg.cgColor]
    }

    private func updateFadeVisibility() {
        let maxOffset = scrollView.contentSize.width - scrollView.bounds.width
        let hasTrailingOverflow = maxOffset > 2 && scrollView.contentOffset.x < maxOffset - 2
        fadeLayer.isHidden = !hasTrailingOverflow
    }
}

/// 单个极简分类标签按钮：可选微色点 + 名称 + 淡色计数 + 底部 2.5pt 选中下划线。
private final class CollectionFolderTabButton: UIControl {
    private let dotView = CollectionFolderDotView(diameter: 6.5)
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let underline = UIView()
    private var contextMenuProvider: (() -> UIMenu)?

    init(title: String, countText: String?, reservesCountWidth: Bool, dotColor: UIColor?, isSelected: Bool, traits: UITraitCollection) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.backgroundColor = dotColor
        dotView.isHidden = dotColor == nil

        titleLabel.text = title
        titleLabel.font = CollectionFolderStyle.scaledFont(
            14.5,
            weight: isSelected ? .semibold : .medium,
            style: .subheadline,
            traits: traits
        )
        titleLabel.textColor = isSelected ? .label : .secondaryLabel
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        countLabel.text = countText
        countLabel.font = CollectionFolderStyle.scaledFont(
            12,
            weight: .medium,
            style: .caption1,
            traits: traits,
            monospacedDigits: true
        )
        countLabel.textColor = isSelected ? .secondaryLabel : .tertiaryLabel
        if reservesCountWidth {
            // 没有缓存时也留出数字位置，第一页到末页之间标签不会横移。
            let width = ceil(("000" as NSString).size(withAttributes: [.font: countLabel.font!]).width)
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        }
        countLabel.isHidden = countText == nil && !reservesCountWidth
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [dotView, titleLabel, countLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 5
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false

        underline.backgroundColor = dotColor ?? .label
        underline.layer.cornerRadius = 1.25
        underline.isHidden = !isSelected
        underline.isUserInteractionEnabled = false
        underline.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        addSubview(underline)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            underline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            underline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            underline.bottomAnchor.constraint(equalTo: bottomAnchor),
            underline.heightAnchor.constraint(equalToConstant: 2.5)
        ])

        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityValue = countText
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }

    func configureContextMenu(_ provider: @escaping () -> UIMenu) {
        contextMenuProvider = provider
        isContextMenuInteractionEnabled = true
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let provider = contextMenuProvider else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in provider() }
    }
}

/// 自建分类上下文条：显示当前篇数，至少有两篇时可排序。
final class CollectionFolderContextBar: UIView {
    var onSort: (() -> Void)?
    var onImport: (() -> Void)?

    private let dotView = CollectionFolderDotView(diameter: 6.5)
    private let summaryLabel = UILabel()
    private let importButton = UIButton(type: .system)
    private let sortButton = UIButton(type: .system)
    private let containerStack = UIStackView()
    private let separator = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        translatesAutoresizingMaskIntoConstraints = false

        let tintBackdrop = UIView()
        tintBackdrop.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.42)
        tintBackdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tintBackdrop)

        summaryLabel.textColor = .secondaryLabel
        summaryLabel.numberOfLines = 1
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.accessibilityIdentifier = "collection-folder-summary"

        let leftStack = UIStackView(arrangedSubviews: [dotView, summaryLabel])
        leftStack.axis = .horizontal
        leftStack.alignment = .center
        leftStack.spacing = 6
        leftStack.isLayoutMarginsRelativeArrangement = true
        leftStack.directionalLayoutMargins = .init(top: 7, leading: 0, bottom: 7, trailing: 0)

        var buttonConfiguration = UIButton.Configuration.plain()
        buttonConfiguration.baseForegroundColor = .label
        buttonConfiguration.contentInsets = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
        importButton.configuration = buttonConfiguration
        importButton.accessibilityLabel = UserContentL10n.text("从未分类导入")
        importButton.accessibilityIdentifier = "collection-folder-import-button"
        importButton.setImage(UIImage(systemName: "tray.and.arrow.down"), for: .normal)
        importButton.addAction(UIAction { [weak self] _ in self?.onImport?() }, for: .touchUpInside)

        sortButton.configuration = buttonConfiguration
        sortButton.accessibilityLabel = UserContentL10n.text("排序")
        sortButton.setImage(UIImage(systemName: "line.3.horizontal"), for: .normal)
        sortButton.accessibilityIdentifier = "collection-folder-sort-button"
        sortButton.addAction(UIAction { [weak self] _ in self?.onSort?() }, for: .touchUpInside)

        containerStack.axis = .horizontal
        containerStack.alignment = .center
        containerStack.distribution = .equalSpacing
        containerStack.spacing = 10
        containerStack.addArrangedSubview(leftStack)
        let actions = UIStackView(arrangedSubviews: [importButton, sortButton])
        actions.alignment = .center
        containerStack.addArrangedSubview(actions)
        containerStack.translatesAutoresizingMaskIntoConstraints = false

        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        addSubview(containerStack)
        addSubview(separator)

        let hairline = 1 / max(UIScreen.main.scale, 2)
        NSLayoutConstraint.activate([
            importButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            sortButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            tintBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            tintBackdrop.topAnchor.constraint(equalTo: topAnchor),
            tintBackdrop.bottomAnchor.constraint(equalTo: separator.topAnchor),

            containerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            containerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            containerStack.topAnchor.constraint(equalTo: topAnchor),
            containerStack.bottomAnchor.constraint(equalTo: separator.topAnchor),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: hairline)
        ])
        applyTypography()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(count: Int, color: UIColor) {
        dotView.backgroundColor = color
        summaryLabel.text = String(format: UserContentL10n.text("%ld 篇"), count)
        sortButton.isHidden = count < 2
        applyTypography()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyTypography()
        }
    }

    private func applyTypography() {
        summaryLabel.font = CollectionFolderStyle.scaledFont(
            12.5,
            weight: .regular,
            style: .footnote,
            traits: traitCollection,
            monospacedDigits: true
        )
        let symbol = UIImage.SymbolConfiguration(textStyle: .callout, scale: .medium)
        importButton.setPreferredSymbolConfiguration(symbol, forImageIn: .normal)
        sortButton.setPreferredSymbolConfiguration(symbol, forImageIn: .normal)
    }
}

/// 无分类时的轻量化单行引导条：替代厚重引导卡，关掉后按账号记住。
final class CollectionFolderIntroBanner: UIView {
    private let card = UIView()
    private let mainStack = UIStackView()

    init(traits: UITraitCollection, onCreate: @escaping () -> Void, onClose: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear
        accessibilityIdentifier = "collection-folder-intro"

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1 / max(UIScreen.main.scale, 2)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let iconContainer = UIView()
        iconContainer.backgroundColor = .tertiarySystemFill
        iconContainer.layer.cornerRadius = 8
        iconContainer.layer.cornerCurve = .continuous
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        let iconImage = UIImageView(image: UIImage(
            systemName: "folder",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        ))
        iconImage.tintColor = .secondaryLabel
        iconImage.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.addSubview(iconImage)

        let titleLabel = UILabel()
        titleLabel.text = UserContentL10n.text("用分类整理收藏")
        titleLabel.font = CollectionFolderStyle.scaledFont(13.5, weight: .semibold, style: .footnote, traits: traits)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0

        let noteLabel = UILabel()
        noteLabel.text = CollectionFolderCloudCopy.storageNote
        noteLabel.font = CollectionFolderStyle.scaledFont(11.5, weight: .regular, style: .caption1, traits: traits)
        noteLabel.textColor = .secondaryLabel
        noteLabel.numberOfLines = 0
        noteLabel.accessibilityIdentifier = "collection-folder-intro-note"

        let textStack = UIStackView(arrangedSubviews: [titleLabel, noteLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var createConfig = UIButton.Configuration.filled()
        createConfig.title = UserContentL10n.text("新建")
        createConfig.cornerStyle = .capsule
        createConfig.baseBackgroundColor = .label
        createConfig.baseForegroundColor = .systemBackground
        createConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
        createConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = CollectionFolderStyle.scaledFont(12.5, weight: .semibold, style: .caption1, traits: traits)
            return attributes
        }
        let createButton = UIButton(configuration: createConfig, primaryAction: UIAction { _ in onCreate() })
        createButton.accessibilityIdentifier = "collection-folder-intro-create"
        createButton.setContentHuggingPriority(.required, for: .horizontal)
        createButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        )
        closeConfig.baseForegroundColor = .tertiaryLabel
        closeConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 2)
        let closeButton = UIButton(configuration: closeConfig, primaryAction: UIAction { _ in onClose() })
        closeButton.accessibilityLabel = UserContentL10n.text("关闭")
        closeButton.accessibilityIdentifier = "collection-folder-intro-close"
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let trailingStack = UIStackView(arrangedSubviews: [createButton, closeButton])
        trailingStack.axis = .horizontal
        trailingStack.alignment = .center
        trailingStack.spacing = 2

        let isAccessibility = traits.preferredContentSizeCategory.isAccessibilityCategory
        let leadingRow = UIStackView(arrangedSubviews: [iconContainer, textStack])
        leadingRow.axis = .horizontal
        leadingRow.alignment = .center
        leadingRow.spacing = 10

        mainStack.axis = isAccessibility ? .vertical : .horizontal
        mainStack.alignment = isAccessibility ? .leading : .center
        mainStack.spacing = 10
        mainStack.addArrangedSubview(leadingRow)
        mainStack.addArrangedSubview(trailingStack)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(mainStack)

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 28),
            iconContainer.heightAnchor.constraint(equalToConstant: 28),
            iconImage.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconImage.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),

            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),

            mainStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            mainStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            mainStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            mainStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11)
        ])
        applyBorderColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyBorderColor()
        }
    }

    private func applyBorderColor() {
        card.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).resolvedColor(with: traitCollection).cgColor
    }
}
