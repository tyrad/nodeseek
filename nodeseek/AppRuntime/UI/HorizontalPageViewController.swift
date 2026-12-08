import UIKit

final class HorizontalPageViewController: UIPageViewController {
    var onSelectionChanged: ((Int) -> Void)?
    private(set) var selectedIndex: Int
    private(set) var isTransitioning = false

    private let pages: [UIViewController]
    private let backGestureEdge = UIView()

    init(pages: [UIViewController], initialIndex: Int) {
        precondition(pages.indices.contains(initialIndex))
        self.pages = pages
        selectedIndex = initialIndex
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 0])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        dataSource = self
        delegate = self
        pagingScrollView?.isDirectionalLockEnabled = true
        setViewControllers([pages[selectedIndex]], direction: .forward, animated: false)
    }

    func reserveBackGestureEdge() {
        guard backGestureEdge.superview == nil, let container = view.superview else { return }
        // 分页的横向滚动区域会抢走边缘返回。把屏幕边缘的触点留给导航控制器。
        backGestureEdge.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(backGestureEdge)
        NSLayoutConstraint.activate([
            backGestureEdge.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            backGestureEdge.topAnchor.constraint(equalTo: view.topAnchor),
            backGestureEdge.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backGestureEdge.widthAnchor.constraint(equalToConstant: 16)
        ])
    }

    func selectPage(at index: Int) {
        guard !isTransitioning, pages.indices.contains(index), index != selectedIndex else { return }
        loadViewIfNeeded()
        let direction: NavigationDirection = index > selectedIndex ? .forward : .reverse
        setViewControllers([pages[index]], direction: direction, animated: false)
        updateSelection(index)
    }

    private var pagingScrollView: UIScrollView? {
        view.subviews.first { $0 is UIScrollView } as? UIScrollView
    }

    private func adjacentPage(to page: UIViewController, step: Int) -> UIViewController? {
        guard let index = pages.firstIndex(where: { $0 === page }),
              pages.indices.contains(index + step) else { return nil }
        return pages[index + step]
    }

    private func updateSelection(_ index: Int) {
        guard index != selectedIndex else { return }
        selectedIndex = index
        onSelectionChanged?(index)
    }
}

extension HorizontalPageViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        adjacentPage(to: viewController, step: -1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        adjacentPage(to: viewController, step: 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        isTransitioning = true
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isTransitioning = false
        guard completed, let visiblePage = viewControllers?.first,
              let index = pages.firstIndex(where: { $0 === visiblePage }) else { return }
        updateSelection(index)
    }
}
