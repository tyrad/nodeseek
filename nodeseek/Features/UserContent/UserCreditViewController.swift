import UIKit

extension UserCreditViewModel: BalanceHistoryModel {}

@MainActor
final class UserCreditViewController: BalanceHistoryViewController<UserCreditViewModel>, UITableViewDataSource {
    init(uid: Int, profile: UserProfileRecord? = nil, client: (any UserCreditLoading)? = nil) {
        let model = UserCreditViewModel(uid: uid, profile: profile, client: client ?? NodeSeekUserContentClient())
        let header = BalanceHistoryHeaderView(symbol: "🍗", title: "鸡腿余额", identifier: "credit") {
            let balance = model.profile?.coin
            return .init(
                balance: balance,
                accessibilityLabel: balance.map { "鸡腿余额 \($0)" } ?? "鸡腿余额暂不可用",
                owner: model.profile?.name
            )
        }
        super.init(model: model, header: header, emptyMessage: "暂无鸡腿记录", skeleton: .credit)
        title = "鸡腿明细"
        tableView.accessibilityIdentifier = "credit-list"
        tableView.estimatedRowHeight = 74
        tableView.register(UserCreditCell.self, forCellReuseIdentifier: "record")
        tableView.dataSource = self
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visibleRecordCount }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { "变动记录" }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "record", for: indexPath) as! UserCreditCell
        let record = model.records[indexPath.row]
        cell.configure(record: record)
        return cell
    }
}
