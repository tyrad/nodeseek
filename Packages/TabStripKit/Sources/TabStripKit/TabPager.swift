import UIKit

/// 横向分页。调用方提供稳定 ID 和页面实例，标题栏可以独立选用。
@MainActor
public final class TabPager<ID: Hashable>: UIViewController {
    public private(set) var selectedID: ID?
    public var visibleID: ID? {
        source.index(of: pager.viewControllers?.first).map { source.pages[$0].id }
    }
    public var isTransitioning: Bool { transitions.isTransitioning }
    public private(set) weak var pagingPanGestureRecognizer: UIPanGestureRecognizer?

    /// 点击时立即通知目标，横滑结束后按实际可见页同步。初始化和重排由调用方指定选中项。
    public var onSelectionChanged: ((ID) -> Void)?
    public var onReselect: ((ID) -> Void)?

    private typealias Page = TabPageSource<ID>.Page
    private let provider: (ID) -> UIViewController?
    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
    private let source = TabPageSource<ID>()
    private let transitions = TabTransitionCoordinator<ID>()
    private var pageAnimation: TabPageAnimation?
    private var pendingPages: [Page]?

    public init(provider: @escaping (ID) -> UIViewController?) {
        self.provider = provider
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.delegate = source
        source.onSwipeBegan = { [weak self] in
            self?.transitions.beginSwipeToPreventOverlappingTransitions()
        }
        source.onSwipeEnded = { [weak self] in
            self?.finishTransitionWithoutOverlappingPageChanges(swipe: true)
        }
        let scroll = pager.view.subviews.compactMap { $0 as? UIScrollView }.first
        scroll?.isDirectionalLockEnabled = true
        scroll?.showsHorizontalScrollIndicator = false
        pagingPanGestureRecognizer = scroll?.panGestureRecognizer
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pageAnimation?.interrupt()
    }

    /// 同一 ID 或同一控制器只保留首个有效项。目标不可用时回退到第一项。
    public func setPages(_ ids: [ID], selected: ID) {
        loadViewIfNeeded()
        var seen = Set<ID>()
        var controllers = Set<ObjectIdentifier>()
        let pages: [Page] = ids.compactMap { id in
            guard seen.insert(id).inserted, let page = provider(id),
                  controllers.insert(ObjectIdentifier(page)).inserted else { return nil }
            return (id, page)
        }
        selectedID = pages.first { $0.id == selected }?.id ?? pages.first?.id
        if isTransitioning {
            pendingPages = pages
        } else {
            replacePages(pages)
        }
    }

    public func select(_ id: ID, animated: Bool = true) {
        guard (pendingPages ?? source.pages).contains(where: { $0.id == id }) else { return }
        if !isTransitioning, id == visibleID {
            onReselect?(id)
            return
        }
        let animate = animated && !UIAccessibility.isReduceMotionEnabled
        if !transitions.deferSelectionIfTransitioning(to: id, animated: animate) {
            showPage(id, animated: animate)
        }
        updateSelection(id)
    }

    private func replacePages(_ pages: [Page]) {
        // 即使当前 ID 没变，重排后也要清除 UIKit 缓存的相邻页。
        pager.dataSource = nil
        source.pages = pages
        let target = pages.first { $0.id == selectedID }?.controller
        pager.setViewControllers([target ?? UIViewController()], direction: .forward, animated: false)
        if pages.count > 1 { pager.dataSource = source }
    }

    private func showPage(_ id: ID, animated: Bool) {
        let current = source.index(of: pager.viewControllers?.first)
        guard let next = source.pages.firstIndex(where: { $0.id == id }), next != current else { return }
        let direction: UIPageViewController.NavigationDirection = next > (current ?? 0) ? .forward : .reverse
        let target = source.pages[next].controller
        guard #available(iOS 17.4, *), animated,
              let scroll = pagingPanGestureRecognizer?.view as? UIScrollView, scroll.window != nil else {
            pager.setViewControllers([target], direction: direction, animated: false)
            return
        }
        transitions.beginPageAnimation()
        scroll.panGestureRecognizer.isEnabled = false
        let animation = TabPageAnimation(scroll: scroll) { [weak self] interrupted in
            self?.pageAnimation = nil
            self?.finishTransitionWithoutOverlappingPageChanges(swipe: false, interrupted: interrupted)
        }
        pageAnimation = animation
        pager.setViewControllers([target], direction: direction, animated: true) { [weak animation] finished in
            animation?.pageDidFinish(finished)
        }
    }

    private func finishTransitionWithoutOverlappingPageChanges(swipe: Bool, interrupted: Bool = false) {
        transitions.resolveLatestSelectionAfterTransition(swipe: swipe) { [weak self] request in
            guard let self else { return }
            pagingPanGestureRecognizer?.isEnabled = true
            if let pages = pendingPages {
                pendingPages = nil
                // selectedID 也包括重排之后、转场结束之前的新点击。
                replacePages(pages)
            } else if interrupted {
                // 中断时按最后一次点击重新对齐页面，避免在半途位置再发起动画。
                replacePages(source.pages)
            } else if let request {
                showPage(request.id, animated: request.animated)
            } else if let visibleID {
                updateSelection(visibleID)
            }
        }
    }

    private func updateSelection(_ id: ID) {
        guard id != selectedID else { return }
        selectedID = id
        onSelectionChanged?(id)
    }
}
