import UIKit
import TabStripKit

extension TabStrip {
    static func navigationTitle(items: [Item]) -> TabStrip {
        let tabs = TabStrip(
            items: items,
            horizontalPadding: 0,
            itemSpacing: 22,
            normalFont: AppTypography.font(exactPointSize: 17),
            selectedFont: AppTypography.font(exactPointSize: 17, weight: .medium)
        )
        tabs.translatesAutoresizingMaskIntoConstraints = false
        tabs.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return tabs
    }
}
