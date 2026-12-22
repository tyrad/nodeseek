//
//  PostPageContainerViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit
import TabStripKit

protocol PostPageContainerViewControllerDelegate: AnyObject {
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didSelectPost post: PostSummary, category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didChangeSortMode sortMode: PostListSortMode, category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didScrollTo category: PostListCategoryItem)
    func postPageContainerViewController(_ viewController: PostPageContainerViewController, didLoadFirstPageFor category: PostListCategoryItem)
    func postPageContainerViewControllerDidRequestLeadingSideMenu(_ viewController: PostPageContainerViewController)
}

final class PostPageContainerViewController: UIViewController {

    weak var eventDelegate: PostPageContainerViewControllerDelegate?
    var onListAppear: ((UIScrollView) -> Void)?
    /// 当前分类列表的纵向滚动，用于首页悬浮按钮跟随滚动显隐。
    var onListScroll: ((UIScrollView) -> Void)?
    var onListEndDragging: ((CGFloat) -> Void)?

    private(set) var categories: [PostListCategoryItem] = []
    private(set) var hostViewControllers: [PostListCategoryItem: PostListHostViewController] = [:]
    private(set) lazy var pager = TabPager<PostListCategoryItem> { [weak self] in self?.hostViewControllers[$0] }
    var currentCategory: PostListCategoryItem? { pager.visibleID }
    var maximumLeadingBoundaryPullDistance: CGFloat = 0
    private let visitedStore: VisitedPostStoreProtocol
    private let sortPreferenceStore: PostListSortPreferenceStoring

    init(
        visitedStore: VisitedPostStoreProtocol,
        sortPreferenceStore: PostListSortPreferenceStoring = PostListSortPreferenceStore.shared
    ) {
        self.visitedStore = visitedStore
        self.sortPreferenceStore = sortPreferenceStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        installLeadingBoundaryPanListener()
        pager.onSelectionChanged = { [weak self] category in
            guard let self else { return }
            eventDelegate?.postPageContainerViewController(self, didScrollTo: category)
        }
    }

    func configure(categories: [PostListCategoryItem], selected: PostListCategoryItem) {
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
                host.onListAppear = { [weak self, weak host] list in
                    guard let self, currentCategory == category, hostViewControllers[category] === host else { return }
                    onListAppear?(list)
                }
                host.onListScroll = { [weak self, weak host] scrollView in
                    // 其他分类加载数据或回顶时也会滚动，不能影响当前页的发帖按钮和底部栏
                    guard let self, currentCategory == category, hostViewControllers[category] === host else { return }
                    onListScroll?(scrollView)
                }
                host.onEndDragging = { [weak self, weak host] velocity in
                    guard let self, currentCategory == category, hostViewControllers[category] === host else { return }
                    onListEndDragging?(velocity)
                }
            }
        }
        hostViewControllers = newHosts
        pager.setPages(categories, selected: selected)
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
