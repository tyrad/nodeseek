//
//  DetailPhotoBrowserPresenter.swift
//  nodeseek
//
//  Created by Codex on 2026/4/30.
//

import JXPhotoBrowser
import Photos
import UIKit

final class DetailPhotoBrowserPresenter: NSObject, JXPhotoBrowserDelegate {
    struct RemotePhoto {
        let image: UIImage
        let original: DetailOriginalFilePayload
    }

    private let imageURLs: [URL]
    private let localImage: UIImage?
    private let loadRemotePhoto: ((URL) async -> RemotePhoto?)?
    private var remotePhoto: (url: URL, value: RemotePhoto)?
    private weak var sourceRoot: UIView?
    private weak var anchorView: UIImageView?
    private var anchorURL: URL?
    private weak var hiddenThumbnail: UIImageView?

    init(
        imageURLs: [URL],
        sourceRoot: UIView? = nil,
        anchorView: UIImageView? = nil,
        anchorURL: URL? = nil,
        loadRemotePhoto: ((URL) async -> RemotePhoto?)? = nil
    ) {
        self.imageURLs = imageURLs
        self.localImage = nil
        self.sourceRoot = sourceRoot
        self.anchorView = anchorView
        self.anchorURL = anchorURL
        self.loadRemotePhoto = loadRemotePhoto
        super.init()
    }

    init(localImage: UIImage) {
        self.imageURLs = []
        self.localImage = localImage
        self.loadRemotePhoto = nil
        super.init()
    }

    func present(from viewController: UIViewController, initialIndex: Int) {
        let count = localImage == nil ? imageURLs.count : 1
        guard count > 0 else { return }

        sourceRoot = viewController.view
        if localImage == nil, let anchor = DetailPhotoTransitionAnchor.take() {
            anchorView = anchor.imageView
            anchorURL = anchor.url
        }

        let browser = DetailPhotoBrowserController()
        browser.register(DetailPhotoCell.self, forReuseIdentifier: DetailPhotoCell.identifier)
        browser.photoPresenter = self
        browser.initialIndex = min(max(initialIndex, 0), count - 1)
        // 源图还在屏幕上就从它缩放进出；不在屏幕上或开启减少动态效果时直接淡入淡出。
        browser.transitionType = canZoom(at: browser.initialIndex) ? .zoom : .fade
        browser.isLoopingEnabled = false
        browser.prepareForDismiss = { [weak self, weak browser] in
            guard let self, let browser else { return }
            self.applyDismissTransition(on: browser)
        }
        browser.onDidLeave = { [weak self] in
            self?.restoreHiddenThumbnail()
        }
        if localImage == nil {
            browser.addOverlay(JXPageIndicatorOverlay())
            let actionOverlay = DetailPhotoActionOverlay()
            actionOverlay.onTap = { [weak self] browser, sourceView in
                self?.presentActionMenu(from: browser, sourceView: sourceView)
            }
            browser.addOverlay(actionOverlay)
        }

        browser.present(from: viewController)
    }

    func numberOfItems(in browser: JXPhotoBrowserViewController) -> Int {
        localImage == nil ? imageURLs.count : 1
    }

    func photoBrowser(
        _ browser: JXPhotoBrowserViewController,
        cellForItemAt index: Int,
        at indexPath: IndexPath
    ) -> JXPhotoBrowserAnyCell {
        let cell = browser.dequeueReusableCell(
            withReuseIdentifier: DetailPhotoCell.identifier,
            for: indexPath
        ) as! DetailPhotoCell
        cell.onLongPress = { [weak self, weak browser] sourceView, point in
            guard let self, let browser, localImage == nil else { return }
            let anchor = CGRect(origin: point, size: CGSize(width: 1, height: 1))
            presentActionMenu(from: browser, sourceView: sourceView, sourceRect: anchor)
        }
        return cell
    }

