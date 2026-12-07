import UIKit

final class DirectMessageCell: UITableViewCell {
    enum SendingStatus: Equatable {
        case none
        case sending
        case syncFailed
    }

    private static let outgoingBubbleColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.11, green: 0.26, blue: 0.46, alpha: 1)
            : UIColor(red: 0.85, green: 0.92, blue: 1.0, alpha: 1)
    }
    private static let outgoingBorderColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.systemBlue.withAlphaComponent(0.32)
            : UIColor.systemBlue.withAlphaComponent(0.16)
    }
    private static let incomingBubbleColor = UIColor.secondarySystemBackground
    private static let incomingBorderColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.separator.withAlphaComponent(0.38)
            : UIColor.separator.withAlphaComponent(0.18)
    }

    private let bubble = DirectMessageBubbleView()
    private let body = DetailBlockStack()
    private let dateLabel = UILabel()
    private let avatar = DirectMessageHitButton(type: .custom)
    private let avatarImage = UIImageView()
    private let sendingSpinner = UIActivityIndicatorView(style: .medium)
    private let syncRetryButton = DirectMessageHitButton(type: .system)
    private var openSender: (() -> Void)?
    private var retrySync: (() -> Void)?
    private var avatarID: Int?
    private var dateTop: NSLayoutConstraint!
    private var messageSpacing: NSLayoutConstraint!
    private var bodyWidth: NSLayoutConstraint!
    private var bodyTop: NSLayoutConstraint!
    private var bodyBottom: NSLayoutConstraint!
    private var bodyCenter: NSLayoutConstraint!
    private lazy var incoming = [
        avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
        bubble.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 8),
        bubble.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -20)
    ]
    private lazy var outgoing = [
        avatar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
        bubble.trailingAnchor.constraint(equalTo: avatar.leadingAnchor, constant: -8),
        bubble.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 36)
    ]

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        dateLabel.textColor = .secondaryLabel
        dateLabel.textAlignment = .center
        dateLabel.numberOfLines = 0
        let dateStack = UIStackView(arrangedSubviews: [dateLabel])
        dateStack.axis = .vertical
        dateStack.translatesAutoresizingMaskIntoConstraints = false

        bubble.translatesAutoresizingMaskIntoConstraints = false
        body.axis = .vertical
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        body.accessibilityIdentifier = "direct-message-body"
        body.onSizeChange = { [weak self] in self?.contentView.invalidateIntrinsicContentSize() }
        bubble.addSubview(body)

        avatar.accessibilityIdentifier = "direct-message-avatar"
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.addAction(UIAction { [weak self] _ in self?.openSender?() }, for: .touchUpInside)
        avatarImage.translatesAutoresizingMaskIntoConstraints = false
        avatarImage.contentMode = .scaleAspectFill
        avatarImage.clipsToBounds = true
        avatarImage.layer.cornerRadius = 15
        avatarImage.layer.borderWidth = 0.5
        avatarImage.backgroundColor = .tertiarySystemFill
        avatarImage.tintColor = .tertiaryLabel
        avatar.addSubview(avatarImage)

        contentView.addSubview(dateStack)
        contentView.addSubview(bubble)
        contentView.addSubview(avatar)

        sendingSpinner.translatesAutoresizingMaskIntoConstraints = false
        sendingSpinner.hidesWhenStopped = true
        sendingSpinner.color = .secondaryLabel
        sendingSpinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        sendingSpinner.accessibilityIdentifier = "direct-message-cell-loading"
        sendingSpinner.accessibilityLabel = DirectMessageL10n.text("发送中")
        contentView.addSubview(sendingSpinner)

        syncRetryButton.translatesAutoresizingMaskIntoConstraints = false
        syncRetryButton.setImage(
            UIImage(systemName: "arrow.clockwise.circle.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)),
            for: .normal
        )
        syncRetryButton.tintColor = .secondaryLabel
        syncRetryButton.isHidden = true
        syncRetryButton.accessibilityIdentifier = "direct-message-cell-sync-retry"
        syncRetryButton.accessibilityLabel = DirectMessageL10n.text("刷新")
        syncRetryButton.addAction(UIAction { [weak self] _ in self?.retrySync?() }, for: .touchUpInside)
        contentView.addSubview(syncRetryButton)

        dateTop = dateStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 0)
        messageSpacing = bubble.topAnchor.constraint(equalTo: dateStack.bottomAnchor, constant: 10)
        bodyWidth = body.widthAnchor.constraint(equalToConstant: 1)
        bodyTop = body.topAnchor.constraint(greaterThanOrEqualTo: bubble.topAnchor, constant: 9)
        bodyBottom = body.bottomAnchor.constraint(lessThanOrEqualTo: bubble.bottomAnchor, constant: -9)
        bodyCenter = body.centerYAnchor.constraint(equalTo: bubble.centerYAnchor)

        let bodyLeading = body.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 13)
        bodyLeading.priority = .defaultHigh
        let bodyTrailing = body.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -13)
        bodyTrailing.priority = .defaultHigh

        NSLayoutConstraint.activate(incoming + [
            dateStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            dateStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            dateTop,
            messageSpacing,
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
            bubble.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            body.leadingAnchor.constraint(greaterThanOrEqualTo: bubble.leadingAnchor, constant: 13),
            body.trailingAnchor.constraint(lessThanOrEqualTo: bubble.trailingAnchor, constant: -13),
            body.centerXAnchor.constraint(equalTo: bubble.centerXAnchor),
            bodyLeading,
            bodyTrailing,
            bodyWidth,
            bodyTop,
            bodyBottom,
            bodyCenter,
            avatar.widthAnchor.constraint(equalToConstant: 30),
            avatar.heightAnchor.constraint(equalToConstant: 30),
            avatar.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -2),
            avatarImage.leadingAnchor.constraint(equalTo: avatar.leadingAnchor),
            avatarImage.trailingAnchor.constraint(equalTo: avatar.trailingAnchor),
            avatarImage.topAnchor.constraint(equalTo: avatar.topAnchor),
            avatarImage.bottomAnchor.constraint(equalTo: avatar.bottomAnchor),
            sendingSpinner.trailingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: -8),
            sendingSpinner.centerYAnchor.constraint(equalTo: bubble.centerYAnchor),
            syncRetryButton.trailingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: -8),
            syncRetryButton.centerYAnchor.constraint(equalTo: bubble.centerYAnchor),
            syncRetryButton.widthAnchor.constraint(equalToConstant: 20),
            syncRetryButton.heightAnchor.constraint(equalToConstant: 20)
        ])
        updateAvatarBorder()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateAvatarBorder()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearAvatar()
        sendingSpinner.stopAnimating()
        syncRetryButton.isHidden = true
        retrySync = nil
        body.removeAllBlocks()
    }

    static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular, traits: UITraitCollection) -> UIFont {
        let base: CGFloat = style == .footnote ? 12 : 16
        return UIFontMetrics(forTextStyle: style).scaledFont(
            for: AppTypography.font(basePointSize: base, weight: weight),
            compatibleWith: AppTypography.fixedContentSizeTraits(traits)
        )
    }

    static func appearance(listWidth: CGFloat, traits: UITraitCollection) -> DetailTextAppearance {
        let width = max(1, floor(min(listWidth * 0.76, listWidth - 86, 428)) - 26)
        return .init(width: width, pointSize: font(.body, traits: traits).pointSize,
                     scale: max(traits.displayScale, 1), dark: traits.userInterfaceStyle == .dark, compactWidth: true)
    }

    func configure(
        _ message: DirectMessage,
        fromCurrentUser: Bool,
        showDate: Bool,
        isContinuation: Bool,
        showAvatar: Bool,
        continuesBelow: Bool = false,
        sendingStatus: SendingStatus = .none,
        senderName: String,
        appearance: DetailTextAppearance,
        blocks: [DetailLayoutBlock],
        textOffset: CGFloat,
        openURL: @escaping (URL) -> Void,
        openImage: @escaping (URL) -> Void,
        openSender: @escaping () -> Void,
        onRetrySync: (() -> Void)? = nil
    ) {
        NSLayoutConstraint.deactivate(fromCurrentUser ? incoming : outgoing)
        NSLayoutConstraint.activate(fromCurrentUser ? outgoing : incoming)
        dateTop.constant = showDate ? 14 : 0
        messageSpacing.constant = showDate ? 10 : (isContinuation ? 3 : 12)

        retrySync = onRetrySync
        switch (fromCurrentUser, sendingStatus) {
        case (true, .sending):
            sendingSpinner.startAnimating()
            syncRetryButton.isHidden = true
        case (true, .syncFailed):
            sendingSpinner.stopAnimating()
            syncRetryButton.isHidden = false
        default:
            sendingSpinner.stopAnimating()
            syncRetryButton.isHidden = true
        }

        bubble.applyStyle(
            fill: fromCurrentUser ? Self.outgoingBubbleColor : Self.incomingBubbleColor,
            stroke: fromCurrentUser ? Self.outgoingBorderColor : Self.incomingBorderColor,
            fromCurrentUser: fromCurrentUser,
            continuesAbove: isContinuation,
            continuesBelow: continuesBelow
        )
        dateLabel.font = Self.font(.footnote, weight: .medium, traits: traitCollection)
        dateLabel.isHidden = !showDate
        dateLabel.text = showDate ? DirectMessageTimestamp.formatted(message.createdAt) : nil
        configureAvatar(for: message.senderID, name: senderName, showsAvatar: showAvatar, open: openSender)

        body.removeAllBlocks()
        body.disclosureState = .init()
        body.appearance = appearance
        body.onLink = openURL
        body.onPhotos = { urls, index in
            if urls.indices.contains(index) { openImage(urls[index]) }
        }
        body.makeImageView = { url, alt, width in
            if url.scheme?.lowercased() == "https" {
                let preview = DirectMessageImageThumbnail(url: url, alt: alt)
                preview.heightAnchor.constraint(equalToConstant: min(width, 220) * 0.72).isActive = true
                preview.addAction(UIAction { _ in openImage(url) }, for: .touchUpInside)
                return preview
            }
            let link = UIButton(type: .system)
            link.setTitle(alt.isEmpty ? DirectMessageL10n.text("查看图片") : alt, for: .normal)
            link.titleLabel?.numberOfLines = 0
            link.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            link.addAction(UIAction { _ in openURL(url) }, for: .touchUpInside)
            return link
        }
        let width = blocks.map { block -> CGFloat in
            switch block {
            case .text(let snapshot): return snapshot.size.width
            case .widget(.image): return min(appearance.width, 220)
            default: return appearance.width
            }
        }.max() ?? 1
        bodyWidth.constant = width
        let inset = max(9, abs(textOffset))
        bodyTop.constant = inset + textOffset
        bodyBottom.constant = textOffset - inset
        bodyCenter.constant = textOffset
        body.append(blocks, to: body, width: width)
        accessibilityIdentifier = "direct-message-row-\(message.id)"
    }

    // 按实际字形居中，移动整块选区视图，使文字和选择手柄保持对齐。
    nonisolated static func textAlignmentOffset(in blocks: [DetailLayoutBlock], pointSize: CGFloat) -> CGFloat {
        guard blocks.count == 1, case .text(let snapshot) = blocks[0], snapshot.stickers.isEmpty,
              let first = snapshot.tiles.lazy.compactMap({ Self.inkRows(in: $0) }).first else { return 0 }
        let last = snapshot.tiles.count == 1 ? first : snapshot.tiles.reversed().lazy.compactMap { Self.inkRows(in: $0) }.first ?? first
        let offset = (snapshot.size.height - first.lowerBound - last.upperBound) / 2
        let limit = max(8, pointSize * 0.3)
        return min(limit, max(-limit, offset))
    }

    private nonisolated static func inkRows(in tile: DetailTextSnapshot.Tile) -> Range<CGFloat>? {
        let width = tile.image.width
        let height = tile.image.height
        guard let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let buffer = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        mask.draw(tile.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let stride = mask.bytesPerRow
        func hasInk(_ row: Int) -> Bool {
            let start = row * stride
            return (0..<width).contains { buffer[start + $0 * 4 + 3] >= 128 }
        }
        guard let first = (0..<height).first(where: hasInk),
              let last = (first..<height).last(where: hasInk) else { return nil }
        let pixelHeight = tile.rect.height / CGFloat(height)
        return (tile.rect.minY + CGFloat(first) * pixelHeight)..<(tile.rect.minY + CGFloat(last + 1) * pixelHeight)
    }

    private func configureAvatar(for id: Int, name: String, showsAvatar: Bool, open: @escaping () -> Void) {
        avatar.isHidden = !showsAvatar
        guard showsAvatar else {
            clearAvatar()
            return
        }
        avatar.accessibilityLabel = String(format: DetailListStrings.text("view-profile"), name)
        openSender = open
        guard id != avatarID else { return }
        avatarID = id
        avatarImage.image = nil
        AvatarImageLoader.shared.loadAvatar(into: avatarImage, postID: "\(id)",
            avatarURL: NodeSeekNotificationURLBuilder.avatarURL(memberID: id))
    }

    private func clearAvatar() {
        AvatarImageLoader.shared.cancel(on: avatarImage)
        avatarImage.image = nil
        avatarID = nil
        openSender = nil
    }

    private func updateAvatarBorder() {
        avatarImage.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).resolvedColor(with: traitCollection).cgColor
    }
}

