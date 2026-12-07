import UIKit

/// 系统样式列表单元格（UITableViewCell 默认样式、UIListContentConfiguration）跟随 App 字号。
/// 分组标题由系统绘制并计算高度，和导航栏标题一样保持系统默认档。
/// 系统默认字体都带语义样式，这里按样式换成「默认档字号 + App 偏移」；
/// 没有语义样式的字体是页面自己指定的，保持不变。重复调用结果一致。
extension AppTypography {
    private static let semanticTextStyles: Set<UIFont.TextStyle> = [
        .largeTitle, .title1, .title2, .title3, .headline, .subheadline,
        .body, .callout, .footnote, .caption1, .caption2
    ]

    static func appFont(matching font: UIFont) -> UIFont {
        // 新系统上普通系统字体的 textStyle 属性也有值（如 CTFontRegularUsage、CTFontSystemUIMonospacedRegular），
        // 只认语义文字样式，否则会把页面指定的字体换成系统兜底字体。
        guard let raw = font.fontDescriptor.object(forKey: .textStyle) as? String else { return font }
        let style = UIFont.TextStyle(rawValue: raw)
        guard semanticTextStyles.contains(style) else { return font }
        let base = preferredFont(forTextStyle: style)
        let traits = base.fontDescriptor.symbolicTraits.union(font.fontDescriptor.symbolicTraits)
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits) ?? base.fontDescriptor
        return UIFont(descriptor: descriptor, size: AppTextSizeSettings.adjustedPointSize(basePointSize: base.pointSize))
    }

    /// 在 cellForRowAt 返回前调用，行高按新字号计算。只处理系统默认样式的单元格，自定义子类自行设置字体。
    static func applyTextSize(to cell: UITableViewCell) {
        if var content = cell.contentConfiguration as? UIListContentConfiguration {
            content.textProperties.font = appFont(matching: content.textProperties.font)
            content.secondaryTextProperties.font = appFont(matching: content.secondaryTextProperties.font)
            cell.contentConfiguration = content
        } else if type(of: cell) == UITableViewCell.self, cell.contentConfiguration == nil {
            if let label = cell.textLabel { label.font = appFont(matching: label.font) }
            if let label = cell.detailTextLabel { label.font = appFont(matching: label.font) }
        }
    }
}
