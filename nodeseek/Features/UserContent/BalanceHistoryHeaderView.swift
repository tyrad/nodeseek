import SkeletonKit
import UIKit

@MainActor
final class BalanceHistoryHeaderView: UIView {
    struct Content {
        let balance: Int?
        let accessibilityLabel: String
        let owner: String?
    }

    private let contentProvider: () -> Content
    private let caption = UILabel()
    private let balanceLabel = UILabel()
    private let balancePlaceholder = SkeletonView(style: .init(duration: 0)) { canvas in
        canvas.rect(x: 0, y: 0, width: canvas.width, height: canvas.height)
    }
    private let ownerLabel = UILabel()

    init(symbol: String, title: String, identifier: String, contentProvider: @escaping () -> Content) {
        self.contentProvider = contentProvider
        super.init(frame: .zero)
        let icon = UILabel()
        icon.text = symbol
        icon.font = AppTypography.font(exactPointSize: 40)
        icon.textAlignment = .center
        icon.isAccessibilityElement = false
        icon.translatesAutoresizingMaskIntoConstraints = false

        caption.text = title
        caption.textColor = .secondaryLabel
        balanceLabel.textColor = ReadingColors.text
        balanceLabel.accessibilityIdentifier = "\(identifier)-balance"
        balancePlaceholder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        balancePlaceholder.frame = balanceLabel.bounds
        balanceLabel.addSubview(balancePlaceholder)
        ownerLabel.accessibilityIdentifier = "\(identifier)-owner"
        ownerLabel.textColor = .secondaryLabel
        [balanceLabel, ownerLabel].forEach {
            $0.numberOfLines = 0
        }
        let headerStack = UIStackView()
        headerStack.axis = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2
        [caption, balanceLabel, ownerLabel].forEach { headerStack.addArrangedSubview($0) }
        let content = UIStackView(arrangedSubviews: [icon, headerStack])
        content.alignment = .center
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.heightAnchor.constraint(equalToConstant: 52),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(loading: Bool) {
        let content = contentProvider()
        caption.font = AppTypography.font(basePointSize: 12)
        balanceLabel.font = AppTypography.monospacedDigitFont(basePointSize: 28, weight: .bold)
        ownerLabel.font = AppTypography.font(basePointSize: 12)
        let balance = content.balance
        balanceLabel.text = balance.map(String.init) ?? (loading ? "      " : "—")
        balancePlaceholder.isHidden = balance != nil || !loading
        balanceLabel.accessibilityLabel = content.accessibilityLabel
        ownerLabel.text = content.owner
        ownerLabel.isHidden = content.owner?.isEmpty != false
    }
}
