import UIKit

/// 转场时仍使用原有的页面及顺序，避免在 UIKit 询问相邻页时混用两组数据。
@MainActor
final class TabPageSource<ID>: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    typealias Page = (id: ID, controller: UIViewController)
    var pages: [Page] = []
    var onSwipeBegan: (() -> Void)?
    var onSwipeEnded: (() -> Void)?

    func index(of controller: UIViewController?) -> Int? {
        pages.firstIndex { $0.controller === controller }
    }

    private func adjacent(to page: UIViewController, step: Int) -> UIViewController? {
        guard let index = index(of: page), pages.indices.contains(index + step) else { return nil }
        return pages[index + step].controller
    }

    func pageViewController(
        _ pager: UIPageViewController, viewControllerBefore page: UIViewController
    ) -> UIViewController? {
        adjacent(to: page, step: -1)
    }

    func pageViewController(
        _ pager: UIPageViewController, viewControllerAfter page: UIViewController
    ) -> UIViewController? {
        adjacent(to: page, step: 1)
    }

    func pageViewController(
        _ pager: UIPageViewController, willTransitionTo pending: [UIViewController]
    ) {
        onSwipeBegan?()
    }

    func pageViewController(
        _ pager: UIPageViewController, didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController], transitionCompleted completed: Bool
    ) {
        // 手势取消也要继续处理期间收到的点击。
        onSwipeEnded?()
    }
}
