import UIKit

extension SeekMailDestination {
    /// 首页 Tab 用短名，抽屉和标题仍用完整名称。
    var shortName: String {
        switch self {
        case .flagged: SeekMailL10n.text("星标")
        case .drafts: SeekMailL10n.text("草稿")
        default: name
        }
    }

    var storageValue: String {
        switch self {
        case .folder(let id, let name): "folder:\(id):\(name)"
        case .tag(let id, let name): "tag:\(id):\(name)"
        default: String(describing: self)
        }
    }

    init?(storageValue: String) {
        if let item = Self.standard.first(where: { $0.storageValue == storageValue }) {
            self = item
            return
        }
        let parts = storageValue.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let id = Int64(parts[1]) else { return nil }
        switch parts[0] {
        case "folder": self = .folder(id, parts[2])
        case "tag": self = .tag(id, parts[2])
        default: return nil
        }
    }
}

/// 首页第二行固定显示的文件夹。邮箱不限个数全部列出，文件夹只放常用的几个。
enum SeekMailHomeFolders {
    static let didChangeNotification = Notification.Name("SeekMailHomeFolders.didChange")
    static let limit = 4
    static let fallback: [SeekMailDestination] = [.inbox, .flagged, .snoozed]
    private static let key = "seekMail.homeFolders"

    static func load(defaults: UserDefaults = .standard) -> [SeekMailDestination] {
        guard let values = defaults.stringArray(forKey: key) else { return fallback }
        let items = values.compactMap(SeekMailDestination.init(storageValue:))
        return items.isEmpty ? fallback : Array(items.prefix(limit))
    }

