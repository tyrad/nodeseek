//
//  PostListViewController+ViewProtocol.swift
//  nodeseek
//

import UIKit

extension PostListViewController: PostListViewProtocol {
    func showError(message: String) {
        let alert = UIAlertController(title: AppL10n.text("错误"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: AppL10n.text("确定"), style: .default))
        present(alert, animated: true)
    }

    #if DEBUG
    func openDetailTestURLFromPasteboard() {
        guard NodeSeekDebugConfig.enablePostDetailTestEntry else { return }
        presenter.didSubmitDetailTestURL(detailTestURLProvider())
    }
    #endif

    func renderNotificationUnreadBadge(isVisible: Bool) {
        applyNotificationUnreadBadge(isVisible: isVisible)
    }

    func renderSortMode(_ sortMode: PostListSortMode) {
        currentSortMode = sortMode
        sortToggleButton.apply(sortMode: sortMode, expanded: isSortToggleExpanded)
        let maxExpandedWidth = view.bounds.width > 0
            ? max(PostListSortToggleButton.collapsedWidth, view.bounds.width - 32)
            : nil
        sortToggleWidthConstraint?.constant = isSortToggleExpanded
            ? sortToggleButton.expandedWidth(for: sortMode.accessibilityTitle, maxWidth: maxExpandedWidth)
            : PostListSortToggleButton.collapsedWidth
        sortToggleHeightConstraint?.constant = isSortToggleExpanded
            ? sortToggleButton.expandedHeight
            : PostListSortToggleButton.collapsedWidth
    }

    func reloadSelectedCategory() {
        pageContainerViewController.reloadFirstPage(for: selectedCategory)
    }
}
