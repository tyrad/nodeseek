import UIKit

final class DirectMessageAttachmentStrip: UIScrollView {
    var onPreview: ((String) -> Void)?
    var onRemove: ((String) -> Void)?

    private let row = UIStackView()
    private var displayed: [DirectMessageDrafts.Attachment] = []
    /// 图层边框色不会自动跟随深浅色，切换外观时按记录重新解析。
    private var borderedPreviews: [(view: UIView, failed: Bool)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "direct-message-attachments"
        showsHorizontalScrollIndicator = false
        alwaysBounceHorizontal = true
        clipsToBounds = true
        contentInset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let height = heightAnchor.constraint(equalToConstant: 80)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            row.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(_ attachments: [DirectMessageDrafts.Attachment]) {
        guard !displayed.elementsEqual(attachments, by: { $0.id == $1.id && $0.state == $1.state }) else { return }
        displayed = attachments
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        borderedPreviews.removeAll()
        attachments.forEach { row.addArrangedSubview(makeTile($0)) }
        isHidden = attachments.isEmpty
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        borderedPreviews.forEach { applyBorderColor(to: $0.view, failed: $0.failed) }
    }

    private func applyBorderColor(to preview: UIView, failed: Bool) {
        let color = failed ? UIColor.systemRed : UIColor.separator.withAlphaComponent(0.32)
        preview.layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
    }

    private func makeTile(_ attachment: DirectMessageDrafts.Attachment) -> UIView {
        let tile = UIView()
        let preview: UIButton
        if let url = attachment.url, attachment.thumbnail == nil {
            preview = DirectMessageImageThumbnail(url: url, alt: "")
        } else {
            preview = UIButton(type: .custom)
            let image = UIImageView(image: attachment.thumbnail ?? UIImage(systemName: "photo"))
            image.contentMode = attachment.thumbnail == nil ? .center : .scaleAspectFill
            image.tintColor = .secondaryLabel
            image.translatesAutoresizingMaskIntoConstraints = false
            preview.addSubview(image)
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
                image.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
                image.topAnchor.constraint(equalTo: preview.topAnchor),
                image.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
            ])
            preview.isEnabled = attachment.thumbnail != nil || attachment.url != nil
        }
        preview.accessibilityIdentifier = "direct-message-attachment-preview"
        preview.accessibilityLabel = DirectMessageL10n.text("查看图片")
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.backgroundColor = .tertiarySystemFill
        preview.layer.cornerCurve = .continuous
        preview.layer.cornerRadius = 12
        preview.layer.borderWidth = attachment.state == .failed ? 1.5 : 0.5
        borderedPreviews.append((preview, attachment.state == .failed))
        applyBorderColor(to: preview, failed: attachment.state == .failed)
        preview.clipsToBounds = true
        preview.addAction(UIAction { [weak self] _ in self?.onPreview?(attachment.id) }, for: .touchUpInside)

        switch attachment.state {
        case .uploading:
            let scrim = UIView()
            scrim.backgroundColor = UIColor.black.withAlphaComponent(0.38)
            scrim.isUserInteractionEnabled = false
            scrim.translatesAutoresizingMaskIntoConstraints = false
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = .white
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            scrim.addSubview(spinner)
            preview.addSubview(scrim)
            NSLayoutConstraint.activate([
                scrim.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
                scrim.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
                scrim.topAnchor.constraint(equalTo: preview.topAnchor),
                scrim.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
                spinner.centerXAnchor.constraint(equalTo: scrim.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: scrim.centerYAnchor)
            ])
        case .failed:
            let scrim = UIView()
            scrim.backgroundColor = UIColor.black.withAlphaComponent(0.42)
            scrim.isUserInteractionEnabled = false
            scrim.translatesAutoresizingMaskIntoConstraints = false
            let icon = UIImageView(image: UIImage(
                systemName: "exclamationmark.triangle.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            ))
            icon.tintColor = .systemRed
            icon.translatesAutoresizingMaskIntoConstraints = false
            scrim.addSubview(icon)
            preview.addSubview(scrim)
            NSLayoutConstraint.activate([
                scrim.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
                scrim.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
                scrim.topAnchor.constraint(equalTo: preview.topAnchor),
                scrim.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
                icon.centerXAnchor.constraint(equalTo: scrim.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: scrim.centerYAnchor)
            ])
        case .ready:
            break
        }

        let remove = DirectMessageHitButton(type: .custom)
        let badgeFill = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.30, alpha: 0.96)
                : UIColor(white: 0.20, alpha: 0.92)
        }
        let symbol = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold).applying(
            UIImage.SymbolConfiguration(paletteColors: [.white, badgeFill])
        )
        remove.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: symbol), for: .normal)
        remove.accessibilityIdentifier = "direct-message-attachment-remove"
        remove.accessibilityLabel = DirectMessageL10n.text("移除图片")
        remove.layer.shadowColor = UIColor.black.cgColor
        remove.layer.shadowOpacity = 0.24
        remove.layer.shadowRadius = 2.5
        remove.layer.shadowOffset = CGSize(width: 0, height: 1)
        remove.translatesAutoresizingMaskIntoConstraints = false
        remove.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.onRemove?(attachment.id)
        }, for: .touchUpInside)

        tile.addSubview(preview)
        tile.addSubview(remove)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 70),
            preview.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            preview.topAnchor.constraint(equalTo: tile.topAnchor, constant: 12),
            preview.widthAnchor.constraint(equalToConstant: 60),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor),
            remove.centerXAnchor.constraint(equalTo: preview.trailingAnchor, constant: -2),
            remove.centerYAnchor.constraint(equalTo: preview.topAnchor, constant: 2),
            remove.widthAnchor.constraint(equalToConstant: 22),
            remove.heightAnchor.constraint(equalTo: remove.widthAnchor)
        ])
        return tile
    }
}
