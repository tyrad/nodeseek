import UIKit

/// 通栏收藏行：「全部」视图下在标题下方用极轻色点标出所属分类；自建分类里行首展示极轻等宽序号。
final class UserCollectionCell: UITableViewCell {
    struct Folder {
        let name: String
        let color: UIColor
    }

    private let indexLabel = UILabel()
    private let titleLabel = UILabel()
    private let metaDot = CollectionFolderDotView(diameter: 6)
    private let metaLabel = UILabel()
    private let metaRow = UIStackView()
    private let bodyStack = UIStackView()
    private let rowStack = UIStackView()

    private var currentTitle = ""
    private var folder: Folder?
    private var hasIndex = false
    private lazy var indexWidth = indexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
    private var appliedOffset: CGFloat?
    private var appliedCategory: UIContentSizeCategory?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .systemBackground

        indexLabel.textAlignment = .right
        indexLabel.textColor = .tertiaryLabel
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        indexLabel.isHidden = true

        titleLabel.textColor = ReadingColors.text
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail

        metaRow.axis = .horizontal
        metaRow.alignment = .center
        metaRow.spacing = 5
        metaRow.addArrangedSubview(metaDot)
        metaRow.addArrangedSubview(metaLabel)
        metaRow.isHidden = true

        bodyStack.axis = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 5
        bodyStack.addArrangedSubview(titleLabel)
        bodyStack.addArrangedSubview(metaRow)

        rowStack.axis = .horizontal
        rowStack.alignment = .firstBaseline
        rowStack.spacing = 11
        rowStack.addArrangedSubview(indexLabel)
        rowStack.addArrangedSubview(bodyStack)
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rowStack)

        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            rowStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            rowStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            rowStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13),
            indexWidth
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// folder 只在「全部」视图里传；index 只在自建分类里传，从 1 开始。
    func configure(_ record: UserCollectionRecord, folder: Folder? = nil, index: Int? = nil) {
        currentTitle = record.title
        self.folder = folder
        hasIndex = index != nil

        if let index {
            indexLabel.text = index < 100 ? String(format: "%02ld", index) : "\(index)"
            indexLabel.isHidden = false
        } else {
            indexLabel.text = nil
            indexLabel.isHidden = true
        }

        if let folder {
            metaDot.backgroundColor = folder.color
            metaLabel.text = folder.name
            metaRow.isHidden = false
        } else {
            metaLabel.text = nil
            metaRow.isHidden = true
        }

        appliedOffset = nil
        applyTypography()
        updateSeparatorInset()
        accessibilityIdentifier = "user-collection-post-\(record.postID)"
        accessibilityLabel = record.title
        accessibilityValue = folder?.name
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyTypography()
            updateSeparatorInset()
        }
    }

    private func applyTypography() {
        let offset = AppTextSizeSettings.shared.pointOffset
        let category = traitCollection.preferredContentSizeCategory
        guard appliedOffset != offset || appliedCategory != category else { return }
        appliedOffset = offset
        appliedCategory = category

        let titleFont = CollectionFolderStyle.scaledFont(16, weight: .regular, style: .body, traits: traitCollection)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5
        paragraph.lineBreakMode = .byTruncatingTail
        titleLabel.attributedText = NSAttributedString(
            string: currentTitle,
            attributes: [
                .font: titleFont,
                .foregroundColor: ReadingColors.text,
                .paragraphStyle: paragraph
            ]
        )

        let indexFont = CollectionFolderStyle.scaledFont(
            12,
            weight: .medium,
            style: .caption1,
            traits: traitCollection,
            monospacedDigits: true
        )
        indexLabel.font = indexFont
        indexWidth.constant = ceil(("00" as NSString).size(withAttributes: [.font: indexFont]).width)

        metaLabel.font = CollectionFolderStyle.scaledFont(12, weight: .medium, style: .caption1, traits: traitCollection)
    }

    private func updateSeparatorInset() {
        let leading: CGFloat = hasIndex ? (16 + indexWidth.constant + 11) : 16
        separatorInset = UIEdgeInsets(top: 0, left: leading, bottom: 0, right: 16)
    }
}

final class UserCollectionSkeletonCell: UserContentSkeletonCell {}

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
