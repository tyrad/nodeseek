import UIKit

/// 字号只跟随 App 内设置：整个 App 按系统默认字号档解析文字，
/// 导航栏、弹窗、分组标题、SwiftUI 等系统部分也不随系统文字大小变化，iOS 15 起表现一致。
/// 窗口的字号上下限对窗口自身无效，iOS 17 的 traitOverrides 不覆盖 iOS 15/16，所以在这里统一固定。
final class NodeSeekApplication: UIApplication {
    override var preferredContentSizeCategory: UIContentSizeCategory { .large }
}

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    NSStringFromClass(NodeSeekApplication.self),
    NSStringFromClass(AppDelegate.self)
)
