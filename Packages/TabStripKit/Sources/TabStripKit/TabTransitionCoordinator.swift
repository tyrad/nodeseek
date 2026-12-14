import Dispatch

/// 转场与 UIKit 的完成回调都结束后才放行下一次请求。等待时只保留最后一次选择。
@MainActor
final class TabTransitionCoordinator<ID> {
    typealias Request = (id: ID, animated: Bool)
    private enum Phase { case idle, animating, swiping, finishingSwipe, finishingAnimation }
    private var phase = Phase.idle
    private var swipeGeneration = 0
    private var pending: Request?
    var isTransitioning: Bool { phase != .idle }

    func deferSelectionIfTransitioning(to id: ID, animated: Bool) -> Bool {
        guard isTransitioning else { return false }
        pending = (id, animated)
        return true
    }

    func beginPageAnimation() {
        phase = .animating
    }

    func beginSwipeToPreventOverlappingTransitions() {
        guard phase == .idle || phase == .finishingSwipe else { return }
        swipeGeneration += 1
        phase = .swiping
    }

    func resolveLatestSelectionAfterTransition(
        swipe: Bool, resume: @escaping @MainActor (Request?) -> Void
    ) {
        guard phase == (swipe ? .swiping : .animating) else { return }
        phase = swipe ? .finishingSwipe : .finishingAnimation
        let generation = swipeGeneration
        DispatchQueue.main.async { [weak self] in
            // 连续横滑时，由最后一次手势收尾并取走待处理的点击。
            guard let self, swipeGeneration == generation else { return }
            let latest = pending
            pending = nil
            phase = .idle
            resume(latest)
        }
    }
}
