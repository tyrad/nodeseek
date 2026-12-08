import UIKit

extension UIButton.Configuration {
    /// 按钮标题改用给定字体。字体在每次刷新按钮外观时重新取值，App 字号变化后随按钮刷新生效。
    mutating func setTitleFont(_ font: @escaping @autoclosure () -> UIFont) {
        titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = font()
            return outgoing
        }
    }
}