    func photoBrowser(_ browser: JXPhotoBrowserViewController, willDisplay cell: JXPhotoBrowserAnyCell, at index: Int) {
        guard let photoCell = cell as? JXZoomImageCell else { return }
        DetailImageDimmingView.install(on: photoCell.imageView)
        if let localImage {
            photoCell.imageView.image = localImage
            photoCell.setNeedsLayout()
            return
        }
        let imageURL = imageURLs[index]
        let requestKey = imageURL.absoluteString
        // 先放详情里已经显示的图，缩放结束时目标位置才有内容，清晰图随后替换。
        photoCell.imageView.image = thumbnail(at: index)?.image
        photoCell.imageView.accessibilityIdentifier = requestKey
        photoCell.setNeedsLayout()
        if let loadRemotePhoto, let cell = photoCell as? DetailPhotoCell {
            if let remotePhoto, remotePhoto.url == imageURL {
                cell.imageView.image = remotePhoto.value.image
                cell.setNeedsLayout()
                return
            }
            cell.loadTask = Task { [weak self, weak cell] in
                let photo = await loadRemotePhoto(imageURL)
                guard !Task.isCancelled, let self, let cell,
                      cell.imageView.accessibilityIdentifier == requestKey else { return }
                remotePhoto = photo.map { (imageURL, $0) }
                cell.imageView.image = photo?.image ?? DetailImageFallback.image
                cell.setNeedsLayout()
            }
            return
        }
        ImageLoad.url(imageURL).toDetailPreview().load { [weak photoCell] image in
            DispatchQueue.main.async {
                guard let photoCell else { return }
                guard photoCell.imageView.accessibilityIdentifier == requestKey else { return }
                photoCell.imageView.image = image
                photoCell.setNeedsLayout()
            }
        }
    }

    func photoBrowser(_ browser: JXPhotoBrowserViewController, didEndDisplaying cell: JXPhotoBrowserAnyCell, at index: Int) {
        guard let photoCell = cell as? JXZoomImageCell else { return }
        (cell as? DetailPhotoCell)?.loadTask?.cancel()
        photoCell.imageView.accessibilityIdentifier = nil
        photoCell.imageView.image = nil
    }

    func photoBrowser(_ browser: JXPhotoBrowserViewController, thumbnailViewAt index: Int) -> UIView? {
        thumbnail(at: index)
    }

    func photoBrowser(_ browser: JXPhotoBrowserViewController, setThumbnailHidden hidden: Bool, at index: Int) {
        guard let thumbnail = thumbnail(at: index) else {
            if !hidden {
                restoreHiddenThumbnail()
            }
            return
        }
        if hiddenThumbnail !== thumbnail {
            hiddenThumbnail?.isHidden = false
        }
        thumbnail.isHidden = hidden
        hiddenThumbnail = hidden ? thumbnail : nil
    }

    func applyDismissTransition(
        on browser: JXPhotoBrowserViewController,
        reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled
    ) {
        let zoom = canZoom(at: browser.pageIndex, reduceMotion: reduceMotion)
        browser.transitionType = zoom ? .zoom : .fade
        // 淡出不会把源图显示回来，先恢复，避免列表里留下一个空洞。
        if !zoom {
            restoreHiddenThumbnail()
        }
    }

    private func canZoom(at index: Int, reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) -> Bool {
        !reduceMotion && thumbnail(at: index) != nil
    }

    private func thumbnail(at index: Int) -> UIImageView? {
        guard imageURLs.indices.contains(index) else { return nil }
        return DetailPhotoThumbnailFinder.thumbnail(
            matching: imageURLs[index],
            in: sourceRoot,
            anchorView: anchorView,
            anchorURL: anchorURL
        )
    }

    private func restoreHiddenThumbnail() {
        hiddenThumbnail?.isHidden = false
        hiddenThumbnail = nil
    }