    static func save(_ items: [SeekMailDestination], defaults: UserDefaults = .standard) {
        defaults.set(items.prefix(limit).map(\.storageValue), forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

/// 固定文件夹的横向 Tab。当前文件夹没固定时临时排在末尾，点它可关闭并回到第一个固定项。
final class SeekMailDestinationTabsView: UIView {
    var onSelect: ((SeekMailDestination) -> Void)?
    var onCloseTemporary: (() -> Void)?
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let indicator = UIView()
    private var items: [SeekMailDestination] = []
    private var buttons: [UIButton] = []
    private var selectedIndex: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        accessibilityIdentifier = "seek-mail-home-folders"
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        indicator.backgroundColor = .label
        scrollView.addSubview(indicator)
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        NSLayoutConstraint.activate([
            height,
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scrollView.frameLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.frameLayoutGuide.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(pinned: [SeekMailDestination], current: SeekMailDestination?) {
        var next = pinned
        let temporary = current.flatMap { pinned.contains($0) ? nil : $0 }
        if let temporary { next.append(temporary) }
        if next != items {
            items = next
            buttons.forEach { $0.removeFromSuperview() }
            buttons = next.map { item in
                let button = UIButton(type: .system)
                button.accessibilityIdentifier = "seek-mail-home-folder-\(item.storageValue)"
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if item == temporary, item == current { onCloseTemporary?() } else { onSelect?(item) }
                }, for: .touchUpInside)
                return button
            }
            buttons.forEach(stack.addArrangedSubview)
        }
        selectedIndex = current.flatMap { next.firstIndex(of: $0) }
        for (index, button) in buttons.enumerated() {
            let item = items[index]
            let selected = index == selectedIndex
            var configuration = UIButton.Configuration.plain()
            configuration.baseForegroundColor = selected ? .label : .secondaryLabel
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            var title = AttributedString(item.shortName)
            title.font = SeekMailFont.system(15, weight: selected ? .semibold : .regular)
            configuration.attributedTitle = title
            if item == temporary {
                configuration.image = UIImage(systemName: "xmark")
                configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: SeekMailFont.system(10, weight: .semibold))
                configuration.imagePlacement = .trailing
                configuration.imagePadding = 4
                button.accessibilityHint = SeekMailL10n.text("未固定到首页，再点一次关闭")
            } else {
                button.accessibilityHint = nil
            }
            button.configuration = configuration
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        setNeedsLayout()
        // 新增的临时 Tab 要等排版后才有位置，立即排一次让下划线跟上。
        if window != nil { layoutIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let selectedIndex, buttons.indices.contains(selectedIndex) else {
            indicator.isHidden = true
            return
        }
        scrollView.layoutIfNeeded()
        stack.layoutIfNeeded()
        let frame = buttons[selectedIndex].convert(buttons[selectedIndex].bounds, to: scrollView)
        indicator.isHidden = false
        indicator.frame = CGRect(x: frame.minX + 10, y: bounds.height - 2, width: max(frame.width - 20, 0), height: 2)
        scrollView.scrollRectToVisible(frame.insetBy(dx: -24, dy: 0), animated: false)
    }
}

/// 首页列表上方：第一行切邮箱，第二行切常用文件夹。
final class SeekMailHomeHeader: UIStackView {
    let mailboxes = SeekMailMailboxTagsView()
    let folders = SeekMailDestinationTabsView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        mailboxes.singleLine = true
        addArrangedSubview(mailboxes)
        addArrangedSubview(folders)
        accessibilityIdentifier = "seek-mail-home-header"
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 设置首页显示哪些文件夹：最多 4 个，可拖动排序。
final class SeekMailHomeFoldersViewController: UITableViewController {
    private var pinned = SeekMailHomeFolders.load()
    private var custom: [SeekMailDestination] = []
    private let loadCustom: (() async throws -> [SeekMailDestination])?

    init(loadCustom: (() async throws -> [SeekMailDestination])?) {
        self.loadCustom = loadCustom
        super.init(style: .insetGrouped)
        title = SeekMailL10n.text("首页文件夹")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var available: [SeekMailDestination] {
        (SeekMailDestination.standard + custom).filter { !pinned.contains($0) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
        tableView.accessibilityIdentifier = "seek-mail-home-folders-editor"
        Task { [weak self] in
            guard let loadCustom = self?.loadCustom, let items = try? await loadCustom() else { return }
            self?.custom = items
            self?.tableView.reloadData()
        }
    }

    private func save() {
        SeekMailHomeFolders.save(pinned)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? pinned.count : available.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? SeekMailL10n.format("首页文件夹 · 最多 %@ 个", String(SeekMailHomeFolders.limit)) : SeekMailL10n.text("可添加")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? SeekMailL10n.text("其余文件夹在左上角的目录里打开。") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = indexPath.section == 0 ? pinned[indexPath.row] : available[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = item.name
        content.textProperties.font = SeekMailFont.of(.body)
        content.image = UIImage(systemName: item.label.1)
        content.imageProperties.tintColor = .label
        if indexPath.section == 1, pinned.count >= SeekMailHomeFolders.limit {
            content.textProperties.color = .secondaryLabel
        }
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "seek-mail-home-folder-option-\(item.storageValue)"
        return cell
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        if indexPath.section == 0 { return pinned.count > 1 ? .delete : .none }
        return pinned.count < SeekMailHomeFolders.limit ? .insert : .none
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete, pinned.count > 1 {
            pinned.remove(at: indexPath.row)
        } else if editingStyle == .insert, pinned.count < SeekMailHomeFolders.limit {
            pinned.append(available[indexPath.row])
        }
        save()
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, pinned.count < SeekMailHomeFolders.limit else { return }
        pinned.append(available[indexPath.row])
        save()
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section == 0 }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath,
                            toProposedIndexPath proposed: IndexPath) -> IndexPath {
        proposed.section == 0 ? proposed : IndexPath(row: pinned.count - 1, section: 0)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let item = pinned.remove(at: source.row)
        pinned.insert(item, at: destination.row)
        SeekMailHomeFolders.save(pinned)
    }
}
