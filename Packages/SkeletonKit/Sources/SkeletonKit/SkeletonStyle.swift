import UIKit

public struct SkeletonStyle {
    public let color: UIColor
    public let minimumOpacity: Float
    public let duration: TimeInterval

    /// duration 是单程时长，设为 0 时只绘制静态占位。
    public init(color: UIColor = .systemGray5, minimumOpacity: Float = 0.45, duration: TimeInterval = 0.8) {
        self.color = color
        self.minimumOpacity = min(1, max(0, minimumOpacity))
        self.duration = duration.isFinite ? max(0, duration) : 0
    }
}