/// 保持视觉尺寸紧凑，同时保证满足 44×44pt 最小触控热区。
final class DirectMessageHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let minSide: CGFloat = 44
        let dx = max(0, (minSide - bounds.width) / 2)
        let dy = max(0, (minSide - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

/// 支持同组连续消息的非对称圆角与动态语义描边。
private final class DirectMessageBubbleView: UIView {
    private let shapeLayer = CAShapeLayer()
    private var fillColor: UIColor = .clear
    private var strokeColor: UIColor = .clear
    private var fromCurrentUser = false
    private var continuesAbove = false
    private var continuesBelow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        shapeLayer.lineWidth = 0.5
        layer.insertSublayer(shapeLayer, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyStyle(
        fill: UIColor,
        stroke: UIColor,
        fromCurrentUser: Bool,
        continuesAbove: Bool,
        continuesBelow: Bool
    ) {
        self.fillColor = fill
        self.strokeColor = stroke
        self.fromCurrentUser = fromCurrentUser
        self.continuesAbove = continuesAbove
        self.continuesBelow = continuesBelow
        updateColors()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        shapeLayer.frame = bounds
        shapeLayer.path = Self.bubblePath(
            in: bounds.insetBy(dx: 0.25, dy: 0.25),
            trailingTail: fromCurrentUser != (effectiveUserInterfaceLayoutDirection == .rightToLeft),
            continuesAbove: continuesAbove,
            continuesBelow: continuesBelow
        ).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateColors()
        }
    }

    private func updateColors() {
        shapeLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
        shapeLayer.strokeColor = strokeColor.resolvedColor(with: traitCollection).cgColor
    }

    static func bubblePath(
        in rect: CGRect,
        trailingTail: Bool,
        continuesAbove: Bool,
        continuesBelow: Bool
    ) -> UIBezierPath {
        let large = min(18, rect.height / 2, rect.width / 2)
        let small = min(6, large)
        let topLeft = (!trailingTail && continuesAbove) ? small : large
        let topRight = (trailingTail && continuesAbove) ? small : large
        let bottomLeft = (!trailingTail && continuesBelow) ? small : large
        let bottomRight = (trailingTail && continuesBelow) ? small : large

        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX + topLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
        path.addArc(withCenter: CGPoint(x: rect.maxX - topRight, y: rect.minY + topRight),
                    radius: topRight, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
        path.addArc(withCenter: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY - bottomRight),
                    radius: bottomRight, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
        path.addArc(withCenter: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY - bottomLeft),
                    radius: bottomLeft, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
        path.addArc(withCenter: CGPoint(x: rect.minX + topLeft, y: rect.minY + topLeft),
                    radius: topLeft, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        return path
    }
}

/// 按系统区域自动本地化的聊天时间格式化，缓存格式化器避免滚动抖动。
@MainActor
private enum DirectMessageTimestamp {
    private static var cachedLocaleID = Locale.current.identifier
    private static var timeFormatter = makeTimeFormatter()
    private static var relativeFormatter = makeRelativeFormatter()
    private static var weekdayFormatter = makeWeekdayFormatter()
    private static var yearMonthDayFormatter = makeYearMonthDayFormatter()
    private static var fullFormatter = makeFullFormatter()

    static func formatted(_ date: Date, now: Date = .now) -> String {
        ensureLocale()
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return relativeFormatter.string(from: date)
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)),
           date >= weekAgo, date < now {
            return weekdayFormatter.string(from: date)
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return yearMonthDayFormatter.string(from: date)
        }
        return fullFormatter.string(from: date)
    }

    private static func ensureLocale() {
        let current = Locale.current.identifier
        guard cachedLocaleID != current else { return }
        cachedLocaleID = current
        timeFormatter = makeTimeFormatter()
        relativeFormatter = makeRelativeFormatter()
        weekdayFormatter = makeWeekdayFormatter()
        yearMonthDayFormatter = makeYearMonthDayFormatter()
        fullFormatter = makeFullFormatter()
    }

    private static func makeTimeFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }

    private static func makeRelativeFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }

    private static func makeWeekdayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        return formatter
    }

    private static func makeYearMonthDayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd jmm")
        return formatter
    }

    private static func makeFullFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }
}