    private func presentActionMenu(
        from browser: JXPhotoBrowserViewController,
        sourceView: UIView,
        sourceRect: CGRect? = nil
    ) {
        guard browser.presentedViewController == nil else { return }
        guard imageURLs.indices.contains(browser.pageIndex) else {
            showMessage("当前图片无效", in: browser)
            return
        }

        let anchor = sourceRect ?? sourceView.bounds
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: NSLocalizedString("分享图片", comment: "Photo browser action"), style: .default) { [weak self, weak browser, weak sourceView] _ in
            guard let self, let browser, let sourceView else { return }
            self.shareCurrentImage(from: browser, sourceView: sourceView, sourceRect: anchor)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("保存到相册", comment: "Photo browser action"), style: .default) { [weak self, weak browser] _ in
            guard let self, let browser else { return }
            self.saveCurrentImage(from: browser)
        })
        alert.addAction(UIAlertAction(title: AccountsL10n.text("取消"), style: .cancel))
        alert.popoverPresentationController?.sourceView = sourceView
        alert.popoverPresentationController?.sourceRect = anchor
        browser.present(alert, animated: true)
    }

    private func shareCurrentImage(from browser: JXPhotoBrowserViewController, sourceView: UIView, sourceRect: CGRect) {
        guard imageURLs.indices.contains(browser.pageIndex) else {
            showMessage("当前图片无效", in: browser)
            return
        }

        let imageURL = imageURLs[browser.pageIndex]
        loadOriginal(imageURL) { [weak self, weak browser, weak sourceView] payload in
            guard let self, let browser, let sourceView else { return }
            guard let payload else {
                showMessage("图片加载失败，暂时无法操作", in: browser)
                return
            }
            let index = browser.pageIndex
            // 原图可能有几十 MB，写临时文件放到后台，写完再回主线程弹出分享面板。
            DispatchQueue.global(qos: .userInitiated).async {
                let fileURL = try? Self.writeTemporaryShareFile(payload: payload, index: index)
                DispatchQueue.main.async {
                    // 写文件期间大图浏览器可能已关闭，此时不再弹出。
                    guard browser.viewIfLoaded?.window != nil else { return }
                    guard let fileURL else {
                        self.showMessage("分享失败", in: browser)
                        return
                    }
                    let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
                    activity.popoverPresentationController?.sourceView = sourceView
                    activity.popoverPresentationController?.sourceRect = sourceRect
                    browser.present(activity, animated: true)
                }
            }
        }
    }

    private func saveCurrentImage(from browser: JXPhotoBrowserViewController) {
        guard imageURLs.indices.contains(browser.pageIndex) else {
            showMessage("当前图片无效", in: browser)
            return
        }

        let imageURL = imageURLs[browser.pageIndex]
        loadOriginal(imageURL) { [weak self, weak browser] payload in
            guard let self, let browser else { return }
            if let payload {
                saveToPhotoLibrary(payload: payload, browser: browser)
            } else {
                showMessage("图片加载失败，暂时无法操作", in: browser)
            }
        }
    }

    private func loadOriginal(_ url: URL, completion: @escaping (DetailOriginalFilePayload?) -> Void) {
        if let loadRemotePhoto {
            if let remotePhoto, remotePhoto.url == url {
                completion(remotePhoto.value.original)
            } else {
                Task { [weak self] in
                    guard let self else { return }
                    let photo = await loadRemotePhoto(url)
                    remotePhoto = photo.map { (url, $0) }
                    completion(photo?.original)
                }
            }
            return
        }
        ImageLoad.url(url).toOriginalPayload().load { result in
            DispatchQueue.main.async {
                completion(try? result.get())
            }
        }
    }

    private nonisolated static func writeTemporaryShareFile(payload: DetailOriginalFilePayload, index: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NodeSeekSharedImages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("nodeseek-image-\(index).\(payload.suggestedFileExtension)")
        try payload.data.write(to: fileURL, options: [.atomic])
        return fileURL
    }

    private func saveToPhotoLibrary(payload: DetailOriginalFilePayload, browser: JXPhotoBrowserViewController) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self, weak browser] status in
            guard let self, let browser else { return }
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self.showMessage("保存失败", in: browser)
                }
                return
            }

            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: payload.data, options: nil)
            } completionHandler: { [weak self, weak browser] success, _ in
                DispatchQueue.main.async {
                    guard let self, let browser else { return }
                    self.showMessage(success ? "已保存到相册" : "保存失败", in: browser)
                }
            }
        }
    }

    private func showMessage(_ message: String, in browser: JXPhotoBrowserViewController) {
        let alert = UIAlertController(title: nil, message: NSLocalizedString(message, comment: "Photo browser status"), preferredStyle: .alert)
        browser.present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak alert] in
            alert?.dismiss(animated: true)
        }
    }
}

