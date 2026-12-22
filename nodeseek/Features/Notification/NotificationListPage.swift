import UIKit

final class NotificationListPage: UIViewController {
    let notificationTab: NodeSeekNotificationTab
    let tableView = UITableView(frame: .zero, style: .plain)
    let refreshControl = UIRefreshControl()
    private let loadingView = NotificationLoadingView()
    private let emptyLabel = UILabel()

    init(tab: NodeSeekNotificationTab) {
        notificationTab = tab
        super.init(nibName: nil, bundle: nil)
        tableView.backgroundColor = .systemBackground
        tableView.separatorColor = .separator
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 82
        tableView.register(NotificationMentionCell.self, forCellReuseIdentifier: NotificationMentionCell.reuseIdentifier)
        tableView.register(NotificationMessageCell.self, forCellReuseIdentifier: NotificationMessageCell.reuseIdentifier)
        tableView.refreshControl = refreshControl
        emptyLabel.font = AppTypography.font(.subheadline)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        switch tab {
        case .atMe: emptyLabel.text = AppL10n.text("没有@消息")
        case .reply: emptyLabel.text = AppL10n.text("没有新的评论")
        case .message: emptyLabel.text = AppL10n.text("没有私信")
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = tableView
    }

    func updateTextSize() {
        emptyLabel.font = AppTypography.font(.subheadline)
        loadingView.updateTextSize()
        tableView.reloadData()
    }

    func render(isLoading: Bool, isEmpty: Bool) {
        if isLoading {
            loadingView.startAnimating()
            tableView.backgroundView = loadingView
        } else {
            loadingView.stopAnimating()
            tableView.backgroundView = isEmpty ? emptyLabel : nil
        }
        tableView.reloadData()
    }
}

private final class NotificationLoadingView: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.systemBackground

        label.text = AppL10n.text("加载中")
        label.font = AppTypography.font(.subheadline)
        label.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [indicator, label])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateTextSize() {
        label.font = AppTypography.font(.subheadline)
    }

    func startAnimating() {
        indicator.startAnimating()
    }

    func stopAnimating() {
        indicator.stopAnimating()
    }
}
