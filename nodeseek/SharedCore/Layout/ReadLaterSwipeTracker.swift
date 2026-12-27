//
//  ReadLaterSwipeTracker.swift
//  nodeseek
//

import CoreGraphics
import Foundation

/// 侧滑返回途中，判断手指是否有意拖进了角落的扇形区。
///
/// iOS 26 起在页面中间也能右滑返回，拇指自然划过就可能扫到右下角，
/// 所以要求手指从扇形区外进入、划过一段距离，并在里面停留片刻才算选中。
nonisolated struct ReadLaterSwipeTracker {
    /// 横向划过这段距离后才开始显示。
    static let revealTravel: CGFloat = 40
    static let minimumTravel: CGFloat = 120
    static let dwell: TimeInterval = 0.12
    /// 选中后手指轻微抖动不应立刻取消。
    static let releaseMargin: CGFloat = 16

    /// 扇形圆心，即屏幕下方靠返回方向一侧的角。
    let corner: CGPoint
    let radius: CGFloat
    /// 从左向右返回为 1，从右到左的语言为 -1。
    let direction: CGFloat
    let start: CGPoint

    private(set) var isRevealed = false
    private(set) var isArmed = false
    private var hasBeenOutside = false
    private var enteredAt: TimeInterval?

    init(corner: CGPoint, radius: CGFloat, direction: CGFloat, start: CGPoint) {
        self.corner = corner
        self.radius = radius
        self.direction = direction
        self.start = start
    }

    /// 手指已在扇形区内、但还没停够时间。手指静止时系统不再回调，需要由外部计时补一次更新。
    var isWaitingForDwell: Bool { enteredAt != nil && !isArmed }

    mutating func update(location: CGPoint, time: TimeInterval) {
        let travel = (location.x - start.x) * direction
        isRevealed = travel >= Self.revealTravel

        let distance = hypot(location.x - corner.x, location.y - corner.y)
        if distance > radius { hasBeenOutside = true }

        let reach = isArmed ? radius + Self.releaseMargin : radius
        guard hasBeenOutside, travel >= Self.minimumTravel, distance <= reach else {
            enteredAt = nil
            isArmed = false
            return
        }
        let entered = enteredAt ?? time
        enteredAt = entered
        if time - entered >= Self.dwell { isArmed = true }
    }
}
