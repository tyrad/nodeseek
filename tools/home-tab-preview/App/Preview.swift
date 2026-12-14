import UIKit
import TabStripKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class PreviewScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: ComparisonPage())
        self.window = window
        window.makeKeyAndVisible()
    }
}

private final class ComparisonPage: UIViewController {
    private static let categoryKeys = [
        "all", "daily", "tech", "info", "review", "trade", "carpool", "promotion",
        "life", "dev", "photo", "expose", "inside", "meaningless", "sandbox", "award"
    ]

    private static func makeStrip(sliding: Bool, identifier: String) -> TabStrip {
        let items = categoryKeys.map { key in
            TabStrip.Item(id: key, title: NSLocalizedString(key, comment: ""),
                          accessibilityIdentifier: "\(identifier).\(key)")
        }
        return TabStrip(items: items, selectedID: "all", indicatorStyle: sliding ? .sliding : .fixed)
    }

    private let current = makeStrip(sliding: false, identifier: "current")
    private let proposed = makeStrip(sliding: true, identifier: "animated")

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("page.title", comment: "")
        view.backgroundColor = .systemBackground
        let safe = view.safeAreaLayoutGuide
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        for (key, strip) in [("baseline", current), ("animated", proposed)] {
            let heading = UILabel()
            heading.text = NSLocalizedString(key, comment: "")
            heading.font = .preferredFont(forTextStyle: .headline)
            heading.adjustsFontForContentSizeCategory = true
            heading.numberOfLines = 0
            heading.accessibilityTraits.insert(.header)
            let inset = UIStackView(arrangedSubviews: [heading])
            inset.isLayoutMarginsRelativeArrangement = true
            inset.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
            stack.addArrangedSubview(inset)
            stack.addArrangedSubview(strip)
            stack.setCustomSpacing(28, after: strip)
            strip.onTap = { [weak self] id in
                self?.current.select(id: id)
                self?.proposed.select(id: id)
            }
        }
    }
}
