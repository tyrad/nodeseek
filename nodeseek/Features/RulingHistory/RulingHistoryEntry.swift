import UIKit

enum RulingHistoryStrings {
    static func text(_ key: String) -> String { NSLocalizedString(key, tableName: "RulingHistory", comment: "") }
}

/// 只有登录后才显示管理记录入口；登录状态变化时通知详情页刷新可见楼层。
final class RulingHistoryAvailability: NSObject {
    static let shared = RulingHistoryAvailability()
    static let didChangeNotification = Notification.Name("RulingHistoryAvailability.didChange")

    private(set) var isAvailable = false
    private let store: CurrentAccountStore
    private var refreshTask: Task<Void, Never>?

    init(store: CurrentAccountStore = .shared) {
        self.store = store
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: .nodeSeekAccountSessionDidChange, object: nil)
        refresh()
    }

    @objc func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self, store] in
            let loggedIn = await store.snapshot()?.account.isLoggedIn == true
            guard let self, !Task.isCancelled, loggedIn != isAvailable else { return }
            isAvailable = loggedIn
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }
}

/// 详情页楼层的接入点：满足条件时返回点按动作，否则返回 nil，楼层不显示入口。
enum RulingHistoryEntry {
    nonisolated static func supportsLookup(_ text: String) -> Bool {
        switch text {
        case "违规禁止", "骗子", "疑似骗子", "低信誉", "跑路", "疑似跑路", "已停用":
            return true
        default:
            return text.contains("禁言") || text.contains("封禁")
        }
    }

    static func action(authorName: String, profileURL: URL?, avatarURL: URL?, badges: [String],
                       availability: RulingHistoryAvailability = .shared,
                       from presenter: UIViewController, openLink: @escaping (URL) -> Void) -> (() -> Void)? {
        guard availability.isAvailable, badges.contains(where: supportsLookup),
              let profileURL, let uid = NodeSeekUserIDResolver.uid(from: profileURL),
              let name = AuthorDisplayPolicy.displayName(from: authorName) else { return nil }
        return { [weak presenter] in
            guard let presenter, presenter.presentedViewController == nil else { return }
            let sheet = RulingHistorySheetViewController(uid: uid, name: name, avatarURL: avatarURL)
            sheet.onOpenLink = { [weak presenter] url in
                presenter?.dismiss(animated: true) { openLink(url) }
            }
            presenter.present(sheet, animated: true)
        }
    }
}

/// 紧跟作者状态标签的独立图标。视觉随楼层元信息字号，点击区域扩到 44×44。
final class RulingHistoryEntryButton: UIButton {
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        tintColor = .secondaryLabel
        accessibilityIdentifier = "detail-ruling-history-button"
        accessibilityLabel = RulingHistoryStrings.text("entry")
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateSymbol(font: UIFont) {
        let config = UIImage.SymbolConfiguration(font: font, scale: .medium)
        setImage(UIImage(systemName: "info.circle", withConfiguration: config), for: .normal)
    }

    /// 图标比 44pt 小，楼层的 hitTest 先用它判断扩展后的点击区域。
    func expandedHit(_ point: CGPoint, in view: UIView) -> UIView? {
        guard onTap != nil, superview != nil, !isHidden, window != nil else { return nil }
        let rect = convert(bounds, to: view)
        let dx = min(0, (rect.width - 44) / 2)
        let dy = min(0, (rect.height - 44) / 2)
        return rect.insetBy(dx: dx, dy: dy).contains(point) ? self : nil
    }

    @objc private func tapped() { onTap?() }
}
