import UIKit

final class UserCreditCell: BalanceHistoryCell {
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        installSummary()
        isUserInteractionEnabled = false
    }

    func configure(record: UserCreditRecord) {
        configureSummary(reason: record.reason, change: record.changeText, balance: record.balance, createdAt: record.createdAt)
    }
}
