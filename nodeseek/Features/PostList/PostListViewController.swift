//
//  PostListViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit
import TabStripKit

enum PostListTopBarStyle {
    enum Menu {
        static let symbolPointSize: CGFloat = 16
        static let symbolWeight = UIImage.SymbolWeight.regular
    }

    enum Tab {
        static let pointSize: CGFloat = 17
        static let selectedWeight = UIFont.Weight.medium
        static let normalWeight = UIFont.Weight.regular
    }
}

class PostListViewController: UIViewController {
    private enum TopBarLayout {
        static let topOffset: CGFloat = -4
        static let contentSpacing: CGFloat = 2
        static let controlSize: CGFloat = 40
        static let searchFadeWidth: CGFloat = 40
    }

    private enum FloatingControlLayout {
        static let sortToggleBottomInset: CGFloat = 80
        static let composeButtonTrailing: CGFloat = 20
        static let composeButtonBottom: CGFloat = 16
        /// 滚动超过这个距离才切换发帖按钮显隐，避免手指轻微抖动时闪烁。
        static let composeToggleScrollDelta: CGFloat = 6
        /// 同一次拖动中累计超过这个距离才切换，过滤手指抖动和松手时的回带。
        static let composeToggleDragDistance: CGFloat = 12
        /// 松手速度（点/毫秒）超过这个值才算甩动。
        static let flickVelocity: CGFloat = 0.2
    }

    // MARK: - Properties
    let presenter: PostListPresenterProtocol
    let layout: AppNavigationLayout
    private let searchEntrySettings: PostListSearchEntrySettings
    private let sortPreferenceStore: PostListSortPreferenceStoring
    let detailTestURLProvider: () -> String
    let autoCheckInRunner: @MainActor (UIViewController?, AutoCheckInTrigger) async -> Void
    private var isHomeVisible = false
    private var hasLoadedHomeContent = false
    private var hasAppeared = false
    var categories: [PostListCategoryItem] = []
    var selectedCategory: PostListCategoryItem = .all
    var currentSortMode: PostListSortMode = .replyTime
    var sortToggleWidthConstraint: NSLayoutConstraint?
    var sortToggleHeightConstraint: NSLayoutConstraint?
    private var sortToggleCollapseWorkItem: DispatchWorkItem?
    private var searchEntryObserver: NSObjectProtocol?
    private var notificationReadStateObserver: NSObjectProtocol?
    private var remoteNotificationObserver: NSObjectProtocol?
    private var notificationUnreadCountObserver: NSObjectProtocol?
    private var appForegroundObserver: NSObjectProtocol?
    private var tabScrollTrailingToSafeAreaConstraint: NSLayoutConstraint?
    private var tabScrollTrailingToSearchButtonConstraint: NSLayoutConstraint?
    var isSortToggleExpanded = false
    private var composeLoginCheckTask: Task<Void, Never>?
    private var isComposeButtonHidden = false
    /// iPhone Duo 外屏等竖排栏场景下，发帖入口改放进系统侧栏。
    private var usesVerticalBar: Bool {
        guard #available(iOS 27.1, *) else { return false }
        return traitCollection.verticalBarEdge != .unspecified
    }
    /// 本次拖动中上一次切换发帖按钮时的手指位置。
    private var composeDragAnchorY: CGFloat?
    /// 用户正在往回滑（含松手后的惯性）。
    private var isListScrollingBack = false
    let sideMenuViewController: PostListSideMenuViewController
    let menuButtonFeedbackGenerator = UIImpactFeedbackGenerator(style: .light)
    let categoryReselectFeedbackGenerator = UIImpactFeedbackGenerator(style: .light)
    
    var hasCompactTopButton: Bool {
        compactTopButton.superview != nil
    }
    
