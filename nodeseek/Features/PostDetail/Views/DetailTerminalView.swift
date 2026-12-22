import UIKit

final class DetailTerminalView: UIView {
    private let terminal: RenderedTerminalBlock
    private let onImageTapped: ([URL], Int) -> Void
    private let onImageLoaded: (CGSize) -> Void
    private let imageView = UIImageView()
    private let openButton = UIButton(type: .custom)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retryButton = UIButton(type: .system)
    private var task: Task<Void, Never>?
    private(set) var snapshot: TerminalSnapshot?
    private var failed = false

    init(terminal: RenderedTerminalBlock, onImageTapped: @escaping ([URL], Int) -> Void, onImageLoaded: @escaping (CGSize) -> Void) {
        self.terminal = terminal
        self.onImageTapped = onImageTapped
        self.onImageLoaded = onImageLoaded
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 8
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFit
        DetailImageDimmingView.install(on: imageView)
        imageView.accessibilityIdentifier = "detail-terminal-image"
        openButton.accessibilityIdentifier = "detail-terminal-open-report"
        openButton.accessibilityLabel = AppL10n.text("放大图片")
        openButton.isEnabled = false
        openButton.addTarget(self, action: #selector(openReport), for: .touchUpInside)
        statusLabel.font = AppTypography.font(.caption1)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        statusLabel.isAccessibilityElement = false
        statusLabel.text = AppL10n.text("正在生成报告图片…")
        retryButton.setTitle(AppL10n.text("重试"), for: .normal)
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        [imageView, statusLabel, spinner, openButton, retryButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        openButton.frame = bounds
        imageView.frame = bounds
        statusLabel.frame = CGRect(x: 12, y: max(0, bounds.height - 42), width: max(0, bounds.width - 24), height: 40)
        spinner.center = imageView.center
        retryButton.frame = CGRect(x: (bounds.width - 80) / 2, y: max(0, imageView.bounds.midY - 22), width: 80, height: 44)
        startIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { task?.cancel(); task = nil }
        else { startIfNeeded() }
    }

    static func previewPixelSide(for page: TerminalSnapshot.Page, pixelWidth: CGFloat) -> Int {
        // ImageIO 按最长边采样。先保证长报告的文字有足够的横向像素，再用总像素限制解码开销。
        let aspect = max(1, page.height / page.width)
        let requestedSide = ceil(max(640, pixelWidth) * aspect)
        let budgetSide = floor(sqrt(6_000_000 * aspect))
        return Int(min(requestedSide, budgetSide, max(page.width, page.height)))
    }

    private func startIfNeeded() {
        guard window != nil, bounds.width > 0, task == nil, snapshot == nil, !failed else { return }
        spinner.startAnimating()
        task = Task { [weak self, terminal] in
            guard let host = self else { return }
            do {
                let result = try await TerminalSnapshotRenderer.shared.render(terminal, in: host)
                try Task.checkCancellation()
                guard let first = result.pages.first else { return }
                let pixelWidth = host.bounds.width * host.traitCollection.displayScale
                let side = Self.previewPixelSide(for: first, pixelWidth: pixelWidth)
                let image = try await TerminalThumbnailCache.shared.thumbnail(for: first.url, maxPixelSize: side)
                try Task.checkCancellation()
                host.snapshot = result
                host.imageView.image = UIImage(cgImage: image)
                host.openButton.isEnabled = true
                host.statusLabel.text = nil
                host.onImageLoaded(CGSize(width: first.width, height: first.height))
                host.spinner.stopAnimating()
                host.task = nil
            } catch is CancellationError {
                // 离屏或切栏时取消等待，重新出现后按需读取缓存或重新生成。
            } catch {
                guard !Task.isCancelled else { return }
                host.failed = true
                host.statusLabel.text = error.localizedDescription
                host.retryButton.isHidden = false
                host.spinner.stopAnimating()
                host.task = nil
            }
        }
    }

    @objc private func retry() {
        failed = false
        retryButton.isHidden = true
        statusLabel.text = AppL10n.text("正在生成报告图片…")
        startIfNeeded()
    }

    @objc private func openReport() {
        guard let snapshot else { return }
        if let url = snapshot.pages.first?.url {
            DetailPhotoTransitionAnchor.record(imageView: imageView, url: url)
        }
        onImageTapped(snapshot.pages.map(\.url), 0)
    }
}

extension DetailTerminalView: DetailPhotoThumbnailSource {
    var detailPhotoThumbnailURL: URL? { snapshot?.pages.first?.url }
    var detailPhotoThumbnailView: UIImageView { imageView }
}
