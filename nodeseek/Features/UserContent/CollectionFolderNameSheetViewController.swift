//
//  CollectionFolderNameSheetViewController.swift
//  nodeseek
//

import UIKit

/// 新建和改名共用的紧凑半屏面板：变色文件夹徽章嵌在输入框左侧，下方展示 8 色微色点自动匹配状态与 iCloud 存储说明。
final class CollectionFolderNameSheetViewController: UIViewController, UITextFieldDelegate {
    private let initialName: String?
    private let onSave: (String) -> Void
    private let badgeIcon = CollectionFolderBadgeIconView(side: 28)
    private let field = UITextField()
    private let fieldBackground = UIView()
    private let paletteLabel = UILabel()
    private let paletteStack = UIStackView()
    private var paletteDots: [UIView] = []
    private let note = UILabel()
    private var saveItem: UIBarButtonItem?
    private var activeColorIndex: Int?

    init(title: String, initialName: String?, onSave: @escaping (String) -> Void) {
        self.initialName = initialName
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let save = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.save() })
        save.accessibilityIdentifier = "collection-folder-name-save"
        navigationItem.rightBarButtonItem = save
        saveItem = save

        fieldBackground.backgroundColor = .secondarySystemGroupedBackground
        fieldBackground.layer.cornerRadius = 16
        fieldBackground.layer.cornerCurve = .continuous
        fieldBackground.layer.borderWidth = 1 / max(UIScreen.main.scale, 2)

        field.text = initialName
        field.placeholder = UserContentL10n.text("分类名称")
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.adjustsFontForContentSizeCategory = true
        field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: AppTypography.font(basePointSize: 16.5), compatibleWith: AppTypography.fixedContentSizeTraits())
        field.accessibilityIdentifier = "collection-folder-name-field"
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.nameDidChange() }, for: .editingChanged)

        let fieldRow = UIStackView(arrangedSubviews: [badgeIcon, field])
        fieldRow.axis = .horizontal
        fieldRow.alignment = .center
        fieldRow.spacing = 11
        fieldRow.translatesAutoresizingMaskIntoConstraints = false
        fieldBackground.addSubview(fieldRow)

        paletteLabel.text = UserContentL10n.text("标识色随名称自动生成")
        paletteLabel.font = AppTypography.preferredFont(forTextStyle: .caption1)
        paletteLabel.adjustsFontForContentSizeCategory = true
        paletteLabel.textColor = .secondaryLabel
        paletteLabel.numberOfLines = 0

        paletteStack.axis = .horizontal
        paletteStack.alignment = .center
        paletteStack.spacing = 7
        paletteStack.isAccessibilityElement = false
        for color in CollectionFolderStyle.allColors {
            let dot = CollectionFolderDotView(diameter: 8)
            dot.backgroundColor = color
            paletteDots.append(dot)
            paletteStack.addArrangedSubview(dot)
        }
        paletteStack.setContentHuggingPriority(.required, for: .horizontal)
        paletteStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let paletteRow = UIStackView(arrangedSubviews: [paletteLabel, paletteStack])
        paletteRow.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        paletteRow.alignment = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .leading : .center
        paletteRow.distribution = .equalSpacing
        paletteRow.spacing = 8

        let noteFont = AppTypography.preferredFont(forTextStyle: .caption1)
        note.attributedText = Self.storageNote(font: noteFont)
        note.adjustsFontForContentSizeCategory = true
        note.numberOfLines = 0

        // 内容放进滚动视图，大字号或横屏时仍能看到输入框和说明
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        scroll.keyboardDismissMode = .none

        let content = UIStackView(arrangedSubviews: [fieldBackground, paletteRow, note])
        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 14
        content.setCustomSpacing(10, after: paletteRow)

        [scroll, content, fieldBackground].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(content)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),

            fieldBackground.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            fieldRow.leadingAnchor.constraint(equalTo: fieldBackground.leadingAnchor, constant: 12),
            fieldRow.trailingAnchor.constraint(equalTo: fieldBackground.trailingAnchor, constant: -10),
            fieldRow.topAnchor.constraint(equalTo: fieldBackground.topAnchor, constant: 10),
            fieldRow.bottomAnchor.constraint(equalTo: fieldBackground.bottomAnchor, constant: -10)
        ])

        applyFieldBorder()
        nameDidChange()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        field.becomeFirstResponder()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyFieldBorder()
            updatePaletteHighlight()
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            note.attributedText = Self.storageNote(font: AppTypography.preferredFont(forTextStyle: .caption1))
        }
    }

    private var trimmedName: String {
        (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func nameDidChange() {
        let name = trimmedName
        if name.isEmpty {
            activeColorIndex = nil
            badgeIcon.configure(color: CollectionFolderStyle.uncategorizedColor)
        } else {
            let index = CollectionFolderPalette.index(for: name)
            activeColorIndex = index
            badgeIcon.configure(color: CollectionFolderStyle.color(at: index))
        }
        updatePaletteHighlight()
        // 中文输入法还在选字时，文本里是带空格的拼音，选定后才能保存
        saveItem?.isEnabled = !name.isEmpty && field.markedTextRange == nil
    }

    private func updatePaletteHighlight() {
        for (index, dot) in paletteDots.enumerated() {
            let picked = activeColorIndex == index
            dot.alpha = picked ? 1 : 0.32
            dot.transform = picked ? CGAffineTransform(scaleX: 1.35, y: 1.35) : .identity
        }
    }

    private func applyFieldBorder() {
        fieldBackground.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).resolvedColor(with: traitCollection).cgColor
    }

    private func save() {
        let name = trimmedName
        guard !name.isEmpty, field.markedTextRange == nil else { return }
        let onSave = onSave
        dismiss(animated: true) { onSave(name) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        save()
        return false
    }

    private static func storageNote(font: UIFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let cloud = UIImage(systemName: "icloud", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal) {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: cloud)))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: CollectionFolderCloudCopy.storageNote))
        text.addAttributes([.font: font, .foregroundColor: UIColor.secondaryLabel], range: NSRange(location: 0, length: text.length))
        return text
    }
}

/// 新建和改名入口统一走半屏面板。
enum CollectionFolderNamePrompt {
    @MainActor
    static func present(
        on presenter: UIViewController,
        title: String,
        initialName: String?,
        onSave: @escaping (String) -> Void
    ) {
        let sheet = CollectionFolderNameSheetViewController(title: title, initialName: initialName, onSave: onSave)
        let navigation = UINavigationController(rootViewController: sheet)
        if let controller = navigation.sheetPresentationController {
            // 小屏保持紧凑高度，大字号时可拉到全屏
            if #available(iOS 16.0, *) {
                controller.detents = [.custom(identifier: .init("collection-folder-name")) { context in
                    min(260, context.maximumDetentValue)
                }, .large()]
            } else {
                controller.detents = [.medium(), .large()]
            }
            controller.prefersGrabberVisible = true
        }
        presenter.present(navigation, animated: true)
    }
}
