import UIKit

extension UserStardustViewModel: BalanceHistoryModel {}

@MainActor
final class UserStardustViewController: BalanceHistoryViewController<UserStardustViewModel>, UITableViewDataSource {
    init(uid: Int, profile: UserProfileRecord? = nil, isSelf: Bool = false, client: (any UserStardustLoading)? = nil) {
        let model = UserStardustViewModel(uid: uid, profile: profile, client: client ?? NodeSeekUserContentClient())
        let header = BalanceHistoryHeaderView(symbol: "⭐", title: AppL10n.text("星辰余额"), identifier: "stardust") {
            let balance = model.profile?.stardust
            let owner = isSelf ? model.profile?.name
                : model.profile.map { "\($0.name) · UID \(model.uid)" } ?? "UID \(model.uid)"
            return .init(
                balance: balance,
                accessibilityLabel: balance.map { AppL10n.format("星辰余额 %@", $0) } ?? AppL10n.text("星辰余额暂不可用"),
                owner: owner
            )
        }
        super.init(model: model, header: header, emptyMessage: AppL10n.text("暂无星辰记录"), skeleton: .stardust)
        title = AppL10n.text("星辰账簿")
        tableView.accessibilityIdentifier = "stardust-list"
        tableView.estimatedRowHeight = 102
        tableView.register(UserStardustCell.self, forCellReuseIdentifier: "record")
        tableView.dataSource = self
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visibleRecordCount }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { AppL10n.text("变动记录") }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "record", for: indexPath) as! UserStardustCell
        let record = model.records[indexPath.row]
        cell.configure(record: record, profile: model.profile)
        cell.onSelectUser = { [weak self] uid in
            self?.navigationController?.pushViewController(UserProfileViewController(uid: uid), animated: true)
        }
        return cell
    }
}
