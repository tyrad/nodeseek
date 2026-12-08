//
//  PostPageContainerViewController+Paging.swift
//  nodeseek
//

import UIKit

extension PostPageContainerViewController: UIPageViewControllerDataSource {
    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let host = viewController as? PostListHostViewController,
              let index = categories.firstIndex(of: host.category),
              index > 0 else {
            return nil
        }
        return hostViewControllers[categories[index - 1]]
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let host = viewController as? PostListHostViewController,
              let index = categories.firstIndex(of: host.category),
              index < categories.count - 1 else {
            return nil
        }
        return hostViewControllers[categories[index + 1]]
    }
}
