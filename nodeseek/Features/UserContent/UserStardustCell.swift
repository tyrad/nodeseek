import UIKit

@MainActor
final class UserStardustCell: BalanceHistoryCell {
    private let peer = StardustMemberView()
    private let member = StardustMemberView()
    private let arrow = UIImageView()
    private let members = UIStackView()
    private var equalMemberWidths: NSLayoutConstraint!
    var onSelectUser: ((Int) -> Void)?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        installSummary(detail: members)
        arrow.tintColor = .secondaryLabel
        arrow.contentMode = .scaleAspectFit
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.widthAnchor.constraint(equalToConstant: 18).isActive = true
        arrow.heightAnchor.constraint(equalToConstant: 18).isActive = true
        members.addArrangedSubview(peer)
        members.addArrangedSubview(arrow)
        members.addArrangedSubview(member)
        members.alignment = .center
        members.spacing = 8
        equalMemberWidths = peer.widthAnchor.constraint(equalTo: member.widthAnchor)
        equalMemberWidths.isActive = true
        peer.onSelect = { [weak self] uid in self?.onSelectUser?(uid) }
        member.onSelect = { [weak self] uid in self?.onSelectUser?(uid) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        peer.cancelImage()
        member.cancelImage()
        onSelectUser = nil
    }

    func configure(record: UserStardustRecord, profile: UserProfileRecord?) {
        configureSummary(reason: record.typeText, change: record.changeText, balance: record.result, createdAt: record.createdAt)
        let showsPeer = record.validPeerID != nil
        peer.isHidden = !showsPeer
        arrow.isHidden = !showsPeer
        equalMemberWidths.isActive = showsPeer
        let outgoing = record.isOutgoingTransfer
        arrow.image = UIImage(systemName: outgoing ? "arrow.left" : "arrow.right")
        arrow.accessibilityLabel = outgoing ? AppL10n.text("转给对方用户") : AppL10n.text("来自对方用户")
        arrow.isAccessibilityElement = true
        peer.configure(uid: record.validPeerID, name: nil)
        let memberName = profile?.uid == record.memberID ? profile?.name : nil
        member.configure(uid: record.memberID, name: memberName)
    }
}

@MainActor
private final class StardustMemberView: UIControl {
    private let avatar = UIImageView()
    private let nameLabel = UILabel()
    private var uid: Int?
    var onSelect: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 7
        avatar.layer.cornerCurve = .continuous
        avatar.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.textColor = ReadingColors.text
        nameLabel.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [avatar, nameLabel])
        content.alignment = .center
        content.spacing = 8
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            avatar.widthAnchor.constraint(equalToConstant: 28),
            avatar.heightAnchor.constraint(equalToConstant: 28),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
        addAction(UIAction { [weak self] _ in
            guard let self, let uid else { return }
            onSelect?(uid)
        }, for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(uid: Int?, name: String?) {
        self.uid = uid
        cancelImage()
        avatar.backgroundColor = .systemGray5
        nameLabel.font = AppTypography.font(basePointSize: 13)
        nameLabel.text = name?.isEmpty == false ? name : uid.map { "UID \($0)" }
        accessibilityLabel = nameLabel.text
        accessibilityHint = AppL10n.text("查看用户主页")
        isEnabled = uid != nil
        avatar.image = nil
        if let uid {
            AvatarImageLoader.shared.loadAvatar(into: avatar, postID: "stardust-\(uid)", avatarURL: NodeSeekNotificationURLBuilder.avatarURL(memberID: uid))
        }
    }

    func cancelImage() { AvatarImageLoader.shared.cancel(on: avatar) }
}
