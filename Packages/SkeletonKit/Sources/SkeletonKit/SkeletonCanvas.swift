import CoreGraphics

/// 当前视图或当前行的绘制区域。坐标单位为点，x 从阅读方向的起始边算起。
public struct SkeletonCanvas {
    public let width: CGFloat
    public let height: CGFloat

    let path = CGMutablePath()
    private let rightToLeft: Bool

    init(size: CGSize, rightToLeft: Bool) {
        self.rightToLeft = rightToLeft
        width = size.width
        height = size.height
    }

    public func bar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        rect(x: x, y: y, width: width, height: height, cornerRadius: 4)
    }

    public func circle(x: CGFloat, y: CGFloat, diameter: CGFloat) {
        rect(x: x, y: y, width: diameter, height: diameter, cornerRadius: diameter / 2)
    }

    public func rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, cornerRadius: CGFloat = 0) {
        // 窄屏下，按剩余空间计算的文字条宽度可能小于零。
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              width > 0, height > 0, cornerRadius.isFinite else { return }
        let radius = max(0, min(cornerRadius, width / 2, height / 2))
        let origin = rightToLeft ? self.width - x - width : x
        let frame = CGRect(x: origin, y: y, width: width, height: height)
        path.addRoundedRect(in: frame, cornerWidth: radius, cornerHeight: radius)
    }
}
