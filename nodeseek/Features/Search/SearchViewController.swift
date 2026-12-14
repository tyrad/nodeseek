//
//  SearchViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/3.
//

import SafariServices
import UIKit

final class SearchViewController: UIViewController {
    private var keyboardDismissCoordinator: KeyboardDismissCoordinator?
    private struct SearchRequest: Equatable {
        let query: String
        let category: PostListCategory
    }

    private let service: NodeSeekService
    private let sessionStore: NodeSeekSessionStore
    private let visitedStore: VisitedPostStoreProtocol
    private let searchHistoryStore: SearchHistoryStore
    private let searchPreferenceStore: SearchPreferenceStore
    private let userSearcher: any UserSearchLoading
    private let isLoggedIn: @MainActor () async -> Bool
    private let isLoggedInForPostSearch: @MainActor () async -> Bool
    private let categories = PostListCategory.allCases.filter { category in
        category != .df && category != .award
    }

    private var selectedScope: SearchScope = .post
    private var selectedCategory: PostListCategory = .all
    private var activeRequest: SearchRequest?
    private var activeUserQuery: String?
    private var userSearchTask: Task<Void, Never>?
    private var items: [PostListItem] = []
    private var loadedIDs: Set<String> = []
    private var nextPage = 2
    private var hasMorePages = true
    private var requestGeneration = 0
    private var isLoadingFirstPage = false
    private var isRefreshing = false
    private var isLoadingMore = false
    private var loadTask: Task<Void, Never>?

    private let formContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let scopeControl: SearchScopeTabsView = {
        let control = SearchScopeTabsView(titles: SearchScope.allCases.map(\.title))
        control.accessibilityIdentifier = "search-scope-control"
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }()

