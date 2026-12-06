import UIKit

final class ReplyPreviewViewController: UIViewController {
    private let markdown: String
    private let baseURL: URL

    init(markdown: String, baseURL: URL) {
        self.markdown = markdown
        self.baseURL = baseURL
        super.init(nibName: nil, bundle: nil)
        title = DetailListStrings.text("reply-preview")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let preview = DetailFloorPreviewScrollView()
        preview.configureHeader = { floor in
            floor.configureHeader(title: nil, requiredLevel: nil, name: "", badges: [], time: nil, floor: nil)
            floor.configureAuthor(name: "", avatarURL: nil, profileURL: nil) { _ in }
        }
        preview.loadContent = DetailFloorPreviewScrollView.background { [markdown, baseURL] width in
            let html = MarkdownPreviewHTMLRenderer.html(from: markdown) { NodeSeekStickerLibrary.urlsByToken[$0] }
            return PostDetailViewController.makeRenderedContent(html: html, baseURL: baseURL,
                                                               maxImageWidth: width, showsSignature: false)
        }
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            preview.topAnchor.constraint(equalTo: safeArea.topAnchor),
            preview.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor)
        ])
    }
}
