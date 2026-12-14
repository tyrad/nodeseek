//
//  HotListViewController.swift
//  nodeseek
//

import UIKit
import TabStripKit

/// 热榜：导航栏放实时 / 日榜 / 周榜三个 tab，下方三个独立列表左右滑动切换，与首页分类一致。
final class HotListViewController: UIViewController, TabReselectHandling {
    var onSelectPost: ((PostSummary) -> Void)? {
        didSet { pages.values.forEach { $0.onSelectPost = onSelectPost } }
    }

    private let repository: HotListRepository
    private let settings: HotListSourceSettings
    private var kinds: [HotListKind]
    private var pages: [HotListKind: HotListPageViewController] = [:]
    private let tabs = TabStrip.navigationTitle(items: [])
    private lazy var pager = TabPager<HotListKind> { [weak self] in self?.pages[$0] }
    var selectedKind: HotListKind { pager.selectedID ?? kinds.first ?? .realtime }
    var isTransitioning: Bool { pager.isTransitioning }
    private let backGestureEdge = PagingBackGestureEdge()

    init(
        repository: HotListRepository = HotListService.shared,
        settings: HotListSourceSettings = .shared,
        visitedStore: VisitedPostStoreProtocol = VisitedPostStore.shared
    ) {
        self.repository = repository
        self.settings = settings
        kinds = settings.kindOrder
        super.init(nibName: nil, bundle: nil)
        title = HotListL10n.text("热榜")
        for kind in kinds {
            pages[kind] = HotListPageViewController(kind: kind, repository: repository, visitedStore: visitedStore)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        setupTabs()
        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "slider.horizontal.3"),
            style: .plain,
            target: self,
            action: #selector(settingsTapped)
        )
        settingsItem.accessibilityLabel = HotListL10n.text("热榜设置")
        settingsItem.accessibilityIdentifier = "hot-list-settings-button"
        navigationItem.rightBarButtonItem = settingsItem
        setupPages()
        NotificationCenter.default.addObserver(
            self, selector: #selector(kindOrderChanged),
            name: HotListSourceSettings.orderDidChangeNotification, object: settings
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let nav = navigationController, nav.topViewController === self, nav.viewControllers.count > 1 {
            backGestureEdge.install(over: pager.view)
        }
    }

    func handleTabReselect() {
        guard !isTransitioning else { return }
        pages[selectedKind]?.scrollToTop()
    }

    func page(for kind: HotListKind) -> HotListPageViewController? {
        pages[kind]
    }

    func select(_ kind: HotListKind, animated: Bool = true) {
        pager.select(kind, animated: animated)
    }

    // MARK: - Setup

    private func setupTabs() {
        tabs.onTap = { [weak self] id in
            guard let kind = HotListKind(rawValue: id) else { return }
            self?.select(kind)
        }
        pager.onSelectionChanged = { [weak self] kind in
            guard let self else { return }
            tabs.select(id: kind.rawValue)
            backGestureEdge.isHidden = kind != kinds.first
        }
        pager.onReselect = { [weak self] _ in self?.handleTabReselect() }
        navigationItem.titleView = tabs
    }

    private func setupPages() {
        addChild(pager)
        pager.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pager.view)
        NSLayoutConstraint.activate([
            pager.view.topAnchor.constraint(equalTo: view.topAnchor),
            pager.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            pager.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            pager.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        pager.didMove(toParent: self)
        updateTabs()
    }

    private func updateTabs() {
        let items = kinds.map {
            TabStrip.Item(id: $0.rawValue, title: $0.tabTitle, accessibilityIdentifier: "hot-list-tab-\($0.rawValue)")
        }
        pager.setPages(kinds, selected: selectedKind)
        tabs.setItems(items, selectedID: selectedKind.rawValue)
        backGestureEdge.isHidden = selectedKind != kinds.first
    }

    /// 设置页调整顺序后立即生效；当前看的榜单保持不变，列表数据和滚动位置都保留。
    @objc private func kindOrderChanged() {
        kinds = settings.kindOrder
        updateTabs()
    }

    @objc private func settingsTapped() {
        navigationController?.pushViewController(HotListSettingsViewController(repository: repository, settings: settings), animated: true)
    }
}
