//
//  AppTextSizeSettings.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import UIKit

nonisolated final class AppTextSizeSettings {
    static let didChangeNotification = Notification.Name("AppTextSizeSettings.didChange")
    static let shared = AppTextSizeSettings()

    static let minimumPointOffset: CGFloat = -4
    static let maximumPointOffset: CGFloat = 8
    static let defaultPointOffset: CGFloat = 0

    private let userDefaults: UserDefaults
    private let storageKey: String

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "appTextSizePointOffset"
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    var pointOffset: CGFloat {
        guard userDefaults.object(forKey: storageKey) != nil else {
            return Self.defaultPointOffset
        }
        return Self.normalizedPointOffset(CGFloat(userDefaults.double(forKey: storageKey)))
    }

    var displayText: String {
        Self.displayText(for: pointOffset)
    }

    func setPointOffset(_ rawValue: CGFloat) {
        let nextValue = Self.normalizedPointOffset(rawValue)
        guard nextValue != pointOffset else { return }
        userDefaults.set(Double(nextValue), forKey: storageKey)
        let postNotification = {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
        if Thread.isMainThread {
            postNotification()
        } else {
            DispatchQueue.main.async(execute: postNotification)
        }
    }

    func reset() {
        setPointOffset(Self.defaultPointOffset)
    }

    static func normalizedPointOffset(_ rawValue: CGFloat) -> CGFloat {
        min(max(rawValue.rounded(), minimumPointOffset), maximumPointOffset)
    }

    static func adjustedPointSize(basePointSize: CGFloat, pointOffset: CGFloat = shared.pointOffset) -> CGFloat {
        max(8, basePointSize + normalizedPointOffset(pointOffset))
    }

    static func displayText(for pointOffset: CGFloat) -> String {
        let normalized = normalizedPointOffset(pointOffset)
        if normalized == 0 {
            return SettingsL10n.text("标准")
        }
        return normalized > 0 ? "+\(Int(normalized))" : "\(Int(normalized))"
    }
}

nonisolated enum AppTypography {
    /// App 字号只由 App 内设置决定：语义字体和 UIFontMetrics 一律按系统默认档取值，不随系统文字大小变化。
    /// 保留传入的其他特征（如粗体文本），只固定字号档。
    static func fixedContentSizeTraits(_ traits: UITraitCollection? = nil) -> UITraitCollection {
        let fixed = UITraitCollection(preferredContentSizeCategory: .large)
        guard let traits else { return fixed }
        return UITraitCollection(traitsFrom: [traits, fixed])
    }

    static func preferredFont(forTextStyle style: UIFont.TextStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: fixedContentSizeTraits(traits))
    }

    /// 语义字体：保留系统默认档的字号和字重，再叠加 App 字号偏移。
    static func font(
        _ style: UIFont.TextStyle,
        compatibleWith traits: UITraitCollection? = nil,
        pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset
    ) -> UIFont {
        let base = preferredFont(forTextStyle: style, compatibleWith: traits)
        return base.withSize(AppTextSizeSettings.adjustedPointSize(basePointSize: base.pointSize, pointOffset: pointOffset))
    }

    static func monospacedDigitFont(
        basePointSize: CGFloat,
        weight: UIFont.Weight = .regular,
        pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset
    ) -> UIFont {
        UIFont.monospacedDigitSystemFont(
            ofSize: AppTextSizeSettings.adjustedPointSize(basePointSize: basePointSize, pointOffset: pointOffset),
            weight: weight
        )
    }

    static func font(
        basePointSize: CGFloat,
        weight: UIFont.Weight = .regular,
        pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset
    ) -> UIFont {
        UIFont.systemFont(
            ofSize: AppTextSizeSettings.adjustedPointSize(
                basePointSize: basePointSize,
                pointOffset: pointOffset
            ),
            weight: weight
        )
    }

    static func italicFont(basePointSize: CGFloat) -> UIFont {
        UIFont.italicSystemFont(ofSize: AppTextSizeSettings.adjustedPointSize(basePointSize: basePointSize))
    }

    static func monospacedFont(
        basePointSize: CGFloat,
        weight: UIFont.Weight = .regular,
        pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset
    ) -> UIFont {
        UIFont.monospacedSystemFont(
            ofSize: AppTextSizeSettings.adjustedPointSize(
                basePointSize: basePointSize,
                pointOffset: pointOffset
            ),
            weight: weight
        )
    }

    /// 按给定字号原样取系统字体，不再叠加 App 偏移。只用于两类：
    /// 字号已由 App 字号算出（如正文渲染、在已有字体上换字重），或刻意保持固定（如探针仪表盘）。
    static func font(exactPointSize: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.systemFont(ofSize: exactPointSize, weight: weight)
    }

    static func monospacedFont(exactPointSize: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: exactPointSize, weight: weight)
    }

    static func monospacedDigitFont(exactPointSize: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: exactPointSize, weight: weight)
    }

    static func listTitleFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 17, weight: .medium, pointOffset: pointOffset)
    }

    static func listMetadataFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 13, weight: .regular, pointOffset: pointOffset)
    }

    static func commentAuthorFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 17, weight: .semibold, pointOffset: pointOffset)
    }

    static func commentBodyFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 17, weight: .regular, pointOffset: pointOffset)
    }

    static func commentMetadataFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 15, weight: .regular, pointOffset: pointOffset)
    }

    static func commentBadgeFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 11, weight: .regular, pointOffset: pointOffset)
    }

    static func commentActionFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 12, weight: .regular, pointOffset: pointOffset)
    }

    static func signatureFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 11, weight: .regular, pointOffset: pointOffset)
    }

    static func detailTitleFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 22, weight: .regular, pointOffset: pointOffset)
    }

    static func detailMetadataFont(pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset) -> UIFont {
        font(basePointSize: 15, weight: .regular, pointOffset: pointOffset)
    }
}
