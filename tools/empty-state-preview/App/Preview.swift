import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class PreviewScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: PreviewPage())
        self.window = window
        window.makeKeyAndVisible()
    }
}

private func text(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

final class PreviewPage: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = text("page")
        view.backgroundColor = .systemGroupedBackground
        navigationController?.navigationBar.tintColor = .label
        let theme = UIBarButtonItem(image: UIImage(systemName: "circle.lefthalf.filled"), style: .plain,
                                    target: self, action: #selector(changeTheme))
        theme.accessibilityLabel = text("theme")
        let size = UIBarButtonItem(image: UIImage(systemName: "textformat.size"), style: .plain,
                                   target: self, action: #selector(changeSize))
        size.accessibilityLabel = text("font")
        navigationItem.rightBarButtonItems = [theme, size]

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let safe = view.safeAreaLayoutGuide
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 10
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(list)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])

        func example(_ name: String, height: CGFloat, offset: CGFloat = 0, _ state: EmptyStateView) {
            let header = UILabel()
            header.text = text(name)
            header.textColor = .secondaryLabel
            header.font = AppTypography.preferredFont(forTextStyle: .subheadline)
            header.accessibilityTraits.insert(.header)
            let heading = UIStackView(arrangedSubviews: [header])
            heading.isLayoutMarginsRelativeArrangement = true
            heading.directionalLayoutMargins = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
            list.addArrangedSubview(heading)

            state.verticalOffset = offset
            state.backgroundColor = .secondarySystemGroupedBackground
            state.layer.cornerRadius = 22
            state.layer.cornerCurve = .continuous
            state.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            list.addArrangedSubview(state)
            list.setCustomSpacing(22, after: state)
        }

        example("search", height: 144, offset: -40, EmptyStateView(message: text("noResults")))
        example("messages", height: 158, EmptyStateView(
            symbol: "bubble.left.and.bubble.right.fill", title: text("noMessages")
        ))
        let add = UIAction(title: text("add"), image: UIImage(systemName: "plus")) { [weak self] action in
            self?.previewAction(action.title)
        }
        example("monitor", height: 300, offset: -40, EmptyStateView(
            symbol: "server.rack", title: text("noMonitor"), message: text("monitorHint"), action: add
        ))
        example("favorites", height: 206, offset: -24, EmptyStateView(
            symbol: "star", title: text("noFavorites"), message: text("favoriteHint")
        ))
        let importPosts = UIAction(title: text("import")) { [weak self] action in
            self?.previewAction(action.title)
        }
        example("folder", height: 196, offset: 12, EmptyStateView(
            symbol: "folder", title: text("noPosts"), action: importPosts, actionStyle: .secondary
        ))
    }

    private func previewAction(_ title: String) {
        let alert = UIAlertController(title: title, message: text("demo"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: text("done"), style: .default))
        present(alert, animated: true)
    }

    @objc private func changeTheme() {
        navigationController?.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle == .dark ? .light : .dark
    }

    @objc private func changeSize() {
        let settings = AppTextSizeSettings.shared
        settings.setPointOffset(settings.pointOffset == 0 ? AppTextSizeSettings.maximumPointOffset : 0)
    }
}
