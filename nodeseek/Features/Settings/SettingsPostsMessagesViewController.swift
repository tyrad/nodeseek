import UIKit

/// 设置 › 帖子与私信
final class SettingsPostsMessagesViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case posts
        case messages
    }

    private let signatureDisplaySettings: PostSignatureDisplaySettings
    private let replyPaginationSettings: ReplyPaginationDisplaySettings
    private let clipboardSettings: ClipboardLinkSettings
    private let peerReadSettings: DirectMessagePeerReadSettings

    init(
        signatureDisplaySettings: PostSignatureDisplaySettings = .shared,
        replyPaginationSettings: ReplyPaginationDisplaySettings = .shared,
        clipboardSettings: ClipboardLinkSettings = .shared,
        peerReadSettings: DirectMessagePeerReadSettings = .shared
    ) {
        self.signatureDisplaySettings = signatureDisplaySettings
        self.replyPaginationSettings = replyPaginationSettings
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
        Section(rawValue: section) == .posts ? 3 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        SettingsL10n.text(Section(rawValue: section) == .posts ? "帖子" : "私信")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = makeCell(at: indexPath)
        AppTypography.applyTextSize(to: cell)
        return cell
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
                SettingsL10n.text("主帖下方显示回复页码"),
                symbol: "list.number",
                isOn: replyPaginationSettings.showsInlineBar,
                identifier: "settings-reply-pagination-cell",
                switchIdentifier: "settings-reply-pagination-switch"
            ) { [replyPaginationSettings] in replyPaginationSettings.setShowsInlineBar($0) }
        case (.posts, _):
            return SettingsCells.toggle(
                SettingsL10n.text("剪贴板链接提示"),
                detail: SettingsL10n.text("支持帖子、用户主页、私信等站内链接。回到 App 时只检测有没有网址，点按「粘贴」后才能识别链接的具体内容。同一次复制只提醒一次，正在输入时不提醒。"),
                symbol: "doc.on.clipboard",
                isOn: clipboardSettings.isEnabled,
                identifier: "settings-clipboard-link-cell",
                switchIdentifier: "settings-clipboard-link-switch"
            ) { [clipboardSettings] in clipboardSettings.isEnabled = $0 }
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