final class DetailPhotoCell: JXZoomImageCell {
    static let identifier = "DetailPhotoCell"
    var onLongPress: ((UIView, CGPoint) -> Void)?
    var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(imagePressed(_:)))
        imageView.isUserInteractionEnabled = true
        imageView.addGestureRecognizer(longPress)
        singleTapGesture.require(toFail: longPress)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func imagePressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onLongPress?(imageView, gesture.location(in: imageView))
    }

    // 原图可能在已放大时才到，库此时不重排，借布局时机一并刷新放大上限。
    override func layoutSubviews() {
        super.layoutSubviews()
        updateMaximumZoomScale()
    }

    override func adjustImageViewFrame() {
        super.adjustImageViewFrame()
        updateMaximumZoomScale()
    }

    /// 库固定最多放大 3 倍，宽幅测评图仍看不清字。按原图分辨率放宽上限。
    private func updateMaximumZoomScale() {
        let range = DetailPhotoDoubleTapZoom.maximumScaleRange
        guard let image = imageView.image else {
            scrollView.maximumZoomScale = range.lowerBound
            return
        }
        // imageView.bounds 不含缩放变换，是未放大时的显示宽度。
        let limit = DetailPhotoDoubleTapZoom.maximumScale(
            imagePixelWidth: image.size.width * image.scale,
            displayWidth: imageView.bounds.width
        )
        // 不低于当前倍数，避免把已放大的内容弹回；捏合超出上限回弹时也不跟着抬高。
        let current = min(scrollView.zoomScale, scrollView.maximumZoomScale)
        scrollView.maximumZoomScale = max(limit, current)
    }

    /// 库的双击在未缩放时只在「完整显示」和「铺满屏幕」间切换。
    /// 比例接近屏幕的图两者几乎一样大，双击像没反应；比屏幕宽的图铺满高度也只放大一点，测评图的字仍偏小。
    /// 这两类改为以点击处为中心放大到便于阅读的倍数，长图仍按库的方式铺满宽度。
    override func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        let isInitialScale = abs(scrollView.zoomScale - scrollView.minimumZoomScale) < 0.01
        guard isInitialScale else {
            super.handleDoubleTap(gesture)
            return
        }
        // 库会先切换铺满状态再检查图片，图未到时双击会让原图到达后直接铺满裁切，这里直接忽略。
        guard let imageSize = imageView.image?.size, imageSize.width > 0, imageSize.height > 0 else { return }
        guard DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: imageSize, containerSize: scrollView.bounds.size) else {
            super.handleDoubleTap(gesture)
            // 长图在完整显示和铺满宽度间切换后显示宽度变了，上限随之更新。
            updateMaximumZoomScale()
            return
        }
        // imageView 与缩放容器同尺寸，在它上面取的点可直接用作缩放坐标。
        let rect = DetailPhotoDoubleTapZoom.zoomRect(
            center: gesture.location(in: imageView),
            containerSize: scrollView.bounds.size,
            scale: min(DetailPhotoDoubleTapZoom.scale, scrollView.maximumZoomScale)
        )
        scrollView.zoom(to: rect, animated: true)
    }
}

enum DetailPhotoDoubleTapZoom {
    /// 测评报告图完整显示时字约 7pt，放大 2.5 倍接近正文字号。
    static let scale: CGFloat = 2.5
    /// 长图铺满宽度比完整显示大不到这个倍数时，切换效果不明显。
    static let minimumFillGain: CGFloat = 1.5
    static let maximumScaleRange: ClosedRange<CGFloat> = 4...8

    /// 能放大到原图一个像素占一个点（字号接近电脑上原样查看），小图至少 4 倍，超大图不超过 8 倍。
    static func maximumScale(imagePixelWidth: CGFloat, displayWidth: CGFloat) -> CGFloat {
        guard imagePixelWidth > 0, displayWidth > 0 else { return maximumScaleRange.lowerBound }
        let native = imagePixelWidth / displayWidth
        return min(max(native, maximumScaleRange.lowerBound), maximumScaleRange.upperBound)
    }

    static func needsPointZoom(imageSize: CGSize, containerSize: CGSize) -> Bool {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else { return false }
        let widthScale = containerSize.width / imageSize.width
        let heightScale = containerSize.height / imageSize.height
        // 宽度先占满说明图比屏幕宽，铺满只会按高度放大，不利于看字。
        if widthScale <= heightScale { return true }
        return widthScale / heightScale < minimumFillGain
    }

    static func zoomRect(center: CGPoint, containerSize: CGSize, scale: CGFloat) -> CGRect {
        let size = CGSize(width: containerSize.width / scale, height: containerSize.height / scale)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
}
