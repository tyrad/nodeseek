import UIKit
import TabStripKit

extension PostListViewController {
    static func makeCategoryTabStrip() -> TabStrip {
        let style = PostListTopBarStyle.Tab.self
        let strip = TabStrip(
            items: [], horizontalPadding: 0,
            normalFont: AppTypography.font(exactPointSize: style.pointSize, weight: style.normalWeight),
            selectedFont: AppTypography.font(exactPointSize: style.pointSize, weight: style.selectedWeight)
        )
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.accessibilityIdentifier = "post-list-tab-scroll-view"
        return strip
    }

    static func makeCategoryEditButton() -> UIButton {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        let image = UIImage(systemName: "gearshape", withConfiguration: symbolConfig)
            ?? UIImage(systemName: "square.and.pencil", withConfiguration: symbolConfig)
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.image = image?.withRenderingMode(.alwaysTemplate)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.background.backgroundColor = .clear
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.tintColor = .label
        button.backgroundColor = .clear
        button.layer.cornerRadius = 0
        button.layer.borderWidth = 0
        button.accessibilityIdentifier = "post-list-category-edit-button"
        button.accessibilityLabel = AppL10n.text("编辑首页分类")
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    func bindCategoryTabs() {
        categoryEditButton.addTarget(self, action: #selector(categoryEditButtonTapped), for: .touchUpInside)
        tabStrip.onTap = { [weak self] id in
            guard let self, let category = categories.first(where: { $0.rawValue == id }) else { return }
            let changed = category != selectedCategory
            pageContainerViewController.pager.select(category)
            if changed { resetFloatingControls() }
        }
        pageContainerViewController.pager.onReselect = { [weak self] _ in
            self?.reselectCurrentCategory()
        }
    }

    func renderCategories(_ categories: [PostListCategoryItem], selected: PostListCategoryItem) {
        let categoriesChanged = categories != self.categories
        if categoriesChanged {
            self.categories = categories
            rebuildCategoryButtons(selected: selected)
            pageContainerViewController.configure(categories: categories, selected: selected)
        }
        selectedCategory = selected
        applySelectedCategory(selected)
    }

    @objc private func categoryEditButtonTapped() {
        presenter.didTapCategoryPreferences()
    }

    private func reselectCurrentCategory() {
        categoryReselectFeedbackGenerator.impactOccurred()
        pageContainerViewController.scrollToTop(for: selectedCategory, animated: false)
        resetFloatingControls()
        presenter.didReselectCategory(selectedCategory)
    }

    private func rebuildCategoryButtons(selected: PostListCategoryItem) {
        let items = categories.map {
            TabStrip.Item(id: $0.rawValue, title: $0.title, accessibilityIdentifier: "home-tab-\($0.rawValue)")
        }
        tabStrip.setItems(items, selectedID: selected.rawValue, trailingAccessory: categoryEditButton)
    }

    func applySelectedCategory(_ selected: PostListCategoryItem) {
        tabStrip.select(id: selected.rawValue)
        renderSortMode(pageContainerViewController.sortMode(for: selected))
    }

    func syncSelectedCategoryFromPageContainerIfNeeded(_ category: PostListCategoryItem) {
        guard category != selectedCategory else { return }
        selectedCategory = category
        applySelectedCategory(category)
        // 左右滑动换分类时，底部栏和发帖按钮保持原来的收放状态
        resetScrollDirection()
        presenter.didSelectCategory(category)
    }
}
