import SwiftUI

extension Font {
    /// 跟随 App 字号。页面需在 App 字号变化后重新渲染，并传入最新偏移。
    static func app(
        basePointSize: CGFloat,
        weight: Font.Weight = .regular,
        pointOffset: CGFloat = AppTextSizeSettings.shared.pointOffset
    ) -> Font {
        .system(size: AppTextSizeSettings.adjustedPointSize(basePointSize: basePointSize, pointOffset: pointOffset), weight: weight)
    }

    /// 保持系统默认字号，用于图标、图表坐标等不跟随 App 字号的元素。
    static func fixed(_ style: Font.TextStyle) -> Font {
        .system(style)
    }

    static func fixed(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}
