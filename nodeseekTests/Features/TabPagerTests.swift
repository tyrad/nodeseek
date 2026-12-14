import TabStripKit
import Testing
import UIKit

@MainActor
struct TabPagerTests {
    @Test func missingPagesAndRepeatedIDsUseOneValidControllerPerPage() throws {
        let a = UIViewController(), b = UIViewController()
        let pages = ["a": a, "b": b, "alias": a]
        let pager = TabPager<String> { pages[$0] }
        pager.setPages(["unknown", "a", "a", "alias", "b"], selected: "unknown")
        let system = try #require(pager.children.first as? UIPageViewController)
        let dataSource = try #require(system.dataSource)
        #expect(pager.selectedID == "a")
        #expect(system.viewControllers?.first === a)
        #expect(dataSource.pageViewController(system, viewControllerAfter: a) === b)
        pager.setPages([], selected: "a")
        #expect(pager.selectedID == nil && pager.visibleID == nil)
        pager.setPages(["b"], selected: "b")
        #expect(system.viewControllers?.first === b)
    }

    @Test func selectsAndReselectsOnlyValidIDs() {
        let pager = TabPager<Int> { _ in UIViewController() }
        var changes = [Int]()
        var repeats = [Int]()
        pager.onSelectionChanged = { changes.append($0) }
        pager.onReselect = { repeats.append($0) }
        pager.setPages([1, 2], selected: 1)
        pager.select(3)
        pager.select(2, animated: false)
        pager.select(2)
        #expect(changes == [2])
        #expect(repeats == [2])
        #expect(pager.visibleID == 2 && !pager.isTransitioning)
    }

    @Test(arguments: [true, false])
    func swipePublishesOnlyTheFinalSelection(completed: Bool) async throws {
        let pages = [UIViewController(), UIViewController()]
        let pager = TabPager<Int> { pages[$0] }
        pager.setPages([0, 1], selected: 0)
        var changes = [Int]()
        pager.onSelectionChanged = { changes.append($0) }
        let system = try #require(pager.children.first as? UIPageViewController)
        let delegate = try #require(system.delegate)
        delegate.pageViewController?(system, willTransitionTo: [pages[1]])
        #expect(changes.isEmpty)
        if completed {
            system.setViewControllers([pages[1]], direction: .forward, animated: false)
        }
        delegate.pageViewController?(system, didFinishAnimating: true, previousViewControllers: [pages[0]], transitionCompleted: completed)
        await waitForSettlement(pager)
        #expect(changes == (completed ? [1] : []))
        #expect(pager.visibleID == pager.selectedID)
    }

    @Test(arguments: [true, false])
    func reorderingDuringSwipeKeepsTheOldNeighborsUntilUIKitFinishes(completed: Bool) async throws {
        let pages = [UIViewController(), UIViewController(), UIViewController()]
        let pager = TabPager<Int> { pages[$0] }
        pager.setPages([0, 1, 2], selected: 0)
        let system = try #require(pager.children.first as? UIPageViewController)
        let delegate = try #require(system.delegate)
        let source = try #require(system.dataSource)
        delegate.pageViewController?(system, willTransitionTo: [pages[1]])
        pager.select(1)
        pager.setPages([2, 0], selected: 0)
        #expect(source.pageViewController(system, viewControllerAfter: pages[0]) === pages[1])
        if completed {
            system.setViewControllers([pages[1]], direction: .forward, animated: false)
        }
        delegate.pageViewController?(system, didFinishAnimating: true, previousViewControllers: [pages[0]], transitionCompleted: completed)
        // 回调结束前的最后一次点击仍要生效，已经删除的 ID 应被忽略。
        pager.select(2)
        pager.select(1)
        #expect(pager.selectedID == 2 && pager.isTransitioning)
        await waitForSettlement(pager)
        #expect(pager.visibleID == 2)
        #expect(system.viewControllers?.first === pages[2])
        #expect(source.pageViewController(system, viewControllerAfter: pages[2]) === pages[0])
    }

    @Test func previousSwipeCannotReleaseTheNextSwipeWhileATapIsPending() async throws {
        let pages = [UIViewController(), UIViewController(), UIViewController()]
        let pager = TabPager<Int> { pages[$0] }
        pager.setPages([0, 1, 2], selected: 0)
        let system = try #require(pager.children.first as? UIPageViewController)
        let delegate = try #require(system.delegate)
        delegate.pageViewController?(system, willTransitionTo: [pages[1]])
        system.setViewControllers([pages[1]], direction: .forward, animated: false)
        delegate.pageViewController?(system, didFinishAnimating: true, previousViewControllers: [pages[0]], transitionCompleted: true)

        // 第二次横滑在上一次收尾回调出队前开始。
        delegate.pageViewController?(system, willTransitionTo: [pages[2]])
        pager.select(2, animated: false)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(pager.isTransitioning)
        #expect(pager.visibleID == 1)
        pager.select(0, animated: false)
        #expect(pager.visibleID == 1 && pager.selectedID == 0)

        delegate.pageViewController?(system, didFinishAnimating: true, previousViewControllers: [pages[1]], transitionCompleted: false)
        await waitForSettlement(pager)
        #expect(pager.visibleID == 0 && pager.selectedID == 0)
        #expect(pager.pagingPanGestureRecognizer?.isEnabled == true)
    }

    @Test func removedPendingPageCannotOverrideFallback() async throws {
        let pages = [UIViewController(), UIViewController(), UIViewController()]
        let pager = TabPager<Int> { pages[$0] }
        pager.setPages([0, 1, 2], selected: 0)
        let system = try #require(pager.children.first as? UIPageViewController)
        let delegate = try #require(system.delegate)
        delegate.pageViewController?(system, willTransitionTo: [pages[1]])
        pager.select(2)
        pager.setPages([1, 0], selected: 2)
        delegate.pageViewController?(system, didFinishAnimating: true, previousViewControllers: [pages[0]], transitionCompleted: false)
        await waitForSettlement(pager)
        #expect(pager.selectedID == 1 && pager.visibleID == 1)
        #expect(pager.pagingPanGestureRecognizer?.isEnabled == true)
    }

    private func waitForSettlement(_ pager: TabPager<Int>) async {
        for _ in 0..<100 {
            if !pager.isTransitioning { return }
            await Task.yield()
        }
        #expect(!pager.isTransitioning)
    }
}
