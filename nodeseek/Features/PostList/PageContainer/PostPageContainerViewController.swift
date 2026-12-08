//
//  PostPageContainerViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit

protocol PostPageContainerViewControllerDelegate: AnyObject {
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didSelectPost post: PostSummary, category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didChangeSortMode sortMode: PostListSortMode, category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didScrollTo category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didLoadFirstPageFor category: PostListCategoryItem)
    func postPageContainerViewControllerDidRequestLeadingSideMenu(_ viewController: PostPageContainerViewController)
}

final class PostPageContainerViewController: UIPageViewController {

    weak var eventDelegate: PostPageContainerViewControllerDelegate?
    /// 当前分类列表的纵向滚动，用于首页悬浮按钮跟随滚动显隐。
    var onListScroll: ((UIScrollView) -> Void)?

    var categories: [PostListCategoryItem] = []
    var hostViewControllers: [PostListCategoryItem: PostListHostViewController] = [:]
    private(set) var currentCategory: PostListCategoryItem?
    private(set) var isTransitioning = false
    private var pendingSelection: (category: PostListCategoryItem, animated: Bool)?
    weak var pagingScrollView: UIScrollView?
    var maximumLeadingBoundaryPullDistance: CGFloat = 0
    private let visitedStore: VisitedPostStoreProtocol
    private let sortPreferenceStore: PostListSortPreferenceStoring

    init(
        visitedStore: VisitedPostStoreProtocol,
        sortPreferenceStore: PostListSortPreferenceStoring = PostListSortPreferenceStore.shared
    ) {
        self.visitedStore = visitedStore
        self.sortPreferenceStore = sortPreferenceStore
        super.init(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 0]
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupPaging()
        showCurrentOrFirstPage()
    }

    func configure(categories: [PostListCategoryItem]) {
        guard self.categories != categories else { return }
        self.categories = categories

        var newHosts: [PostListCategoryItem: PostListHostViewController] = [:]
        for category in categories {
            if let existing = hostViewControllers[category] {
                newHosts[category] = existing
            } else {
                let host = PostListHostRouter.createModule(
                    category: category,
                    visitedStore: visitedStore,
                    delegate: self
                )
                newHosts[category] = host
            }
        }
        for host in newHosts.values {
            host.onListScroll = { [weak self] scrollView in
                self?.onListScroll?(scrollView)
            }
        }
        hostViewControllers = newHosts

        if let current = currentCategory, !categories.contains(current) {
            currentCategory = nil
        }
        showCurrentOrFirstPage()
    }

    /// 所有分类共用全局排序；分类页面可能还没出现、尚未同步，所以按钮状态直接取全局偏好。
    func sortMode(for category: PostListCategoryItem) -> PostListSortMode {
        sortPreferenceStore.sortMode
    }

    @discardableResult
    func toggleSortMode(for category: PostListCategoryItem) -> PostListSortMode {
        guard let host = hostViewControllers[category] else { return .replyTime }
        return host.toggleSortMode()
    }

    func reloadFirstPage(for category: PostListCategoryItem) {
        hostViewControllers[category]?.reloadFirstPage()
    }

    func scrollToTop(for category: PostListCategoryItem, animated: Bool) {
        hostViewControllers[category]?.scrollToTop(animated: animated)
    }

    func refreshFromTabReselect(for category: PostListCategoryItem) {
        hostViewControllers[category]?.refreshFromTabReselect()
    }

    func refreshVisibleAppearanceForCurrentTraits() {
        hostViewControllers.values.forEach { $0.refreshVisibleAppearanceForCurrentTraits() }
    }

    private func setupPaging() {
        dataSource = self
        delegate = self

        if let pagingScrollView = view.subviews.compactMap({ $0 as? UIScrollView }).first {
            pagingScrollView.isDirectionalLockEnabled = true
            pagingScrollView.showsHorizontalScrollIndicator = false
            installLeadingBoundaryPanListener(on: pagingScrollView)
        }
    }

    private func showCurrentOrFirstPage() {
        guard let category = currentCategory ?? categories.first else { return }
        setCurrentCategory(category, animated: false)
    }

    func setCurrentCategory(_ category: PostListCategoryItem, animated: Bool) {
        guard let targetVC = hostViewControllers[category] else { return }
        loadViewIfNeeded()
        if isTransitioning {
            pendingSelection = (category, animated)
            return
        }
        guard viewControllers?.first !== targetVC else { return }

        let direction: UIPageViewController.NavigationDirection = {
            guard let current = currentCategory,
                  let fromIndex = categories.firstIndex(of: current),
                  let toIndex = categories.firstIndex(of: category) else {
                return .forward
            }
            return toIndex >= fromIndex ? .forward : .reverse
        }()

        if animated {
            isTransitioning = true
            pagingScrollView?.panGestureRecognizer.isEnabled = false
            setViewControllers([targetVC], direction: direction, animated: true) { [weak self] _ in
                self?.finishTransition()
            }
        } else {
            currentCategory = category
            setViewControllers([targetVC], direction: direction, animated: false)
        }
    }

    private func finishTransition() {
        currentCategory = (viewControllers?.first as? PostListHostViewController)?.category
        if pendingSelection != nil {
            // 等 UIKit 退出本次转场的回调后，再提交最后一次选择。
            pagingScrollView?.panGestureRecognizer.isEnabled = false
            DispatchQueue.main.async { [weak self] in
                self?.applyPendingSelection()
            }
        } else {
            applyPendingSelection()
        }
    }

    private func applyPendingSelection() {
        isTransitioning = false
        pagingScrollView?.panGestureRecognizer.isEnabled = true
        if let selection = pendingSelection {
            pendingSelection = nil
            if let target = hostViewControllers[selection.category], viewControllers?.first !== target {
                setCurrentCategory(selection.category, animated: selection.animated)
                return
            }
        }
        if let currentCategory, hostViewControllers[currentCategory] != nil {
            eventDelegate?.postPageContainerViewController(self, didScrollTo: currentCategory)
        }
    }
}

extension PostPageContainerViewController: UIPageViewControllerDelegate {
    func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        isTransitioning = true
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        // 横滑取消时也需要按实际显示的页面处理待切换分类。
        finishTransition()
    }
}

extension PostPageContainerViewController: PostListHostPresenterDelegate {
    func postListHostDidSelectPost(_ post: PostSummary, category: PostListCategoryItem) {
        eventDelegate?.postPageContainerViewController(self, didSelectPost: post, category: category)
    }

    func postListHostDidChangeSortMode(_ sortMode: PostListSortMode, category: PostListCategoryItem) {
        eventDelegate?.postPageContainerViewController(self, didChangeSortMode: sortMode, category: category)
    }

    func postListHostDidLoadFirstPage(category: PostListCategoryItem) {
        eventDelegate?.postPageContainerViewController(self, didLoadFirstPageFor: category)
    }
}
