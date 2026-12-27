//
//  ReadLaterSwipeCoordinator.swift
//  nodeseek
//

import UIKit

/// 在系统侧滑返回途中显示扇形区，并在确实返回后回调。
///
/// 只旁听系统手势的手指位置，返回动画和是否返回仍由系统决定。
/// 选中后又滑回帖子、手势被系统打断时，转场会以取消结束，不会触发回调。
@MainActor
final class ReadLaterSwipeCoordinator: NSObject {
    private struct Session {
        let zone: ReadLaterSwipeZoneView
        let commit: @MainActor () -> Void
        var tracker: ReadLaterSwipeTracker?
        /// 松手时是否选中；手指还没离开时为 nil。
        var releasedArmed: Bool?
    }

    private weak var navigationController: UINavigationController?
    private var gestures: [UIGestureRecognizer] = []
    private var session: Session?
    private var dwellTimer: Timer?
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    func attach(to navigationController: UINavigationController?) {
        guard let navigationController, gestures.isEmpty else { return }
        self.navigationController = navigationController
        gestures = [navigationController.interactivePopGestureRecognizer].compactMap { $0 }
        // iOS 26 起，边缘以外的内容区域由另一个手势负责返回。
        if #available(iOS 26.0, *), let content = navigationController.interactiveContentPopGestureRecognizer {
            gestures.append(content)
        }
        gestures.forEach { $0.addTarget(self, action: #selector(popGestureChanged)) }
    }

    func detach() {
        gestures.forEach { $0.removeTarget(self, action: #selector(popGestureChanged)) }
        gestures = []
    }

    /// 页面即将因侧滑离开时调用。`commit` 只在选中且真正返回后执行一次。
    func beginPop(
        with transition: UIViewControllerTransitionCoordinator,
        removesFromList: Bool,
        commit: @escaping @MainActor () -> Void
    ) {
        guard session == nil, let container = navigationController?.view else { return }
        let zone = ReadLaterSwipeZoneView(
            bounds: container.bounds,
            safeAreaInsets: container.safeAreaInsets,
            isRightToLeft: container.effectiveUserInterfaceLayoutDirection == .rightToLeft,
            removesFromList: removesFromList
        )
        container.addSubview(zone)
        session = Session(zone: zone, commit: commit)
        haptic.prepare()

        transition.notifyWhenInteractionChanges { [weak self] context in
            self?.fingerLifted(cancelled: context.isCancelled)
        }
        transition.animate(alongsideTransition: nil) { [weak self] context in
            self?.popFinished(cancelled: context.isCancelled)
        }
        if let active = gestures.first(where: { $0.state == .began || $0.state == .changed }) {
            track(active)
        }
    }

    @objc private func popGestureChanged(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        track(gesture)
    }

    private func track(_ gesture: UIGestureRecognizer) {
        guard let container = navigationController?.view,
              var current = session, current.releasedArmed == nil else { return }
        let location = gesture.location(in: container)
        var tracker = current.tracker ?? makeTracker(gesture: gesture, location: location, zone: current.zone, in: container)
        tracker.update(location: location, time: ProcessInfo.processInfo.systemUptime)
        current.tracker = tracker
        session = current

        current.zone.setRevealed(tracker.isRevealed)
        if tracker.isArmed != current.zone.isArmed {
            current.zone.setArmed(tracker.isArmed)
            if tracker.isArmed { haptic.impactOccurred() }
        }

        if tracker.isWaitingForDwell {
            guard dwellTimer == nil else { return }
            let timer = Timer(timeInterval: ReadLaterSwipeTracker.dwell, repeats: false) { [weak self, weak gesture] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.dwellTimer = nil
                    if let gesture { self.track(gesture) }
                }
            }
            // 拖动期间主线程处于 tracking 模式，默认模式的计时器不会触发。
            RunLoop.main.add(timer, forMode: .common)
            dwellTimer = timer
        } else {
            stopDwellTimer()
        }
    }

    private func makeTracker(
        gesture: UIGestureRecognizer,
        location: CGPoint,
        zone: ReadLaterSwipeZoneView,
        in container: UIView
    ) -> ReadLaterSwipeTracker {
        // 系统识别出手势时手指已经移动了一小段，用位移还原真正的起点。
        let translation = (gesture as? UIPanGestureRecognizer)?.translation(in: container) ?? .zero
        return ReadLaterSwipeTracker(
            corner: zone.corner,
            radius: zone.radius,
            direction: container.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1,
            start: CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        )
    }

    private func fingerLifted(cancelled: Bool) {
        guard var current = session, current.releasedArmed == nil else { return }
        stopDwellTimer()
        current.releasedArmed = !cancelled && current.tracker?.isArmed == true
        session = current
        current.zone.dismiss()
    }

    private func popFinished(cancelled: Bool) {
        fingerLifted(cancelled: cancelled)
        let finished = session
        session = nil
        if !cancelled, finished?.releasedArmed == true { finished?.commit() }
    }

    private func stopDwellTimer() {
        dwellTimer?.invalidate()
        dwellTimer = nil
    }
}