    /// 分类嵌在搜索框左侧，带下拉箭头，一眼能看出可切换；只在帖子搜索时出现。
    private let categorySelectorButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString("全部", tableName: "Search", comment: "")
        configuration.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        )
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        configuration.setTitleFont(AppTypography.font(basePointSize: 15, weight: .semibold))

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = "search-category-selector-button"
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let categoryDividerView: UIView = {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let searchIconView: UIImageView = {
        let imageView = UIImageView(image: UIImage(
            systemName: "magnifyingglass",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        ))
        imageView.tintColor = .secondaryLabel
        imageView.setContentHuggingPriority(.required, for: .horizontal)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let keywordTextField: UITextField = {
        let textField = UITextField()
        textField.placeholder = NSLocalizedString("输入关键字", tableName: "Search", comment: "")
        textField.borderStyle = .none
        textField.backgroundColor = .clear
        textField.font = AppTypography.font(basePointSize: 16)
        textField.clearButtonMode = .whileEditing
        textField.returnKeyType = .search
        textField.textContentType = .none
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.accessibilityIdentifier = "search-keyword-text-field"
        textField.translatesAutoresizingMaskIntoConstraints = false
        return textField
    }()

    /// 搜索框整体：分类 | 放大镜 + 输入框，填充底色代替描边。
    private lazy var searchFieldContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = 12
        view.layer.cornerCurve = .continuous
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var searchFieldStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [categorySelectorButton, categoryDividerView, searchIconView, keywordTextField])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(12, after: categorySelectorButton)
        stack.setCustomSpacing(12, after: categoryDividerView)
        stack.setCustomSpacing(6, after: searchIconView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let searchButton: UIButton = {
        var configuration = UIButton.Configuration.filled()
        configuration.title = NSLocalizedString("搜索", tableName: "Search", comment: "")
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 12
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.setTitleFont(AppTypography.font(basePointSize: 15, weight: .semibold))

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.accessibilityIdentifier = "search-submit-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var inputRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [searchFieldContainerView, searchButton])
        stack.axis = .horizontal
        stack.alignment = .fill
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// 导航条隐藏后自带的返回按钮；Tab 根页面没有上一页时隐藏。
    private let backButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "chevron.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        )
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero

        let button = UIButton(type: .system)
        button.configuration = configuration
        // 箭头贴左，和下方分类按钮左边缘对齐，点击区域仍保持 44pt
        button.contentHorizontalAlignment = .leading
        button.isHidden = true
        button.accessibilityLabel = NSLocalizedString("返回", tableName: "Search", comment: "")
        button.accessibilityIdentifier = "search-back-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var topRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [backButton, scopeControl])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var formStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [topRowStackView, inputRowStackView])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let recentSearchesTitleLabel: UILabel = {
        let label = UILabel()
        label.text = NSLocalizedString("最近搜索", tableName: "Search", comment: "")
        label.font = AppTypography.font(basePointSize: 15, weight: .semibold)
        label.textColor = ReadingColors.text
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let clearRecentSearchesButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString("清空", tableName: "Search", comment: "")
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        configuration.setTitleFont(AppTypography.font(basePointSize: 14, weight: .regular))

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.accessibilityIdentifier = "search-history-clear-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let collapseRecentSearchesButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = NSLocalizedString("收起", tableName: "Search", comment: "")
        configuration.image = UIImage(
            systemName: "chevron.up",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 2
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 0)
        configuration.setTitleFont(AppTypography.font(basePointSize: 14, weight: .regular))

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.isHidden = true
        button.accessibilityLabel = NSLocalizedString("收起搜索历史", tableName: "Search", comment: "")
        button.accessibilityIdentifier = "search-history-collapse-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let historySeparatorView: UIView = {
        let view = UIView()
        view.backgroundColor = .separator
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    /// 有结果时历史默认收成一行；每次新搜索都恢复收起。
    private var isHistoryExpanded = false
    /// 接管侧滑手势前系统原本的代理，离开页面时还回去
    private weak var originalPopGestureDelegate: UIGestureRecognizerDelegate?
    private var historyTopConstraint: NSLayoutConstraint?
    private var resultsBelowHistoryConstraints: [NSLayoutConstraint] = []
    private var resultsBelowFormConstraints: [NSLayoutConstraint] = []

    private lazy var recentSearchesHeaderStackView: UIStackView = {
        let spacer = UIView()
        let stack = UIStackView(arrangedSubviews: [recentSearchesTitleLabel, spacer, clearRecentSearchesButton, collapseRecentSearchesButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let recentSearchesTagCloudView = SearchHistoryTagCloudView()

    private lazy var recentSearchesContainerView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [recentSearchesHeaderStackView, recentSearchesTagCloudView])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
        stack.isHidden = true
        stack.accessibilityIdentifier = "search-history-container"
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let listView: PostListView = {
        let view = PostListView(showsCategory: true)
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let userResultsView: SearchUserResultsView = {
        let view = SearchUserResultsView()
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    init(
        service: NodeSeekService = SearchViewController.makeDefaultService(),
        sessionStore: NodeSeekSessionStore = .shared,
        visitedStore: VisitedPostStoreProtocol? = nil,
        searchHistoryStore: SearchHistoryStore = SearchHistoryStore(),
        searchPreferenceStore: SearchPreferenceStore = SearchPreferenceStore(),
        userSearcher: (any UserSearchLoading)? = nil,
        isLoggedIn: (@MainActor () async -> Bool)? = nil
    ) {
        self.service = service
        self.sessionStore = sessionStore
        self.visitedStore = visitedStore ?? VisitedPostStore.shared
        self.searchHistoryStore = searchHistoryStore
        self.searchPreferenceStore = searchPreferenceStore
        self.userSearcher = userSearcher ?? NodeSeekUserContentClient()
        self.isLoggedIn = isLoggedIn ?? { await TabLayoutAccountGate.isLoggedIn() }
        // 提交帖子搜索时直接读取本机账号，避免游客先等待一次首页请求。
        self.isLoggedInForPostSearch = isLoggedIn ?? { await CurrentAccountStore.shared.snapshot()?.account.isLoggedIn == true }
        super.init(nibName: nil, bundle: nil)
    }

    static func makeDefaultService() -> NodeSeekService {
        NodeSeekService(htmlClient: HTMLLoadingStrategyFactory.makeDefaultClient())
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
        userSearchTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboardDismissCoordinator = KeyboardDismissCoordinator(rootView: view, backgrounds: [view] + listView.keyboardDismissBackgrounds + userResultsView.keyboardDismissBackgrounds)
        setupUI()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTextSize), name: AppTextSizeSettings.didChangeNotification, object: nil)
        listView.onOpenAuthorPreview = { [weak self] profile in
            self?.navigationController?.pushViewController(profile, animated: true)
        }
        let rememberedCategory = searchPreferenceStore.category()
        applySelectedCategory(categories.contains(rememberedCategory) ? rememberedCategory : .all)
        applyScope(.post)
    }

    @objc private func refreshTextSize() {
        keywordTextField.font = AppTypography.font(basePointSize: 16)
        recentSearchesTitleLabel.font = AppTypography.font(basePointSize: 15, weight: .semibold)
        scopeControl.refreshTypography()
        for button in [categorySelectorButton, searchButton, clearRecentSearchesButton, collapseRecentSearchesButton] {
            button.setNeedsUpdateConfiguration()
            button.invalidateIntrinsicContentSize()
        }
        recentSearchesTagCloudView.refreshTypography()
        renderRecentSearches()
        view.setNeedsLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 隐藏导航条把空间让给结果列表；进入下一页时在 viewWillDisappear 里恢复。
        navigationController?.setNavigationBarHidden(true, animated: animated)
        backButton.isHidden = !canGoBack
        refreshTextSize()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 导航条隐藏后系统默认不响应左边缘侧滑返回，页面显示期间由本页决定是否放行
        if let popGesture = navigationController?.interactivePopGestureRecognizer, popGesture.delegate !== self {
            originalPopGestureDelegate = popGesture.delegate
            popGesture.delegate = self
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        if let popGesture = navigationController?.interactivePopGestureRecognizer, popGesture.delegate === self {
            popGesture.delegate = originalPopGestureDelegate
        }
    }

    /// 从首页推入或模态弹出时可返回；作为 Tab 根页面时没有上一页。
    private var canGoBack: Bool {
        if parent is MainTabBarController { return false }
        if let navigationController, navigationController.viewControllers.first !== self {
            return true
        }
        return presentingViewController != nil
    }

    @objc private func backButtonTapped() {
        if let navigationController, navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    private func setupUI() {
        title = NSLocalizedString("搜一搜", tableName: "Search", comment: "")
        view.backgroundColor = UIColor.systemBackground
        keywordTextField.delegate = self
        keywordTextField.addTarget(self, action: #selector(keywordTextChanged), for: .editingChanged)
        listView.delegate = self
        userResultsView.onSelectUser = { [weak self] record in
            self?.navigationController?.pushViewController(UserProfileViewController(uid: record.uid), animated: true)
        }
        scopeControl.addTarget(self, action: #selector(scopeControlChanged), for: .valueChanged)
        searchButton.addTarget(self, action: #selector(searchButtonTapped), for: .touchUpInside)
        clearRecentSearchesButton.addTarget(self, action: #selector(clearRecentSearchesButtonTapped), for: .touchUpInside)
        collapseRecentSearchesButton.addTarget(self, action: #selector(collapseRecentSearchesButtonTapped), for: .touchUpInside)
        backButton.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        recentSearchesTagCloudView.onExpand = { [weak self] in
            self?.isHistoryExpanded = true
            self?.renderRecentSearches()
        }

        view.addSubview(formContainerView)
        view.addSubview(recentSearchesContainerView)
        view.addSubview(historySeparatorView)
        view.addSubview(listView)
        view.addSubview(userResultsView)
        formContainerView.addSubview(formStackView)
        searchFieldContainerView.addSubview(searchFieldStackView)

        let historyTopConstraint = recentSearchesContainerView.topAnchor.constraint(equalTo: formContainerView.bottomAnchor, constant: 18)
        self.historyTopConstraint = historyTopConstraint
        resultsBelowHistoryConstraints = [
            listView.topAnchor.constraint(equalTo: historySeparatorView.bottomAnchor),
            userResultsView.topAnchor.constraint(equalTo: historySeparatorView.bottomAnchor)
        ]
        resultsBelowFormConstraints = [
            listView.topAnchor.constraint(equalTo: formContainerView.bottomAnchor, constant: 12),
            userResultsView.topAnchor.constraint(equalTo: formContainerView.bottomAnchor, constant: 12)
        ]
        NSLayoutConstraint.activate(resultsBelowFormConstraints)
        // 默认保持紧凑宽度，长译文和大字号可按内容撑开。
        let preferredSearchWidth = searchButton.widthAnchor.constraint(equalToConstant: 64)
        preferredSearchWidth.priority = .defaultLow
        preferredSearchWidth.isActive = true

        NSLayoutConstraint.activate([
            // 搜索框固定在顶部：搜索时不再移动布局，避免和键盘收起动画叠在一起。
            formContainerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            formContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            formContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            formStackView.leadingAnchor.constraint(equalTo: formContainerView.leadingAnchor),
            formStackView.trailingAnchor.constraint(equalTo: formContainerView.trailingAnchor),
            formStackView.topAnchor.constraint(equalTo: formContainerView.topAnchor),
            formStackView.bottomAnchor.constraint(equalTo: formContainerView.bottomAnchor),

            searchFieldContainerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            searchFieldStackView.leadingAnchor.constraint(equalTo: searchFieldContainerView.leadingAnchor, constant: 14),
            searchFieldStackView.trailingAnchor.constraint(equalTo: searchFieldContainerView.trailingAnchor, constant: -8),
            searchFieldStackView.topAnchor.constraint(equalTo: searchFieldContainerView.topAnchor),
            searchFieldStackView.bottomAnchor.constraint(equalTo: searchFieldContainerView.bottomAnchor),
            categorySelectorButton.widthAnchor.constraint(lessThanOrEqualTo: searchFieldContainerView.widthAnchor, multiplier: 0.35),
            categoryDividerView.widthAnchor.constraint(equalToConstant: 1),
            categoryDividerView.heightAnchor.constraint(equalToConstant: 18),
            keywordTextField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            keywordTextField.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            searchButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            topRowStackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),

            recentSearchesContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            recentSearchesContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            historyTopConstraint,

            historySeparatorView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            historySeparatorView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            historySeparatorView.topAnchor.constraint(equalTo: recentSearchesContainerView.bottomAnchor, constant: 10),
            historySeparatorView.heightAnchor.constraint(equalToConstant: 0.5),

            listView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            listView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            userResultsView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            userResultsView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            userResultsView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    /// 无结果时完整展示历史；有结果时历史收成一行放在结果上方，可展开。
    private func renderRecentSearches() {
        recentSearchesTagCloudView.setButtons([])

        // 有结果时去掉正在搜的那条：关键词已经在搜索框里，不必重复展示
        let records = searchHistoryStore.records().filter { record in
            categories.contains(record.category) && !isCurrentRecord(record)
        }
        let showingResults = isShowingResults
        let hasHistory = !records.isEmpty
        recentSearchesContainerView.isHidden = !hasHistory
        historySeparatorView.isHidden = !(showingResults && hasHistory)

        // 有历史时结果列表排在历史下方，否则直接接在搜索框下
        NSLayoutConstraint.deactivate(hasHistory ? resultsBelowFormConstraints : resultsBelowHistoryConstraints)
        NSLayoutConstraint.activate(hasHistory ? resultsBelowHistoryConstraints : resultsBelowFormConstraints)
        guard hasHistory else { return }

        let isCollapsed = showingResults && !isHistoryExpanded
        historyTopConstraint?.constant = showingResults ? 12 : 22
        recentSearchesHeaderStackView.isHidden = isCollapsed
        collapseRecentSearchesButton.isHidden = !(showingResults && isHistoryExpanded)
        recentSearchesTagCloudView.isCollapsed = isCollapsed

        let buttons = records.enumerated().map { index, record in
            makeRecentSearchButton(record: record, index: index)
        }
        recentSearchesTagCloudView.setButtons(buttons)
    }

    /// 当前 Tab 正在展示结果的那条历史。
    private func isCurrentRecord(_ record: SearchHistoryRecord) -> Bool {
        switch selectedScope {
        case .post:
            guard let request = activeRequest else { return false }
            return record.scope == .post && record.query == request.query && record.category == request.category
        case .user:
            return record.scope == .user && record.query == activeUserQuery
        case .google:
            return false
        }
    }

    private func makeRecentSearchButton(record: SearchHistoryRecord, index: Int) -> UIButton {
        let button = SearchHistoryChipButton(
            title: record.query,
            tag: record.tagTitle
        )
        button.accessibilityIdentifier = "search-history-record-button-\(index)"
        button.addAction(UIAction { [weak self] _ in
            self?.submitSearch(record: record)
        }, for: .touchUpInside)
        return button
    }

    private func applySelectedCategory(_ category: PostListCategory) {
        selectedCategory = category
        var configuration = categorySelectorButton.configuration ?? UIButton.Configuration.bordered()
        configuration.title = NSLocalizedString(category.title, tableName: "Search", comment: "")
        categorySelectorButton.configuration = configuration
        categorySelectorButton.menu = makeCategoryMenu()
    }

    /// 当前 Tab 有搜索结果时展示结果，否则展示搜索历史；切换 Tab 不丢已有结果。
    private var isShowingResults: Bool {
        switch selectedScope {
        case .post: return activeRequest != nil
        case .user: return activeUserQuery != nil
        case .google: return false
        }
    }

    private func updateContentVisibility() {
        listView.isHidden = !(selectedScope == .post && activeRequest != nil)
        userResultsView.isHidden = !(selectedScope == .user && activeUserQuery != nil)
        renderRecentSearches()
    }

    private func applyScope(_ scope: SearchScope) {
        selectedScope = scope
        if let index = SearchScope.allCases.firstIndex(of: scope) {
            scopeControl.selectedSegmentIndex = index
        }
        // 分类只对帖子搜索生效，其他 Tab 隐藏分类按钮，输入框自动占满
        categorySelectorButton.isHidden = scope != .post
        categoryDividerView.isHidden = scope != .post
        switch scope {
        case .post: keywordTextField.placeholder = NSLocalizedString("输入关键字", tableName: "Search", comment: "")
        case .user: keywordTextField.placeholder = NSLocalizedString("输入用户名", tableName: "Search", comment: "")
        case .google: keywordTextField.placeholder = NSLocalizedString("用谷歌搜索本站", tableName: "Search", comment: "")
        }
        updateContentVisibility()
    }

    /// 与网页一致：site 限定本站后交给谷歌搜索
    static func googleSearchURL(query: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        let host = NodeSeekSite.baseURL.host ?? "www.nodeseek.com"
        components?.queryItems = [URLQueryItem(name: "q", value: "site:\(host) \(query)")]
        return components?.url
    }

    private func makeCategoryMenu() -> UIMenu {
        let actions = categories.map { category in
            UIAction(
                title: NSLocalizedString(category.title, tableName: "Search", comment: ""),
                state: category == selectedCategory ? .on : .off
            ) { [weak self] _ in
                self?.applySelectedCategory(category)
            }
        }
        return UIMenu(title: NSLocalizedString("选择分类", tableName: "Search", comment: ""), options: .singleSelection, children: actions)
    }

    @objc private func scopeControlChanged() {
        let index = scopeControl.selectedSegmentIndex
        guard SearchScope.allCases.indices.contains(index) else { return }
        let previousScope = selectedScope
        applyScope(SearchScope.allCases[index])

        guard previousScope == .post, selectedScope == .user,
              keywordTextField.markedTextRange == nil,
              let query = activeRequest?.query,
              keywordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) == query,
              activeUserQuery != query else { return }
        submitSearch()
    }

    @objc private func keywordTextChanged() {
        let query = keywordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if query.isEmpty {
            clearResultsForCurrentScope()
        }
    }

    /// 输入框清空后回到初始状态：收起当前 Tab 的结果，重新完整展示搜索历史。
    private func clearResultsForCurrentScope() {
        switch selectedScope {
        case .post:
            guard activeRequest != nil else { return }
            loadTask?.cancel()
            requestGeneration += 1
            activeRequest = nil
            items = []
            loadedIDs = []
            isLoadingFirstPage = false
            isLoadingMore = false
            if isRefreshing {
                isRefreshing = false
                listView.hideRefreshing()
            }
            listView.setItems([])
            listView.searchHighlightTerms = []
            listView.hideLoadingSkeleton()
            listView.hideFirstPageError()
            listView.hideLoadingMore()
        case .user:
            guard activeUserQuery != nil else { return }
            userSearchTask?.cancel()
            activeUserQuery = nil
        case .google:
            return
        }
        isHistoryExpanded = false
        updateContentVisibility()
    }

    @objc private func searchButtonTapped() {
        submitSearch()
    }

    @objc private func clearRecentSearchesButtonTapped() {
        searchHistoryStore.clear()
        isHistoryExpanded = false
        renderRecentSearches()
    }

    @objc private func collapseRecentSearchesButtonTapped() {
        isHistoryExpanded = false
        renderRecentSearches()
    }

    private func submitSearch() {
        let query = keywordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else {
            // 空关键字只聚焦输入框，不在键盘弹起时弹窗，减少键盘视图切换。
            keywordTextField.becomeFirstResponder()
            return
        }

        keywordTextField.resignFirstResponder()
        isHistoryExpanded = false
        searchHistoryStore.record(query: query, category: selectedCategory, scope: selectedScope)
        switch selectedScope {
        case .post:
            searchPreferenceStore.rememberCategory(selectedCategory)
            startFirstPageLoad(request: SearchRequest(query: query, category: selectedCategory))
        case .user:
            startUserSearch(query: query)
        case .google:
            if let url = Self.googleSearchURL(query: query) {
                present(SFSafariViewController(url: url), animated: true)
            }
        }
        updateContentVisibility()
    }

    func submitDeepLinkSearch(query: String, scope: SearchScope) {
        loadViewIfNeeded()
        submitSearch(record: SearchHistoryRecord(query: query, category: .all, scope: scope))
    }

    /// 供深链路由去重：只有当前展示的正是相同关键词和范围时才跳过重搜。
    func isShowingDeepLinkSearch(query: String, scope: SearchScope) -> Bool {
        guard isViewLoaded, selectedScope == scope else { return false }
        let displayedQuery = keywordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard displayedQuery == query else { return false }
        switch scope {
        case .post:
            return activeRequest == SearchRequest(query: query, category: .all)
        case .user:
            return activeUserQuery == query
        case .google:
            return false
        }
    }

    private func submitSearch(record: SearchHistoryRecord) {
        keywordTextField.text = record.query
        if record.scope == .post {
            applySelectedCategory(record.category)
        }
        applyScope(record.scope)
        submitSearch()
    }

    private func startUserSearch(query: String) {
        userSearchTask?.cancel()
        activeUserQuery = query
        userResultsView.setState(.loading)
        userSearchTask = Task { [weak self, userSearcher] in
            do {
                let records = try await userSearcher.findMembers(keyword: query)
                guard let self, !Task.isCancelled, self.activeUserQuery == query else { return }
                self.userResultsView.setState(.loaded(records))
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.activeUserQuery == query else { return }
                // 游客请求时站点直接返回 HTTP 500，这里换成可理解的提示
                let message = await self.isLoggedIn() ? error.localizedDescription : NSLocalizedString("登录后才能搜索用户", tableName: "Search", comment: "")
                guard !Task.isCancelled, self.activeUserQuery == query else { return }
                // 限流等接口提示原样展示，不弹窗打断
                self.userResultsView.setState(.failed(message))
            }
        }
    }

    private func startFirstPageLoad(request: SearchRequest) {
        requestGeneration += 1
        loadTask?.cancel()
        activeRequest = request
        items = []
        loadedIDs = []
        nextPage = 2
        hasMorePages = true
        isLoadingFirstPage = true
        isRefreshing = false
        isLoadingMore = false
        listView.setItems([])
        // 先清空旧结果再换词，旧结果不会按新词整批重排
        listView.searchHighlightTerms = SearchKeywordHighlighter.terms(from: request.query)
        listView.hideFirstPageError()
        listView.hideLoadingMore()
        load(page: 1, request: request, isLoadMore: false, isRefresh: false)
    }

    private func reloadFirstPageForActiveRequest(isRefresh: Bool) {
        guard let request = activeRequest else { return }
        guard !isLoadingFirstPage else { return }
        guard !isLoadingMore, !isRefreshing else { return }
        requestGeneration += 1
        loadTask?.cancel()
        if isRefresh {
            isRefreshing = true
        } else {
            items = []
            loadedIDs = []
            nextPage = 2
            hasMorePages = true
            isLoadingFirstPage = true
            listView.setItems([])
            listView.hideFirstPageError()
        }
        load(page: 1, request: request, isLoadMore: false, isRefresh: isRefresh)
    }

    private func loadMoreIfNeeded(currentIndex: Int, totalCount: Int) {
        guard !isRefreshing else { return }
        guard totalCount > 0 else { return }
        guard hasMorePages else { return }
        guard !isLoadingMore else { return }
        guard !isLoadingFirstPage else { return }
        guard let request = activeRequest else { return }

        AppLog.info(.postList, "触发搜索结果加载更多: page=\(nextPage), currentIndex=\(currentIndex), totalCount=\(totalCount)")
        isLoadingMore = true
        listView.showLoadingMore()
        load(page: nextPage, request: request, isLoadMore: true, isRefresh: false)
    }

    private func load(page: Int, request: SearchRequest, isLoadMore: Bool, isRefresh: Bool) {
        let generation = requestGeneration
        loadTask = Task { [weak self] in
            guard let self else { return }
            if page == 1 {
                let loggedIn = await self.isLoggedInForPostSearch()
                guard generation == self.requestGeneration else { return }
                guard loggedIn else {
                    self.showLoginRequired()
                    return
                }
                if !isRefresh { self.listView.showLoadingSkeleton() }
            }
            do {
                let result = try await self.service.loadSearchResults(query: request.query, page: page, category: request.category)
                guard generation == self.requestGeneration else { return }
                switch result {
                case .value(let searchPage):
                    await self.sessionStore.recordSuccess()
                    guard generation == self.requestGeneration else { return }
                    self.handleLoadedPosts(searchPage, page: page, request: request, isLoadMore: isLoadMore, isRefresh: isRefresh)
                case .challenge(let challenge):
                    let message = await self.sessionStore.recordChallenge(challenge)
                    guard generation == self.requestGeneration else { return }
                    if case .loginRequired = challenge {
                        self.showLoginRequired()
                    } else {
                        self.handleLoadFailure(message, request: request, isLoadMore: isLoadMore, isRefresh: isRefresh)
                    }
                }
            } catch is CancellationError {
                // 被新请求取消，状态由新请求负责更新。
                return
            } catch {
                guard generation == self.requestGeneration else { return }
                self.handleLoadFailure(error.localizedDescription, request: request, isLoadMore: isLoadMore, isRefresh: isRefresh)
            }
        }
    }

    private func showLoginRequired() {
        isLoadingFirstPage = false
        isLoadingMore = false
        isRefreshing = false
        hasMorePages = false
        items = []
        loadedIDs = []
        let message = NSLocalizedString("登录后才能搜索帖子", tableName: "Search", comment: "")
        let title = NSLocalizedString("去登录", tableName: "Search", comment: "")
        listView.showEmptyMessage(message, action: (title, { [weak self] in self?.openLoginForSearch() }))
    }

    private func openLoginForSearch() {
        let generation = requestGeneration
        LoginWebViewController.open(from: self, onlyAfterLogin: true) { [weak self] in
            guard let self, generation == self.requestGeneration, self.selectedScope == .post else { return }
            self.reloadFirstPageForActiveRequest(isRefresh: false)
        }
    }

    private func handleLoadedPosts(
        _ searchPage: NodeSeekSearchPage,
        page: Int,
        request: SearchRequest,
        isLoadMore: Bool,
        isRefresh: Bool
    ) {
        guard request == activeRequest else { return }
        let posts = searchPage.posts
        if isLoadMore {
            isLoadingMore = false
            appendPosts(posts, page: page)
            listView.hideLoadingMore()
            return
        }

        isLoadingFirstPage = false
        isRefreshing = false
        items = posts.map(item(for:))
        loadedIDs = Set(posts.map(\.id))
        nextPage = 2
        hasMorePages = !posts.isEmpty
        listView.setItems(items)
        listView.hideFirstPageError()
        listView.hideLoadingSkeleton()
        if isRefresh {
            listView.hideRefreshing()
        }
        if posts.isEmpty {
            // 站点对过短、含违规字符或无结果的搜索只返回一句提示，原样展示给用户
            listView.showEmptyMessage(searchPage.notice ?? NSLocalizedString("未找到相关帖子，换个关键词试试", tableName: "Search", comment: ""))
        }
    }

    private func appendPosts(_ posts: [PostSummary], page: Int) {
        guard !posts.isEmpty else {
            hasMorePages = false
            return
        }

        nextPage = page + 1
        var appended = false
        for post in posts where loadedIDs.insert(post.id).inserted {
            items.append(item(for: post))
            appended = true
        }
        if appended {
            listView.setItems(items)
        }
    }

    private func handleLoadFailure(_ message: String, request: SearchRequest, isLoadMore: Bool, isRefresh: Bool) {
        guard request == activeRequest else { return }
        if isLoadMore {
            isLoadingMore = false
            listView.hideLoadingMore()
            showError(message: message)
            return
        }

        isLoadingFirstPage = false
        isRefreshing = false
        if isRefresh {
            listView.hideRefreshing()
            showError(message: message)
        } else {
            listView.hideLoadingSkeleton()
            listView.showFirstPageError(message: message)
        }
    }

    private func item(for post: PostSummary) -> PostListItem {
        PostListItem(post: post, isVisited: visitedStore.isVisited(postID: post.id))
    }

    private func showError(message: String) {
        let alert = UIAlertController(title: NSLocalizedString("错误", tableName: "Search", comment: ""), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("确定", tableName: "Search", comment: ""), style: .default))
        present(alert, animated: true)
    }
}

extension SearchViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigationController, gestureRecognizer === navigationController.interactivePopGestureRecognizer else {
            return true
        }
        // 有上一页且没有正在进行的转场时才允许侧滑，避免 Tab 根页面或转场中误触发
        return navigationController.viewControllers.count > 1
            && navigationController.topViewController === self
            && navigationController.transitionCoordinator == nil
    }
}

extension SearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitSearch()
        return true
    }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        clearResultsForCurrentScope()
        return true
    }
}

extension SearchViewController: PostListViewDelegate {
    func postListView(_ listView: PostListView, didSelectPostAt index: Int) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        visitedStore.markVisited(post: item.post, visitedAt: Date())
        if !item.isVisited {
            items[index] = PostListItem(post: item.post, isVisited: true)
            listView.updateVisitedState(at: index, isVisited: true)
        }

        let route = NodeSeekPostRouteResolver.route(for: item.post.url, baseURL: NodeSeekSite.baseURL)
        let detailViewController = PostDetailRouter.createModule(
            post: item.post,
            page: route?.page ?? 1,
            initialAnchorID: route?.anchorID
        )
        navigationController?.pushViewController(detailViewController, animated: true)
    }

    func postListViewDidRequestRefresh(_ listView: PostListView) {
        reloadFirstPageForActiveRequest(isRefresh: true)
    }

    func postListViewDidRequestFirstPageRetry(_ listView: PostListView) {
        reloadFirstPageForActiveRequest(isRefresh: false)
    }

    func postListView(_ listView: PostListView, didApproachBottomAt index: Int, totalCount: Int) {
        loadMoreIfNeeded(currentIndex: index, totalCount: totalCount)
    }
}

extension SearchViewController: HidesOuterNavigationBar {}
