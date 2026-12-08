//
//  HotListCell.swift
//  nodeseek
//

import UIKit

/// 热榜一行：排名｜标题（最多两行）＋信息行（小头像、作者 · 分类 · 时间、浏览/回复/热度）。
final class HotListCell: UITableViewCell {
    static let reuseIdentifier = "HotListCell"

    private enum Layout {
        static let horizontalInset: CGFloat = 16
        static let verticalInset: CGFloat = 12
        static let rankWidth: CGFloat = 28
        static let rankLeadingInset = horizontalInset - 4
        static let contentLeadingInset = rankLeadingInset + rankWidth + 8
        static let avatarSize: CGFloat = 16
        static let avatarSpacing: CGFloat = 6
        static let timeSpacing: CGFloat = 8
        static let statsSpacing: CGFloat = 10
    }

    private let avatarLoader = AvatarImageLoader.shared
    private var representedPostID: String?
    private var authorText = ""
    private var identityText = ""
    private var fullMetadataText = ""
    private var measuredMetadataWidth: CGFloat?

    private let rankLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.textColor = ReadingColors.text
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private let avatarImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.backgroundColor = .secondarySystemBackground
        imageView.tintColor = .tertiaryLabel
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 4
        imageView.image = UIImage(systemName: "person.crop.square.fill")
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let metaLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }()

    private let timeLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.isHidden = true
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    private let statsLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    private lazy var metaRow: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [avatarImageView, metaLabel, timeLabel, statsLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Layout.avatarSpacing
        stack.setCustomSpacing(Layout.statsSpacing, after: metaLabel)
        stack.setCustomSpacing(Layout.statsSpacing, after: timeLabel)
        return stack
    }()

    private lazy var contentStack: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [titleLabel, metaRow])
        stack.axis = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .systemBackground
        contentView.addSubview(rankLabel)
        contentView.addSubview(contentStack)
        separatorInset = UIEdgeInsets(top: 0, left: Layout.horizontalInset + Layout.rankWidth + 8, bottom: 0, right: 0)

        NSLayoutConstraint.activate([
            rankLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Layout.rankLeadingInset),
            rankLabel.widthAnchor.constraint(equalToConstant: Layout.rankWidth),
            rankLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            avatarImageView.widthAnchor.constraint(equalToConstant: Layout.avatarSize),
            avatarImageView.heightAnchor.constraint(equalToConstant: Layout.avatarSize),

            contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Layout.contentLeadingInset),
            contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Layout.horizontalInset),
            contentStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Layout.verticalInset),
            contentStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Layout.verticalInset)
        ])
        applyFonts()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMetadataLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if representedPostID != nil {
            avatarLoader.cancel(on: avatarImageView)
            representedPostID = nil
        }
        avatarImageView.image = UIImage(systemName: "person.crop.square.fill")
    }

    /// 已读标题用次级色，与首页列表一致。
    func configure(rank: Int, kind: HotListKind, entry: HotListEntry, timeText: String?, isVisited: Bool) {
        applyFonts()
        representedPostID = String(entry.postID)
        rankLabel.text = "\(rank)"
        let isTop = rank <= 3
        rankLabel.font = AppTypography.monospacedDigitFont(basePointSize: isTop ? 19 : 16, weight: isTop ? .heavy : .medium)
        rankLabel.textColor = isTop ? .label : .secondaryLabel
        titleLabel.text = entry.title
        titleLabel.textColor = isVisited ? .secondaryLabel : ReadingColors.unreadTitle
        authorText = entry.authorName
        identityText = [entry.authorName, entry.categoryTitle]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
        fullMetadataText = [identityText, timeText]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
        timeLabel.text = timeText
        statsLabel.attributedText = Self.stats(entry: entry, font: metaLabel.font)
        measuredMetadataWidth = nil
        updateMetadataLayout()
        setNeedsLayout()
        accessibilityLabel = [
            HotListL10n.format("第 %ld 名", rank),
            entry.title,
            fullMetadataText,
            HotListL10n.format("浏览 %ld", entry.viewCount),
            HotListL10n.format("回复 %ld", entry.commentCount),
            HotListL10n.format("热度 %ld", Self.scoreValue(entry.score))
        ].compactMap { $0 }.joined(separator: ", ")
        avatarLoader.loadAvatar(into: avatarImageView, postID: String(entry.postID), avatarURL: entry.avatarURL) { [weak self] result in
            guard case .success = result, rank <= HotListWidgetStore.maxEntries, let id = entry.authorID,
                  let thumbnail = self?.avatarImageView.image?.preparingThumbnail(of: CGSize(width: 48, height: 48)),
                  let data = thumbnail.pngData() else { return }
            HotListWidgetStore.shared.saveAvatar(data, for: id, kind: kind, rank: rank)
        }
    }

    private func applyFonts() {
        titleLabel.font = AppTypography.listTitleFont()
        metaLabel.font = AppTypography.listMetadataFont()
        timeLabel.font = metaLabel.font
        statsLabel.font = metaLabel.font
    }

    private func updateMetadataLayout() {
        let rowWidth = contentView.bounds.width - Layout.contentLeadingInset - Layout.horizontalInset
        guard rowWidth != measuredMetadataWidth else { return }
        // 初次配置时列表可能还没给单元格宽度，等布局后再测。
        measuredMetadataWidth = rowWidth > 0 ? rowWidth : nil
        let availableWidth = rowWidth - Layout.avatarSize - Layout.avatarSpacing
            - Layout.statsSpacing - statsLabel.intrinsicContentSize.width
        var text = fullMetadataText
        var showsSeparateTime = false
        if rowWidth > 0, timeLabel.text?.isEmpty == false, textWidth(text) > availableWidth {
            let identityWidth = availableWidth - Layout.timeSpacing - timeLabel.intrinsicContentSize.width
            // 作者连两个字符都放不下时，整段省略时间，避免留下读不懂的名字片段。
            let minimumAuthor = authorText.count > 2 ? String(authorText.prefix(2)) + "…" : authorText
            showsSeparateTime = textWidth(minimumAuthor) <= identityWidth
            text = showsSeparateTime && textWidth(identityText) <= identityWidth
                ? identityText : authorText
        }
        metaLabel.text = text
        timeLabel.isHidden = !showsSeparateTime
        metaRow.setCustomSpacing(showsSeparateTime ? Layout.timeSpacing : Layout.statsSpacing, after: metaLabel)
    }

    private func textWidth(_ text: String) -> CGFloat {
        let font: UIFont = metaLabel.font
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 自定义接口的热度可能超出整数范围，直接转换会崩溃。
    private static func scoreValue(_ score: Double) -> Int {
        Int(exactly: score.rounded(.towardZero)) ?? 0
    }

    /// 一万以上用当前语言的紧凑写法（如「2.3万」「23K」），避免统计数字挤掉作者和时间。
    private static func compact(_ value: Int) -> String {
        guard value >= 10_000 else { return value.formatted(.number.grouping(.never)) }
        return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    private static func stats(entry: HotListEntry, font: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let items: [(String, String, Bool)] = [
            ("eye", compact(entry.viewCount), false),
            ("bubble.left", compact(entry.commentCount), false),
            ("flame", compact(Self.scoreValue(entry.score)), true)
        ]
        let configuration = UIImage.SymbolConfiguration(font: font, scale: .small)
        for (index, item) in items.enumerated() {
            let color: UIColor = item.2 ? .label : .secondaryLabel
            let attributes: [NSAttributedString.Key: Any] = [
                .font: item.2 ? AppTypography.font(exactPointSize: font.pointSize, weight: .semibold) : font,
                .foregroundColor: color
            ]
            if index > 0 { result.append(NSAttributedString(string: "  ", attributes: attributes)) }
            if let image = UIImage(systemName: item.0, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal) {
                result.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            }
            result.append(NSAttributedString(string: " " + item.1, attributes: attributes))
        }
        return result
    }
}
