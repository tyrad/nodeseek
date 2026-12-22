import UIKit

nonisolated enum SettingsL10n {
    static func text(_ key: String, bundle: Bundle = .main) -> String {
        NSLocalizedString(key, tableName: "Settings", bundle: bundle, value: key, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: arguments)
    }
}

/// 设置主页和子页共用的行样式：左侧图标占位等宽，当前值放右侧，补充说明放标题下方。
@MainActor
enum SettingsCells {
    static let iconWidth: CGFloat = 32

    static func disclosure(
        _ title: String,
        value: String? = nil,
        symbol: String,
        identifier: String
    ) -> UITableViewCell {
        let cell = make(title, value: value, symbol: symbol, identifier: identifier)
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    static func toggle(
        _ title: String,
        detail: String? = nil,
        symbol: String?,
        isOn: Bool,
        isEnabled: Bool = true,
        identifier: String,
        switchIdentifier: String,
        onChange: @escaping @MainActor (Bool) -> Void
    ) -> UITableViewCell {
        let cell = make(title, detail: detail, symbol: symbol, identifier: identifier)
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.isEnabled = isEnabled
        toggle.accessibilityLabel = title
        toggle.accessibilityIdentifier = switchIdentifier
        toggle.addAction(UIAction { action in
            guard let sender = action.sender as? UISwitch else { return }
            onChange(sender.isOn)
        }, for: .valueChanged)
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        return cell
    }

    static func make(
        _ title: String,
        value: String? = nil,
        detail: String? = nil,
        symbol: String?,
        identifier: String
    ) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        // valueCell 在大字号或长译文放不下时会自动把当前值换到下一行。
        var content: UIListContentConfiguration = detail == nil ? .valueCell() : .subtitleCell()
        content.text = title
        content.textProperties.color = ReadingColors.text
        content.textProperties.numberOfLines = 0
        content.secondaryText = value ?? detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        if let symbol {
            content.image = UIImage(systemName: symbol)
            // 黑白主题：图标不用系统蓝
            content.imageProperties.tintColor = .label
            content.imageProperties.reservedLayoutSize.width = iconWidth
        }
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = identifier
        return cell
    }
}