    // MARK: - UI Components
    let pageContainerViewController: PostPageContainerViewController
    private let compactTopButton: UIButton = {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        let image = UIImage(systemName: "list.bullet", withConfiguration: symbolConfig)
            ?? UIImage(systemName: "line.3.horizontal", withConfiguration: symbolConfig)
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
        button.accessibilityIdentifier = "post-list-menu-button"
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let compactTopButtonUnreadBadgeView: UIView = {
        let view = UIView()
        view.backgroundColor = .systemRed
        view.layer.cornerRadius = 4
        view.isHidden = true
        view.accessibilityIdentifier = "post-list-menu-button-unread-badge"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let categoryEditButton = PostListViewController.makeCategoryEditButton()

    private let topSearchGradientView: PostListTopSearchGradientView = {
        let view = PostListTopSearchGradientView()
        view.accessibilityIdentifier = "post-list-top-search-gradient"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let topSearchButton: UIButton = {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.image = UIImage(systemName: "magnifyingglass", withConfiguration: symbolConfig)?
            .withRenderingMode(.alwaysTemplate)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.background.backgroundColor = .clear
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.tintColor = .label
        button.backgroundColor = .clear
        button.accessibilityIdentifier = "post-list-top-search-button"
        button.accessibilityLabel = AppL10n.text("搜索")
        button.isHidden = true
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let sortToggleAnchorView: UIView = {
        let view = UIView()
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let floatingSortToggleContainer: FloatingControlContainerView

    let sortToggleButton = PostListSortToggleButton()

    /// 多 Tab 模式首页右下角的悬浮发帖按钮。
    private let composeButton = PostListComposeButton()
    
    let tabStrip = PostListViewController.makeCategoryTabStrip()

    // MARK: - Initialization
    init(
        presenter: PostListPresenterProtocol,
        layout: AppNavigationLayout = .reading,
        visitedStore: VisitedPostStoreProtocol = EmptyVisitedPostStore(),
        floatingPositionStore: FloatingControlPositionStoring = UserDefaultsFloatingControlPositionStore(),
        searchEntrySettings: PostListSearchEntrySettings = .shared,
        sortPreferenceStore: PostListSortPreferenceStoring = PostListSortPreferenceStore.shared,
        autoCheckInRunner: @escaping @MainActor (UIViewController?, AutoCheckInTrigger) async -> Void = { presentationContext, trigger in
            await AutoCheckInModule.runIfNeeded(
                presentationContext: presentationContext,
                trigger: trigger
            )
        },
        detailTestURLProvider: @escaping () -> String = {
            #if DEBUG
            if let url = ProcessInfo.processInfo.environment["NODESEEK_E2E_DETAIL_URL"] { return url }
            #endif
            return UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
        }
    ) {
        self.presenter = presenter
        self.layout = layout
        self.searchEntrySettings = searchEntrySettings
        self.sortPreferenceStore = sortPreferenceStore
        self.detailTestURLProvider = detailTestURLProvider
        self.autoCheckInRunner = autoCheckInRunner
        self.sideMenuViewController = PostListSideMenuViewController()
        self.pageContainerViewController = PostPageContainerViewController(
            visitedStore: visitedStore,
            sortPreferenceStore: sortPreferenceStore
        )
        self.floatingSortToggleContainer = FloatingControlContainerView(
            accessibilityIdentifier: "post-list-floating-sort-toggle",
            positionStorageKey: FloatingControlPositionKeys.postListSortToggle,
            positionStore: floatingPositionStore
        )
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let searchEntryObserver {
            NotificationCenter.default.removeObserver(searchEntryObserver)
        }
        if let notificationReadStateObserver {
            NotificationCenter.default.removeObserver(notificationReadStateObserver)
        }
        if let remoteNotificationObserver {
            NotificationCenter.default.removeObserver(remoteNotificationObserver)
        }
        if let notificationUnreadCountObserver {
            NotificationCenter.default.removeObserver(notificationUnreadCountObserver)
        }
        if let appForegroundObserver {
            NotificationCenter.default.removeObserver(appForegroundObserver)
        }
    }
    
    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        presenter.viewDidLoad()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(!showsComposeInNavigationBar, animated: animated)
        refreshAppearanceForCurrentTraits()
        applySearchEntryVisibility(animated: false)
        applySortToggleVisibility()
        presenter.viewWillAppear()
        if hasAppeared {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await autoCheckInRunner(self, .postListAppear)
            }
        }
        hasAppeared = true
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isHomeVisible = true
        showHomeSortHintIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isHomeVisible = false
        composeLoginCheckTask?.cancel()
        composeLoginCheckTask = nil
        if isSortToggleExpanded || sortToggleCollapseWorkItem != nil {
            setSortToggleExpanded(false, animated: false)
        }
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        floatingSortToggleContainer.updateFloatingEdgeInsets(
            in: view,
            topBoundary: pageContainerViewController.view.frame.minY,
            horizontalAnchorView: sortToggleAnchorView
        )
        floatingSortToggleContainer.syncFrame(with: sortToggleAnchorView)
    }

    // MARK: - Setup UI
    private func setupUI() {
        navigationItem.title = nil
        navigationItem.leftBarButtonItem = nil
        
        view.backgroundColor = UIColor.systemBackground
        pageContainerViewController.eventDelegate = self
        addChild(pageContainerViewController)
        let pageContainerView = pageContainerViewController.view!
        pageContainerView.translatesAutoresizingMaskIntoConstraints = false
        if layout == .reading {
            compactTopButton.addTarget(self, action: #selector(leftButtonTapped), for: .touchUpInside)
            compactTopButton.addTarget(self, action: #selector(prepareMenuButtonFeedback), for: .touchDown)
            compactTopButton.addSubview(compactTopButtonUnreadBadgeView)
        }
        bindCategoryTabs()
        topSearchButton.addTarget(self, action: #selector(topSearchButtonTapped), for: .touchUpInside)
        sortToggleButton.addTarget(self, action: #selector(sortToggleButtonTapped), for: .touchUpInside)
        floatingSortToggleContainer.onAdsorbedEdgeChanged = { [weak self] edge in
            self?.sortToggleButton.applyDockedEdge(edge)
        }
        floatingSortToggleContainer.hostControl(sortToggleButton)
        view.addSubview(pageContainerView)
        if layout == .reading {
            view.addSubview(compactTopButton)
        }
        view.addSubview(sortToggleAnchorView)
        view.addSubview(floatingSortToggleContainer)
        view.addSubview(tabStrip)
        view.addSubview(topSearchGradientView)
        view.addSubview(topSearchButton)

        let sortToggleTrailingConstraint = sortToggleAnchorView.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor
        )
        let sortToggleWidthConstraint = sortToggleAnchorView.widthAnchor.constraint(
            equalToConstant: PostListSortToggleButton.collapsedWidth
        )
        let tabScrollTrailingToSafeAreaConstraint = tabStrip.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -8
        )
        let tabScrollTrailingToSearchButtonConstraint = tabStrip.trailingAnchor.constraint(
            equalTo: topSearchButton.leadingAnchor
        )
        let sortToggleHeightConstraint = sortToggleAnchorView.heightAnchor.constraint(equalToConstant: 44)
        self.sortToggleHeightConstraint = sortToggleHeightConstraint
        self.sortToggleWidthConstraint = sortToggleWidthConstraint
        self.tabScrollTrailingToSafeAreaConstraint = tabScrollTrailingToSafeAreaConstraint
        self.tabScrollTrailingToSearchButtonConstraint = tabScrollTrailingToSearchButtonConstraint
        tabScrollTrailingToSearchButtonConstraint.isActive = false

        NSLayoutConstraint.activate([
            pageContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainerView.topAnchor.constraint(equalTo: tabStrip.bottomAnchor, constant: TopBarLayout.contentSpacing),
            pageContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            categoryEditButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
            categoryEditButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            topSearchButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            topSearchButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
            topSearchButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
            topSearchButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            topSearchGradientView.trailingAnchor.constraint(equalTo: topSearchButton.leadingAnchor),
            topSearchGradientView.topAnchor.constraint(equalTo: topSearchButton.topAnchor),
            topSearchGradientView.widthAnchor.constraint(equalToConstant: TopBarLayout.searchFadeWidth),
            topSearchGradientView.heightAnchor.constraint(equalTo: topSearchButton.heightAnchor),

            sortToggleTrailingConstraint,
            sortToggleAnchorView.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -FloatingControlLayout.sortToggleBottomInset
            ),
            sortToggleWidthConstraint,
            sortToggleHeightConstraint,

            tabScrollTrailingToSafeAreaConstraint,
            tabStrip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
            tabStrip.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize)
        ])
        pageContainerViewController.didMove(toParent: self)

        switch layout {
        case .reading:
            NSLayoutConstraint.activate([
                compactTopButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
                compactTopButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
                compactTopButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
                compactTopButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

                compactTopButtonUnreadBadgeView.widthAnchor.constraint(equalToConstant: 8),
                compactTopButtonUnreadBadgeView.heightAnchor.constraint(equalToConstant: 8),
                compactTopButtonUnreadBadgeView.topAnchor.constraint(equalTo: compactTopButton.topAnchor, constant: 8),
                compactTopButtonUnreadBadgeView.trailingAnchor.constraint(equalTo: compactTopButton.trailingAnchor, constant: -8),

                tabStrip.leadingAnchor.constraint(equalTo: compactTopButton.trailingAnchor, constant: 8)
            ])
            installSideMenuController()
        case .tabs:
            tabStrip.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12).isActive = true
            installComposeButton()
            if #available(iOS 26.0, *), traitCollection.userInterfaceIdiom == .phone {
                // 点击分类时选中项会先变化，等实际页面出现后再让底栏跟踪它的纵向列表。
                pageContainerViewController.onListAppear = { [weak self] list in
                    self?.setContentScrollView(list, for: .bottom)
                }
            }
            if #available(iOS 27.1, *) {
                registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                    self.applyComposeEntryPlacement()
                }
            }
            applyComposeEntryPlacement()
        }
        observeSearchEntrySettings()
        observeNotificationReadState()
        observeNotificationUnreadCount()
        observeAppForeground()
        sortToggleButton.apply(sortMode: currentSortMode, expanded: false)
        applySortToggleVisibility()
        applySearchEntryVisibility(animated: false)
    }
    
    // MARK: - Actions
    @objc private func prepareMenuButtonFeedback() {
        menuButtonFeedbackGenerator.prepare()
    }

    @objc private func composeButtonTapped() {
        AppLog.info(.postList, "首页悬浮发帖按钮点击")
        guard composeLoginCheckTask == nil else { return }
        composeLoginCheckTask = Task { @MainActor [weak self] in
            let isLoggedIn = await TabLayoutAccountGate.isLoggedIn()
            guard !Task.isCancelled, let self else { return }
            composeLoginCheckTask = nil
            if isLoggedIn {
                presenter.didTapNewDiscussion()
            } else {
                AppLog.warning(.postList, "首页悬浮发帖按钮未登录，触发登录")
                presenter.didTapLogin()
            }
        }
    }

    @objc private func leftButtonTapped() {
        menuButtonFeedbackGenerator.impactOccurred()
        sideMenuViewController.show(animated: true)
    }

    func selectedCategoryDidLoadFirstPage() {
        hasLoadedHomeContent = true
        showHomeSortHintIfNeeded()
    }

    private func showHomeSortHintIfNeeded() {
        guard isHomeVisible, hasLoadedHomeContent, sortPreferenceStore.showsHomeControl,
              !sortPreferenceStore.hasSeenHomeSortHint else { return }
        sortPreferenceStore.hasSeenHomeSortHint = true
        setSortToggleExpanded(true, animated: true)
        scheduleSortToggleCollapse()
    }

    @objc private func sortToggleButtonTapped() {
        sortPreferenceStore.hasSeenHomeSortHint = true
        isSortToggleExpanded = true
        currentSortMode = pageContainerViewController.toggleSortMode(for: selectedCategory)
        setSortToggleExpanded(true, animated: true)
        pageContainerViewController.scrollToTop(for: selectedCategory, animated: false)
        resetFloatingControls()
        scheduleSortToggleCollapse()
    }

    @objc private func topSearchButtonTapped() {
        presenter.didTapSearch()
    }

    private func scheduleSortToggleCollapse() {
        sortToggleCollapseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.setSortToggleExpanded(false, animated: true)
        }
        sortToggleCollapseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: workItem)
    }

    private func applySortToggleVisibility() {
        let showsControl = sortPreferenceStore.showsHomeControl
        floatingSortToggleContainer.isHidden = !showsControl
        if !showsControl {
            setSortToggleExpanded(false, animated: false)
        }
    }

    private func setSortToggleExpanded(_ expanded: Bool, animated: Bool) {
        sortToggleCollapseWorkItem?.cancel()
        sortToggleCollapseWorkItem = nil
        isSortToggleExpanded = expanded

        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            renderSortMode(currentSortMode)
            view.layoutIfNeeded()
            return
        }

        // 先在动画外完成其他待定布局，避免列表刚加载的 cell 被一起动画导致错位。
        view.layoutIfNeeded()
        if expanded {
            renderSortMode(currentSortMode)
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: { [weak self] in
                    self?.view.layoutIfNeeded()
                }
            )
        } else {
            sortToggleWidthConstraint?.constant = PostListSortToggleButton.collapsedWidth
            sortToggleHeightConstraint?.constant = PostListSortToggleButton.collapsedWidth
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: { [weak self] in
                    self?.sortToggleButton.applyCollapsedVisuals()
                    self?.view.layoutIfNeeded()
                },
                completion: { [weak self] _ in
                    guard let self, !self.isSortToggleExpanded else { return }
                    self.sortToggleButton.apply(sortMode: self.currentSortMode, expanded: false)
                }
            )
        }
    }

    private func refreshAppearanceForCurrentTraits() {
        view.backgroundColor = UIColor.systemBackground
        compactTopButton.tintColor = .label
        categoryEditButton.tintColor = .label
        topSearchButton.tintColor = .label
        topSearchGradientView.updateColors()
        applySelectedCategory(selectedCategory)
        sortToggleButton.apply(sortMode: currentSortMode, expanded: isSortToggleExpanded)
        pageContainerViewController.refreshVisibleAppearanceForCurrentTraits()
    }

    private func observeSearchEntrySettings() {
        guard searchEntryObserver == nil else { return }
        searchEntryObserver = NotificationCenter.default.addObserver(
            forName: PostListSearchEntrySettings.didChangeNotification,
            object: searchEntrySettings,
            queue: .main
        ) { [weak self] _ in
            self?.applySearchEntryVisibility(animated: true)
        }
    }

    private func observeNotificationReadState() {
        guard notificationReadStateObserver == nil else { return }
        notificationReadStateObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationReadStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presenter.didReceiveNotificationReadStateChange()
        }
        // 前台收到推送时同样强制刷新未读数，结果经未读数事件同步到各处角标。
        remoteNotificationObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekRemoteNotificationDidArrive,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presenter.didReceiveNotificationReadStateChange()
        }
    }

    private func observeNotificationUnreadCount() {
        guard notificationUnreadCountObserver == nil else { return }
        notificationUnreadCountObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationUnreadCountDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let unreadCount = NodeSeekNotificationUnreadCountEvent.unreadCount(from: notification) else { return }
            self?.presenter.didReceiveNotificationUnreadCountUpdate(unreadCount)
        }
    }

    private func observeAppForeground() {
        guard appForegroundObserver == nil else { return }
        appForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presenter.didEnterForeground()
        }
    }

    func applyNotificationUnreadBadge(isVisible: Bool) {
        compactTopButtonUnreadBadgeView.isHidden = !isVisible
        compactTopButton.accessibilityValue = isVisible ? AppL10n.text("有未读通知") : nil
    }

    private func applySearchEntryVisibility(animated: Bool) {
        let showsEntry = searchEntrySettings.showsTopSearchEntry
        topSearchButton.isHidden = !showsEntry
        topSearchGradientView.isHidden = !showsEntry
        tabScrollTrailingToSafeAreaConstraint?.isActive = !showsEntry
        tabScrollTrailingToSearchButtonConstraint?.isActive = showsEntry
        tabStrip.trailingContentInset = showsEntry ? TopBarLayout.searchFadeWidth : 0

        let animations = { [weak self] in
            self?.topSearchButton.alpha = showsEntry ? 1 : 0
            self?.topSearchGradientView.alpha = showsEntry ? 1 : 0
        }
        guard animated else {
            animations()
            return
        }
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: { [weak self] in
                animations()
                self?.view.layoutIfNeeded()
            }
        )
    }

    private func installComposeButton() {
        composeButton.addTarget(self, action: #selector(composeButtonTapped), for: .touchUpInside)
        view.addSubview(composeButton)
        NSLayoutConstraint.activate([
            composeButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -FloatingControlLayout.composeButtonTrailing
            ),
            composeButton.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -FloatingControlLayout.composeButtonBottom
            ),
            composeButton.heightAnchor.constraint(equalToConstant: PostListComposeButton.height)
        ])
        pageContainerViewController.onListScroll = { [weak self] scrollView in
            self?.handleListScroll(scrollView)
        }
        pageContainerViewController.onListEndDragging = { [weak self] velocityY in
            self?.handleListEndDragging(velocityY: velocityY)
        }
    }

    private var showsComposeInNavigationBar: Bool {
        layout == .tabs && usesVerticalBar
    }

    /// 竖排栏时首页导航栏只承载发帖按钮，系统会把它排进侧栏，不占顶部空间；悬浮按钮随之隐藏。
    private func applyComposeEntryPlacement() {
        let inBar = showsComposeInNavigationBar
        composeButton.isHidden = inBar
        if inBar {
            if navigationItem.rightBarButtonItem == nil {
                // 图标和标题都给：竖排用图标，溢出菜单用标题。
                let item = UIBarButtonItem(
                    title: AppL10n.text("发帖"),
                    image: UIImage(systemName: "square.and.pencil"),
                    primaryAction: UIAction { [weak self] _ in self?.composeButtonTapped() }
                )
                item.accessibilityIdentifier = "post-list-compose-bar-item"
                navigationItem.rightBarButtonItem = item
            }
        } else {
            navigationItem.rightBarButtonItem = nil
        }
        if isHomeVisible || viewIfLoaded?.window != nil {
            navigationController?.setNavigationBarHidden(!inBar, animated: false)
        }
    }

    /// 往下看时收起发帖按钮，反向滑动或回到顶部时再出现；底部栏自动收起后也在反向时展开。
    /// 方向只看手指：按着时看拖动距离，松手时看甩动速度（见 handleListEndDragging）。
    /// 行高校正、回弹会改动 contentOffset，按逐帧位移判断会让按钮来回闪。
    private func handleListScroll(_ scrollView: UIScrollView) {
        (tabBarController as? MainTabBarController)?.observeTabBarMinimization()
        let offsetY = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        if offsetY <= FloatingControlLayout.composeToggleScrollDelta {
            // 手指没抬起就接着往下拖时，从这里重新计算距离
            composeDragAnchorY = scrollView.isTracking && scrollView.isDragging
                ? scrollView.panGestureRecognizer.translation(in: scrollView.superview).y
                : nil
            isListScrollingBack = false
            setComposeButtonHidden(false, animated: true)
            return
        }
        if scrollView.isTracking, scrollView.isDragging {
            // 新的一次拖动从 0 算起，不丢掉第一次回调之前已经划过的距离
            let anchorY = composeDragAnchorY ?? 0
            let translationY = scrollView.panGestureRecognizer.translation(in: scrollView.superview).y
            composeDragAnchorY = anchorY
            if abs(translationY - anchorY) > FloatingControlLayout.composeToggleDragDistance {
                composeDragAnchorY = translationY
                applyScrollDirection(isBack: translationY > anchorY)
            }
        } else {
            composeDragAnchorY = nil
        }
        // 系统的收起动画比手势晚，反向时可能还没收起，所以整个反向滚动期间（含惯性）都要检查
        if isListScrollingBack {
            (tabBarController as? MainTabBarController)?.expandHomeTabBarIfMinimized()
        }
    }

    /// 底部栏会自动收起时，发帖按钮跟着它一起收放，不按手指距离提前走。
    private var composeFollowsTabBar: Bool {
        (tabBarController as? MainTabBarController)?.reportsTabBarMinimization == true
    }

    /// 底部栏开始收起或展开。点左下角小图标、滚动停止后才收起时没有滚动回调，只能靠它同步。
    func tabBarMinimizationDidChange(isMinimized: Bool) {
        guard composeFollowsTabBar else { return }
        setComposeButtonHidden(isMinimized, animated: true)
    }

    /// 换了列表后，上一次滑动的方向不再有效。
    func resetScrollDirection() {
        composeDragAnchorY = nil
        isListScrollingBack = false
    }

    /// 点分类标签或主动回顶：底部栏和发帖按钮一起恢复显示。
    func resetFloatingControls() {
        resetScrollDirection()
        (tabBarController as? MainTabBarController)?.expandHomeTabBarIfMinimized()
        setComposeButtonHidden(false, animated: true)
    }

    private func applyScrollDirection(isBack: Bool) {
        isListScrollingBack = isBack
        if isBack || !composeFollowsTabBar {
            setComposeButtonHidden(!isBack, animated: true)
        }
    }

    /// 快速甩动时手指按着的时间很短，拖动距离来不及累计，松手时按甩动方向补判一次。
    private func handleListEndDragging(velocityY: CGFloat) {
        guard abs(velocityY) > FloatingControlLayout.flickVelocity else { return }
        applyScrollDirection(isBack: velocityY < 0)
    }

    func setComposeButtonHidden(_ hidden: Bool, animated: Bool) {
        guard isComposeButtonHidden != hidden else { return }
        isComposeButtonHidden = hidden
        composeButton.isUserInteractionEnabled = !hidden
        typealias Expansion = MainTabBarController.HomeBarExpansion
        let reducesMotion = UIAccessibility.isReduceMotionEnabled
        let hiddenTransform = reducesMotion
            ? CGAffineTransform.identity
            : CGAffineTransform(scaleX: Expansion.initialScale, y: Expansion.initialScale)
        let animations = { [composeButton] in
            composeButton.alpha = hidden ? 0 : 1
            composeButton.transform = hidden ? hiddenTransform : .identity
        }
        guard animated else {
            animations()
            return
        }
        if !hidden, !reducesMotion {
            // 和底部栏一样只缩放、不淡入：半透明时系统不画玻璃底，会先看到悬空的文字
            composeButton.alpha = 1
        }
        UIView.animate(
            withDuration: hidden ? 0.25 : Expansion.duration,
            delay: 0,
            usingSpringWithDamping: hidden ? 1 : Expansion.damping,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: animations
        )
    }

    private func installSideMenuController() {
        sideMenuViewController.onLoginTapped = { [weak self] in
            self?.presenter.didTapLogin()
        }
        sideMenuViewController.onAccountProfileTapped = { [weak self] profileURL in
            self?.presenter.didTapAccountProfile(profileURL: profileURL)
        }
        sideMenuViewController.onNewDiscussionTapped = { [weak self] in
            self?.presenter.didTapNewDiscussion()
        }
        sideMenuViewController.onCheckInTapped = { [weak self] in
            self?.presenter.didTapCheckIn()
        }
        sideMenuViewController.onNotificationTapped = { [weak self] url in
            self?.presenter.didTapNotification(url: url)
        }
        sideMenuViewController.onRecentVisitedTapped = { [weak self] in
            self?.presenter.didTapRecentVisited()
        }
        sideMenuViewController.onReadLaterTapped = { [weak self] in
            self?.presenter.didTapReadLater()
        }
        sideMenuViewController.onHotListTapped = { [weak self] in
            self?.presenter.didTapHotList()
        }
        sideMenuViewController.onProbeTapped = { [weak self] in
            self?.presenter.didTapProbe()
        }
        sideMenuViewController.onMailTapped = { [weak self] in
            self?.presenter.didTapMail()
        }
        sideMenuViewController.onUserDiscussionsTapped = { [weak self] in
            self?.presenter.didTapUserDiscussions()
        }
        sideMenuViewController.onUserCommentsTapped = { [weak self] in
            self?.presenter.didTapUserComments()
        }
        sideMenuViewController.onUserCollectionsTapped = { [weak self] in
            self?.presenter.didTapUserCollections()
        }
        sideMenuViewController.onSearchTapped = { [weak self] in
            self?.presenter.didTapSearch()
        }
        sideMenuViewController.onSettingsTapped = { [weak self] in
            self?.presenter.didTapSettings()
        }
        addChild(sideMenuViewController)
        view.addSubview(sideMenuViewController.view)
        sideMenuViewController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sideMenuViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sideMenuViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sideMenuViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            sideMenuViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        sideMenuViewController.didMove(toParent: self)
    }
}

extension PostListViewController: TabReselectHandling {
    /// 已在首页时再点“首页”Tab：回到顶部、刷新当前分类，并重新显示发帖按钮。
    func handleTabReselect() {
        pageContainerViewController.refreshFromTabReselect(for: selectedCategory)
        resetFloatingControls()
    }
}

private final class PostListTopSearchGradientView: UIView {
    override class var layerClass: AnyClass {
        CAGradientLayer.self
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        configureGradient()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    func updateColors() {
        guard let gradientLayer = layer as? CAGradientLayer else { return }
        let backgroundColor = UIColor.systemBackground.resolvedColor(with: traitCollection)
        gradientLayer.colors = [
            backgroundColor.withAlphaComponent(0).cgColor,
            backgroundColor.cgColor
        ]
    }

    private func configureGradient() {
        guard let gradientLayer = layer as? CAGradientLayer else { return }
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        updateColors()
    }
}

extension PostListViewController: HidesOuterNavigationBar {}
