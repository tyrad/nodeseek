import UIKit

@MainActor
class BalanceHistoryCell: UITableViewCell {
    private let reasonLabel = UILabel()
    private let changeLabel = UILabel()
    private let timeLabel = UILabel()
    private let balanceLabel = UILabel()

    func installSummary(detail: UIView? = nil) {
        selectionStyle = .none
        backgroundColor = .secondarySystemGroupedBackground
        [timeLabel, balanceLabel].forEach {
            $0.textColor = .secondaryLabel
        }
        [reasonLabel, changeLabel].forEach { $0.textColor = ReadingColors.text }
        [reasonLabel, changeLabel, timeLabel, balanceLabel].forEach {
            $0.numberOfLines = 0
        }
        changeLabel.textAlignment = .right
        balanceLabel.textAlignment = .right
        changeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [reasonLabel, changeLabel])
        top.alignment = .firstBaseline
        top.spacing = 12
        let bottom = UIStackView(arrangedSubviews: [timeLabel, balanceLabel])
        bottom.alignment = .firstBaseline
        bottom.spacing = 8
        let stack = UIStackView(arrangedSubviews: [top, detail, bottom].compactMap { $0 })
        stack.axis = .vertical
        stack.spacing = detail == nil ? 8 : 2
        let inset: CGFloat = detail == nil ? 14 : 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -inset)
        ])
    }

    func configureSummary(reason: String, change: String, balance: Int, createdAt: String) {
        reasonLabel.font = AppTypography.font(basePointSize: 16, weight: .semibold)
        changeLabel.font = AppTypography.monospacedDigitFont(basePointSize: 20, weight: .semibold)
        timeLabel.font = AppTypography.font(basePointSize: 12)
        balanceLabel.font = timeLabel.font
        reasonLabel.text = reason
        changeLabel.text = change
        balanceLabel.text = AppL10n.format("余额 %@", balance)
        let date = Self.fractional.date(from: createdAt) ?? Self.standard.date(from: createdAt)
        timeLabel.text = date.map { Self.display.string(from: $0) } ?? createdAt
    }

    private static let standard = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let display: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()
}
