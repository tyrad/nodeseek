import UIKit

/// 设置 › 帖子与私信
final class SettingsPostsMessagesViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case posts
        case readLater
        case messages
    }

    private let registrationStore: RegistrationIndexStore
    private let signatureDisplaySettings: PostSignatureDisplaySettings
    private let replyPaginationSettings: ReplyPaginationDisplaySettings
    private let readLaterSettings: ReadLaterSettings
    private let clipboardSettings: ClipboardLinkSettings
    private let peerReadSettings: DirectMessagePeerReadSettings

    init(
        signatureDisplaySettings: PostSignatureDisplaySettings = .shared,
        registrationStore: RegistrationIndexStore? = nil,
        replyPaginationSettings: ReplyPaginationDisplaySettings = .shared,
        readLaterSettings: ReadLaterSettings = .shared,
        clipboardSettings: ClipboardLinkSettings = .shared,
        peerReadSettings: DirectMessagePeerReadSettings = .shared
    ) {
        self.registrationStore = registrationStore ?? .shared
        self.signatureDisplaySettings = signatureDisplaySettings
        self.replyPaginationSettings = replyPaginationSettings
        self.readLaterSettings = readLaterSettings
        self.clipboardSettings = clipboardSettings
        self.peerReadSettings = peerReadSettings
        super.init(style: .insetGrouped)
        title = SettingsL10n.text("帖子与私信")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.accessibilityIdentifier = "settings-posts-messages-table-view"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .posts: return 4
        // 总开关打开后才有侧滑子开关。
        case .readLater: return readLaterSettings.isEnabled ? 2 : 1
        default: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .posts: return SettingsL10n.text("帖子")
        case .readLater: return SettingsL10n.text("稍后阅读")
        default: return SettingsL10n.text("私信")
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
    }

    private func setReadLaterEnabled(_ isEnabled: Bool) {
        guard isEnabled != readLaterSettings.isEnabled else { return }
        readLaterSettings.isEnabled = isEnabled
        let swipeRow = [IndexPath(row: 1, section: Section.readLater.rawValue)]
        if isEnabled {
            tableView.insertRows(at: swipeRow, with: .fade)
        } else {
            tableView.deleteRows(at: swipeRow, with: .fade)
        }
    }

    private func makeCell(at indexPath: IndexPath) -> UITableViewCell {
        switch (Section(rawValue: indexPath.section), indexPath.row) {
        case (.posts, 0):
            return SettingsCells.toggle(
                SettingsL10n.text("显示帖子签名"),
                symbol: "signature",
                isOn: signatureDisplaySettings.showsSignatures,
                identifier: "settings-post-signature-cell",
                switchIdentifier: "settings-post-signature-switch"
            ) { [signatureDisplaySettings] in signatureDisplaySettings.setShowsSignatures($0) }
        case (.posts, 1):
            return SettingsCells.toggle(
                SettingsL10n.text("显示账号加入时间"),
                detail: SettingsL10n.text("根据 UID 推算"),
                symbol: "calendar",
                isOn: registrationStore.enabled,
                identifier: "settings-account-age-cell",
                switchIdentifier: "settings-account-age-switch"
            ) { [registrationStore] in registrationStore.setEnabled($0) }
        case (.posts, 2):
            return SettingsCells.toggle(
                SettingsL10n.text("主帖下方显示回复页码"),
                symbol: "list.number",
                isOn: replyPaginationSettings.showsInlineBar,
                identifier: "settings-reply-pagination-cell",
                switchIdentifier: "settings-reply-pagination-switch"
            ) { [replyPaginationSettings] in replyPaginationSettings.setShowsInlineBar($0) }
        case (.posts, _):
            return SettingsCells.toggle(
                SettingsL10n.text("剪贴板链接提示"),
                detail: SettingsL10n.text("回到 App 时只检测有没有网址，点「粘贴」后才读取内容。"),
                symbol: "doc.on.clipboard",
                isOn: clipboardSettings.isEnabled,
                identifier: "settings-clipboard-link-cell",
                switchIdentifier: "settings-clipboard-link-switch"
            ) { [clipboardSettings] in clipboardSettings.isEnabled = $0 }
        case (.readLater, 0):
            return SettingsCells.toggle(
                SettingsL10n.text("开启稍后阅读"),
                detail: SettingsL10n.text("没看完的帖子先存下来，下次接着看。"),
                symbol: "eyeglasses",
                isOn: readLaterSettings.isEnabled,
                identifier: "settings-read-later-cell",
                switchIdentifier: "settings-read-later-switch"
            ) { [weak self] in self?.setReadLaterEnabled($0) }
        case (.readLater, _):
            return SettingsCells.toggle(
                SettingsL10n.text("侧滑返回时加入"),
                detail: SettingsL10n.text("右滑返回时，把手指拖到右下角松开。"),
                symbol: "hand.draw",
                isOn: readLaterSettings.addsOnSwipeBack,
                identifier: "settings-read-later-swipe-cell",
                switchIdentifier: "settings-read-later-swipe-switch"
            ) { [readLaterSettings] in readLaterSettings.addsOnSwipeBack = $0 }
        default:
            return SettingsCells.toggle(
                SettingsL10n.text("显示对方未读"),
                symbol: "envelope.badge",
                isOn: peerReadSettings.showsPeerUnread,
                identifier: "settings-dm-peer-unread-cell",
                switchIdentifier: "settings-dm-peer-unread-switch"
            ) { [peerReadSettings] in peerReadSettings.setShowsPeerUnread($0) }
        }
    }
}
