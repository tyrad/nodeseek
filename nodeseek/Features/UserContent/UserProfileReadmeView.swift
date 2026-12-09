import UIKit

/// 自述接口只提供 Markdown；原生正文无法解析时，沿用编辑器预览的 HTML。
@MainActor
final class UserProfileReadmeView: UIView {
    let body = DetailBlockStack()
    private let markdown: String
    private var renderTask: Task<Void, Never>?

    init(markdown: String) {
        self.markdown = markdown
        super.init(frame: .zero)
        directionalLayoutMargins = .init(top: 13, leading: 16, bottom: 15, trailing: 16)
        body.axis = .vertical
        body.spacing = 8
        body.translatesAutoresizingMaskIntoConstraints = false
        body.onStickerSizeChange = { [weak self] in self?.invalidateAppearance() }
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            body.topAnchor.constraint(equalTo: layoutMarginsGuide.topAnchor),
            body.bottomAnchor.constraint(equalTo: layoutMarginsGuide.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(invalidateAppearance),
                                               name: AppTextSizeSettings.didChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { renderTask?.cancel() }

    @objc private func invalidateAppearance() {
        body.appearance = nil
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = layoutMarginsGuide.layoutFrame.width
        guard window != nil, width > 0 else { return }
        let appearance = DetailTextAppearance(width: width, pointSize: AppTypography.commentBodyFont().pointSize,
                                              scale: traitCollection.displayScale, dark: traitCollection.userInterfaceStyle == .dark)
        guard body.appearance != appearance else { return }
        body.appearance = appearance
        renderTask?.cancel()
        let source = DetailFloorSource(html: "", visibleMarkdown: markdown)
        let request = DetailFloorRequest(id: "readme", version: 0, source: source, appearance: appearance, baseURL: NodeSeekSite.baseURL)
        renderTask = body.renderer.start(request, fallbackHTML: { [markdown] in
            MarkdownPreviewHTMLRenderer.html(from: markdown)
        }) { [weak self] delivered, layout in
            guard let self, !Task.isCancelled, body.appearance == delivered.appearance else { return }
            body.removeAllBlocks()
            switch layout {
            case .native(let blocks): body.append(blocks, to: body, width: width)
            case .webpage(let blocks): body.appendLegacy(blocks, to: body, width: width)
            }
            body.refreshPlayback()
        }
    }
}
