import UIKit

final class UserCollectionCell: UITableViewCell {
    private let card = UIView()
    private let title = UILabel()
    /// 「全部」视图里标出帖子所在的分类。
    private let folderLabel = UILabel()
    private let textStack = UIStackView()
    private var folderName: String?
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.forward"))
    private var appliedOffset: CGFloat?
    private var appliedCategory: UIContentSizeCategory?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)
        title.textColor = ReadingColors.text
        title.numberOfLines = 3
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        folderLabel.textColor = .secondaryLabel
        folderLabel.numberOfLines = 1
        folderLabel.isHidden = true
        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.addArrangedSubview(title)
        textStack.addArrangedSubview(folderLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(textStack)
        card.addSubview(chevron)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            textStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -10),
            textStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            textStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            chevron.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ record: UserCollectionRecord, folderName: String? = nil) {
        title.text = record.title
        self.folderName = folderName
        folderLabel.isHidden = folderName == nil
        applyTypography()
        applyFolderText()
        accessibilityIdentifier = "user-collection-post-\(record.postID)"
        accessibilityLabel = record.title
        accessibilityValue = folderName
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        chevron.isHidden = editing
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory { applyTypography() }
    }

    private func applyTypography() {
        let offset = AppTextSizeSettings.shared.pointOffset
        let category = traitCollection.preferredContentSizeCategory
        guard appliedOffset != offset || appliedCategory != category else { return }
        appliedOffset = offset
        appliedCategory = category
        title.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: AppTypography.listTitleFont(pointOffset: offset), compatibleWith: traitCollection)
        let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: AppTypography.listMetadataFont(pointOffset: offset), compatibleWith: traitCollection)
        folderLabel.font = font
        applyFolderText()
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font, scale: .small)
    }

    private func applyFolderText() {
        guard let folderName, let font = folderLabel.font else {
            folderLabel.attributedText = nil
            return
        }
        let symbol = UIImage(systemName: "folder.fill", withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
        let text = NSMutableAttributedString()
        if let symbol {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: symbol)))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: folderName))
        text.addAttributes([.font: font, .foregroundColor: UIColor.secondaryLabel], range: NSRange(location: 0, length: text.length))
        folderLabel.attributedText = text
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        card.backgroundColor = highlighted ? .tertiarySystemGroupedBackground : .secondarySystemGroupedBackground
    }
}

final class UserCollectionSkeletonCell: UserContentSkeletonCell {
    override var showsCard: Bool { true }
}

class UserContentSkeletonCell: UITableViewCell {
    var showsCard: Bool { false }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        accessibilityElementsHidden = true
        let skeleton = UserListSkeletonView(style: .collection, rowCount: 1)
        skeleton.backgroundColor = showsCard ? .secondarySystemGroupedBackground : .clear
        skeleton.layer.cornerRadius = 14
        skeleton.layer.cornerCurve = .continuous
        skeleton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(skeleton)
        NSLayoutConstraint.activate([
            skeleton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: showsCard ? 16 : 0),
            skeleton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: showsCard ? -16 : 0),
            skeleton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            skeleton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
