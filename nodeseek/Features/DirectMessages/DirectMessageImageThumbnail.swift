import Kingfisher
import UIKit

final class DirectMessageImageThumbnail: UIButton {
    private let imageURL: URL
    private var loadTask: Task<Void, Never>?
    private var didFinishLoading = false
    private let preview = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(url: URL, alt: String) {
        self.imageURL = url
        super.init(frame: .zero)
        accessibilityLabel = alt.isEmpty ? DirectMessageL10n.text("查看图片") : alt
        accessibilityIdentifier = "direct-message-image"
        backgroundColor = .tertiarySystemFill
        clipsToBounds = true
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        updateBorderColor()

        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.contentMode = .center
        preview.tintColor = .tertiaryLabel
        preview.isUserInteractionEnabled = false
        addSubview(preview)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        addSubview(spinner)

        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.bottomAnchor.constraint(equalTo: bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateBorderColor()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            loadTask?.cancel()
            loadTask = nil
            spinner.stopAnimating()
        } else if !didFinishLoading, loadTask == nil {
            loadImage()
        }
    }

    private func loadImage() {
        let url = imageURL
        if let image = DirectMessageImageLoader.cachedThumbnail(url) {
            show(image, animated: false)
            return
        }
        preview.image = nil
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            let image = try? await DirectMessageImageLoader.thumbnail(url)
            guard !Task.isCancelled, let self else { return }
            self.loadTask = nil
            self.spinner.stopAnimating()
            guard let image else {
                self.showFailure()
                return
            }
            self.show(image, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private func show(_ image: UIImage, animated: Bool) {
        didFinishLoading = true
        spinner.stopAnimating()
        preview.contentMode = .scaleAspectFill
        preview.image = image
        guard animated else {
            preview.alpha = 1
            return
        }
        preview.alpha = 0
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.preview.alpha = 1
        }
    }

    private func showFailure() {
        preview.contentMode = .center
        preview.image = UIImage(
            systemName: "photo.badge.exclamationmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        )
        preview.alpha = 1
    }

    private func updateBorderColor() {
        layer.borderColor = UIColor.separator.withAlphaComponent(0.28).resolvedColor(with: traitCollection).cgColor
    }
}

/// 私信图片统一走 Kingfisher：分块下载、内存与磁盘缓存、同址请求合并都交给它。
/// 这里只补私信特有的约束：只走 HTTPS、不带 Cookie、单张不超过 20MB。
nonisolated enum DirectMessageImageLoader {
    enum Failure: Error, Equatable {
        case invalidResponse
    }

    static let maximumBytes = 20 * 1024 * 1024
    /// 气泡缩略图按 640px 解码，和之前的上限一致。
    static let thumbnailProcessor = DownsamplingImageProcessor(size: CGSize(width: 640, height: 640))
    static let downloader: ImageDownloader = makeDownloader()

    static func makeDownloader(
        configuration: URLSessionConfiguration = .ephemeral,
        maximumBytes: Int = maximumBytes
    ) -> ImageDownloader {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        // 缓存由 Kingfisher 自己管理，系统 URLCache 不再重复存一份。
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 20
        return GuardedDownloader(configuration: configuration, maximumBytes: maximumBytes)
    }

    static func thumbnail(
        _ url: URL, downloader: ImageDownloader = downloader, cache: ImageCache = .default
    ) async throws -> UIImage {
        guard isAllowed(url) else { throw Failure.invalidResponse }
        let options = requestOptions(downloader: downloader) + [
            .targetCache(cache), .processor(thumbnailProcessor), .backgroundDecode
        ]
        return try await KingfisherManager.shared.retrieveImage(with: Source.network(url), options: options).image
    }

    /// 已在内存里的缩略图同步取出，滚动复用时不闪转圈。
    static func cachedThumbnail(_ url: URL, cache: ImageCache = .default) -> UIImage? {
        cache.retrieveImageInMemoryCache(
            forKey: url.cacheKey, options: KingfisherParsedOptionsInfo([.processor(thumbnailProcessor)])
        )
    }

    /// 上传成功后用本地已有的图填缓存，自己发出的图片不必再从图床下载一遍。
    static func seedThumbnail(_ image: UIImage, for url: URL, cache: ImageCache = .default) {
        guard isAllowed(url) else { return }
        cache.store(image, forKey: url.cacheKey, processorIdentifier: thumbnailProcessor.identifier)
    }

    @MainActor
    static func photo(_ url: URL) async -> DetailPhotoBrowserPresenter.RemotePhoto? {
        guard let data = try? await original(url), !Task.isCancelled else { return nil }
        let decoded = await Task.detached(priority: .userInitiated) {
            ImageRenderer.limitedImage(data: data, mimeType: nil, maxPixelSize: 2048)
        }.value
        guard let image = decoded, !Task.isCancelled else {
            return nil
        }
        let mimeType = mimeType(of: data)
        let original = DetailOriginalFilePayload(
            data: data,
            mimeType: mimeType,
            suggestedFileExtension: DetailImageLoader.suggestedFileExtension(for: url, mimeType: mimeType)
        )
        return .init(image: image, original: original)
    }

    /// 看大图和保存原图需要原始字节，直接用同一个下载器取，不经缩略图缓存。
    static func original(_ url: URL, downloader: ImageDownloader = downloader) async throws -> Data {
        guard isAllowed(url) else { throw Failure.invalidResponse }
        return try await downloader.downloadImage(with: url, options: requestOptions(downloader: downloader)).originalData
    }

    private static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil
    }

    private static func requestOptions(downloader: ImageDownloader) -> KingfisherOptionsInfo {
        [.downloader(downloader), .requestModifier(requestModifier), .redirectHandler(redirectHandler)]
    }

    private static let requestModifier = AnyModifier { request in
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    /// 重定向到非 HTTPS 时不跟随，3xx 响应随后会被响应检查拒绝。
    private static let redirectHandler = AnyRedirectHandler { _, _, request, completion in
        guard request.url?.scheme?.lowercased() == "https" else {
            completion(nil)
            return
        }
        var request = request
        request.httpShouldHandleCookies = false
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        completion(request)
    }

    private static func mimeType(of data: Data) -> String? {
        switch data.kf.imageFormat {
        case .JPEG: return "image/jpeg"
        case .PNG: return "image/png"
        case .GIF: return "image/gif"
        default: return nil
        }
    }

    /// Kingfisher 的代理是弱引用，用子类持有它，避免检查被提前释放。
    private final class GuardedDownloader: ImageDownloader, @unchecked Sendable {
        private let responseGuard: ResponseGuard

        init(configuration: URLSessionConfiguration, maximumBytes: Int) {
            responseGuard = ResponseGuard(maximumBytes: maximumBytes)
            super.init(name: "direct-message")
            sessionConfiguration = configuration
            delegate = responseGuard
        }
    }

    private final class ResponseGuard: ImageDownloaderDelegate, Sendable {
        private let maximumBytes: Int

        init(maximumBytes: Int) {
            self.maximumBytes = maximumBytes
        }

        /// 收到响应头时先拦截：非 2xx、非 HTTPS，或声明的长度超限，都不再接收正文。
        func imageDownloader(
            _ downloader: ImageDownloader, didReceive response: URLResponse
        ) async -> URLSession.ResponseDisposition {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https",
                  http.expectedContentLength <= Int64(maximumBytes) else { return .cancel }
            return .allow
        }

        /// 没有 Content-Length 的响应只能下完再查，超限就不解码。
        func imageDownloader(_ downloader: ImageDownloader, didDownload data: Data, for url: URL) -> Data? {
            data.isEmpty || data.count > maximumBytes ? nil : data
        }
    }
}
