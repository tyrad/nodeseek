import JXPhotoBrowser
import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class DetailPhotoTransitionTests: XCTestCase {
    func testVisibleGalleryCanPageAfterCallerReplacesPresenter() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        let urls = (0..<8).map { URL(fileURLWithPath: "/gallery/\($0).png") }
        let images = urls.map { _ in solidImage(CGSize(width: 8, height: 8)) }
        var presenter = DetailPhotoBrowserPresenter(imageURLs: urls, loadRemotePhoto: { url in
            guard let index = urls.firstIndex(of: url) else { return nil }
            let original = DetailOriginalFilePayload(data: Data(), mimeType: "image/png", suggestedFileExtension: "png")
            return .init(image: images[index], original: original)
        })
        let originalPresenterReleased = { [weak presenter] in presenter == nil }
        presenter.present(from: host, initialIndex: 0)
        do {
            let browser = try XCTUnwrap(host.presentedViewController as? JXPhotoBrowserViewController)
            try await waitForPhoto(images[0], in: browser)

            // 再次打开会替换调用方的引用。翻页前先检查页数，避免图片库的断言终止整个测试进程。
            presenter = DetailPhotoBrowserPresenter(localImage: images[0])
            let list = browser.collectionView
            let count = list.dataSource?.collectionView(list, numberOfItemsInSection: 0)
            guard count == 8 else { return XCTFail("原图集应保留 8 张图片，实际为 \(count ?? 0) 张") }
            list.scrollToItem(at: IndexPath(item: 1, section: 0), at: .centeredHorizontally, animated: false)
            list.layoutIfNeeded()
            try await waitForPhoto(images[1], in: browser)
            browser.dismiss(animated: false)
        }
        for _ in 0..<100 {
            if originalPresenterReleased() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("关闭图集后应释放原来的图片数据源")
    }

    private func waitForPhoto(_ image: UIImage, in browser: JXPhotoBrowserViewController, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if !browser.isBeingPresented, browser.visibleCell()?.transitionImageView?.image === image { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待大图显示超时", line: line)
    }

    func testPhotoTransitionIsShorterThanLibraryDefault() {
        let browser = DetailPhotoBrowserController()
        browser.transitionType = .zoom
        let present = browser.animationController(forPresented: browser, presenting: browser, source: browser)
        let dismiss = browser.animationController(forDismissed: browser)
        XCTAssertEqual(present?.transitionDuration(using: nil), DetailPhotoTransitionTiming.duration)
        XCTAssertEqual(dismiss?.transitionDuration(using: nil), DetailPhotoTransitionTiming.duration)
        XCTAssertLessThan(DetailPhotoTransitionTiming.duration, 0.25)

        browser.transitionType = .fade
        let fade = browser.animationController(forPresented: browser, presenting: browser, source: browser)
        XCTAssertEqual(fade?.transitionDuration(using: nil), DetailPhotoTransitionTiming.duration)
    }

    func testDoubleTapZoomRules() {
        let screen = CGSize(width: 393, height: 852)
        // 同比例截图：完整显示和铺满一样大，需要改为按点放大。
        XCTAssertTrue(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 1179, height: 2556), containerSize: screen))
        // 比例略有差别的截图也一样。
        XCTAssertTrue(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 1080, height: 1920), containerSize: screen))
        // 比屏幕宽的测评图和横图也按点放大，铺满高度放大不够。
        XCTAssertTrue(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 1640, height: 2058), containerSize: screen))
        XCTAssertTrue(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 1920, height: 1080), containerSize: screen))
        // 长图铺满宽度后明显变大，保留库的切换方式。
        XCTAssertFalse(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 1080, height: 4000), containerSize: screen))
        XCTAssertFalse(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: .zero, containerSize: screen))
        XCTAssertFalse(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 100, height: 100), containerSize: .zero))
        // 铺满宽度恰好放大 1.5 倍时已足够明显，交给库切换。
        let boundaryHeight = 852 * 1.5
        XCTAssertFalse(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 393, height: boundaryHeight), containerSize: screen))
        XCTAssertTrue(DetailPhotoDoubleTapZoom.needsPointZoom(imageSize: CGSize(width: 393, height: boundaryHeight - 10), containerSize: screen))

        XCTAssertEqual(DetailPhotoDoubleTapZoom.maximumScale(imagePixelWidth: 600, displayWidth: 393), 4)
        XCTAssertEqual(DetailPhotoDoubleTapZoom.maximumScale(imagePixelWidth: 2000, displayWidth: 400), 5, accuracy: 0.001)
        XCTAssertEqual(DetailPhotoDoubleTapZoom.maximumScale(imagePixelWidth: 8000, displayWidth: 393), 8)
        XCTAssertEqual(DetailPhotoDoubleTapZoom.maximumScale(imagePixelWidth: 0, displayWidth: 393), 4)
        XCTAssertEqual(DetailPhotoDoubleTapZoom.maximumScale(imagePixelWidth: 2000, displayWidth: 0), 4)

        let rect = DetailPhotoDoubleTapZoom.zoomRect(center: CGPoint(x: 100, y: 200), containerSize: screen, scale: 2)
        XCTAssertEqual(rect.size.width, screen.width / 2, accuracy: 0.001)
        XCTAssertEqual(rect.size.height, screen.height / 2, accuracy: 0.001)
        XCTAssertEqual(rect.midX, 100, accuracy: 0.001)
        XCTAssertEqual(rect.midY, 200, accuracy: 0.001)
    }

    func testDoubleTapBeforeImageLoadsDoesNotFillAfterwards() {
        let cell = DetailPhotoCell(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        cell.layoutIfNeeded()

        cell.handleDoubleTap(UITapGestureRecognizer())
        cell.imageView.image = solidImage(CGSize(width: 1640, height: 2058))
        cell.layoutIfNeeded()

        // 应按完整显示排版：宽度占满屏幕，高度按比例缩小，而不是铺满高度。
        XCTAssertEqual(cell.imageView.bounds.width, 393, accuracy: 0.5)
        XCTAssertEqual(cell.imageView.bounds.height, 393 * 2058 / 1640, accuracy: 0.5)
        XCTAssertEqual(cell.scrollView.zoomScale, 1, accuracy: 0.001)
    }

    func testMaximumZoomFollowsOriginalArrivingWhileZoomed() {
        let cell = DetailPhotoCell(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        cell.imageView.image = solidImage(CGSize(width: 400, height: 500))
        cell.layoutIfNeeded()
        XCTAssertEqual(cell.scrollView.maximumZoomScale, 4, accuracy: 0.001)

        cell.scrollView.setZoomScale(2.5, animated: false)
        // 缩略图放大后清晰原图才到，上限要按原图分辨率放宽，且不影响当前倍数。
        cell.imageView.image = solidImage(CGSize(width: 2358, height: 2948))
        cell.setNeedsLayout()
        cell.layoutIfNeeded()

        XCTAssertEqual(cell.scrollView.zoomScale, 2.5, accuracy: 0.001)
        XCTAssertEqual(cell.scrollView.maximumZoomScale, 6, accuracy: 0.01)

        cell.imageView.image = nil
        cell.prepareForReuse()
        XCTAssertEqual(cell.scrollView.maximumZoomScale, 4, accuracy: 0.001)
    }

    private func solidImage(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testZoomViewKeepsDetailImageDimmedAndDropsStyleWhenOpening() {
        let source = fixture(
            url: URL(string: "https://www.nodeseek.com/a.png")!,
            frame: CGRect(x: 0, y: 0, width: 40, height: 40)
        )
        source.contentMode = .scaleAspectFit
        source.backgroundColor = .secondarySystemBackground
        source.layer.cornerRadius = 8
        DetailImageDimmingView.install(on: source)

        let zoomView = DetailPhotoZoomView.make(from: source, copiesStyle: false)

        XCTAssertTrue(zoomView.image === source.image)
        XCTAssertEqual(zoomView.contentMode, .scaleAspectFit)
        XCTAssertTrue(zoomView.clipsToBounds)
        // 打开时不带底色和圆角，否则留白处的灰边和圆角会被一路放大。
        XCTAssertNil(zoomView.backgroundColor)
        XCTAssertEqual(zoomView.layer.cornerRadius, 0)
        // 遮罩要盖住整张临时图，并随缩放一起变化。
        let overlays = zoomView.subviews.compactMap { $0 as? DetailImageDimmingView }
        XCTAssertEqual(overlays.count, 1)
        XCTAssertEqual(overlays.first?.autoresizingMask, [.flexibleWidth, .flexibleHeight])
        XCTAssertEqual(overlays.first?.alpha, 1)
    }

    func testZoomViewFromUndimmedAvatarFadesDimmingIn() {
        let avatar = fixture(
            url: URL(string: "https://www.nodeseek.com/avatar.png")!,
            frame: CGRect(x: 0, y: 0, width: 40, height: 40)
        )
        XCTAssertFalse(DetailPhotoZoomView.isDimmed(avatar))

        let zoomView = DetailPhotoZoomView.make(from: avatar, copiesStyle: false)
        let overlay = zoomView.subviews.compactMap { $0 as? DetailImageDimmingView }.first
        XCTAssertEqual(overlay?.alpha, 0)

        DetailPhotoZoomView.setDimmed(true, on: zoomView)
        XCTAssertEqual(overlay?.alpha, 1)
    }

    func testZoomViewCopiesStyleWhenClosing() {
        let source = fixture(
            url: URL(string: "https://www.nodeseek.com/a.png")!,
            frame: CGRect(x: 0, y: 0, width: 40, height: 40)
        )
        source.backgroundColor = .black
        source.layer.cornerRadius = 6

        let zoomView = DetailPhotoZoomView.make(from: source, copiesStyle: true)

        XCTAssertEqual(zoomView.backgroundColor, .black)
        XCTAssertEqual(zoomView.layer.cornerRadius, 6)
    }

    func testAnchorIsConsumedOnce() {
        let url = URL(string: "https://www.nodeseek.com/a.png")!
        let view = UIImageView()
        DetailPhotoTransitionAnchor.record(imageView: view, url: url)
        let taken = DetailPhotoTransitionAnchor.take()
        XCTAssertTrue(taken?.imageView === view)
        XCTAssertEqual(taken?.url, url)
        XCTAssertNil(DetailPhotoTransitionAnchor.take())
    }

    func testFinderPrefersTappedViewWhenURLRepeats() {
        let url = URL(string: "https://www.nodeseek.com/a.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let first = fixture(url: url, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        let tapped = fixture(url: url, frame: CGRect(x: 10, y: 80, width: 40, height: 40))
        root.addSubview(first)
        root.addSubview(tapped)

        let found = DetailPhotoThumbnailFinder.thumbnail(
            matching: url, in: root, anchorView: tapped, anchorURL: url
        )
        XCTAssertTrue(found === tapped)
    }

    func testFinderSkipsAnchorAfterItShowsAnotherImage() {
        let url = URL(string: "https://www.nodeseek.com/a.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let reused = fixture(url: url, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        let current = fixture(url: url, frame: CGRect(x: 10, y: 80, width: 40, height: 40))
        root.addSubview(reused)
        root.addSubview(current)
        reused.detailPhotoThumbnailURL = URL(string: "https://www.nodeseek.com/other.png")

        let found = DetailPhotoThumbnailFinder.thumbnail(
            matching: url, in: root, anchorView: reused, anchorURL: url
        )
        XCTAssertTrue(found === current)
    }

    func testFinderPrefersImageInTheSameCell() {
        let urlA = URL(string: "https://www.nodeseek.com/a.png")!
        let urlB = URL(string: "https://www.nodeseek.com/b.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let elsewhere = fixture(url: urlB, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        root.addSubview(elsewhere)

        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 80, width: 320, height: 160)
        root.addSubview(cell)
        let tapped = fixture(url: urlA, frame: CGRect(x: 8, y: 8, width: 48, height: 48))
        let sibling = fixture(url: urlB, frame: CGRect(x: 8, y: 64, width: 48, height: 48))
        cell.contentView.addSubview(tapped)
        cell.contentView.addSubview(sibling)

        let found = DetailPhotoThumbnailFinder.thumbnail(
            matching: urlB, in: root, anchorView: tapped, anchorURL: urlA
        )
        XCTAssertTrue(found === sibling)
    }

    func testFinderIgnoresImageOutsideTheWindowAndStillFindsHiddenOne() {
        let outsideURL = URL(string: "https://www.nodeseek.com/outside.png")!
        let hiddenURL = URL(string: "https://www.nodeseek.com/hidden.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let outside = fixture(url: outsideURL, frame: CGRect(x: 0, y: 700, width: 40, height: 40))
        let hidden = fixture(url: hiddenURL, frame: CGRect(x: 12, y: 12, width: 40, height: 40))
        hidden.isHidden = true
        root.addSubview(outside)
        root.addSubview(hidden)

        XCTAssertNil(DetailPhotoThumbnailFinder.thumbnail(
            matching: outsideURL, in: root, anchorView: nil, anchorURL: nil
        ))
        XCTAssertTrue(DetailPhotoThumbnailFinder.thumbnail(
            matching: hiddenURL, in: root, anchorView: nil, anchorURL: nil
        ) === hidden)
    }

    func testFinderCanonicalizesImageURLs() {
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let http = fixture(
            url: URL(string: "http://www.nodeseek.com/a.png")!,
            frame: CGRect(x: 10, y: 10, width: 40, height: 40)
        )
        let relative = fixture(
            url: URL(string: "/static/b.png")!,
            frame: CGRect(x: 10, y: 70, width: 40, height: 40)
        )
        root.addSubview(http)
        root.addSubview(relative)

        XCTAssertTrue(DetailPhotoThumbnailFinder.thumbnail(
            matching: URL(string: "https://www.nodeseek.com/a.png")!,
            in: root, anchorView: nil, anchorURL: nil
        ) === http)
        XCTAssertTrue(DetailPhotoThumbnailFinder.thumbnail(
            matching: URL(string: "https://www.nodeseek.com/static/b.png")!,
            in: root, anchorView: nil, anchorURL: nil
        ) === relative)
    }

    func testInlineImageAndImageBlockExposeThumbnailSource() throws {
        let url = URL(string: "https://www.nodeseek.com/inline.png")!
        let inline = DetailInlineImageView(
            frame: CGRect(x: 0, y: 0, width: 40, height: 40),
            imageURL: url,
            targetPixelWidth: 40,
            displayScale: 2,
            allowsInlineAnimation: false,
            usesDetailImageOptimization: true,
            onImageLoaded: { _, _ in },
            onImageTapped: { _ in }
        )
        XCTAssertEqual(inline.detailPhotoThumbnailURL, url)
        XCTAssertTrue(inline.detailPhotoThumbnailView === inline)

        let blockURL = URL(string: "https://www.nodeseek.com/block.png")!
        let block = DetailImageBlockView(
            imageBlock: RenderedImageBlock(url: blockURL, altText: nil),
            imageKind: .normal,
            onImageLoaded: { _, _ in },
            onImageTapped: {}
        )
        XCTAssertEqual(block.detailPhotoThumbnailURL, blockURL)
        XCTAssertFalse(block.detailPhotoThumbnailView === block)
    }

    func testPresenterHidesCurrentThumbnailAndRestoresPrevious() {
        let firstURL = URL(string: "https://www.nodeseek.com/a.png")!
        let secondURL = URL(string: "https://www.nodeseek.com/b.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let first = fixture(url: firstURL, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        let second = fixture(url: secondURL, frame: CGRect(x: 10, y: 70, width: 40, height: 40))
        root.addSubview(first)
        root.addSubview(second)
        let presenter = DetailPhotoBrowserPresenter(imageURLs: [firstURL, secondURL], sourceRoot: root)
        let browser = JXPhotoBrowserViewController()

        presenter.photoBrowser(browser, setThumbnailHidden: true, at: 0)
        XCTAssertTrue(first.isHidden)
        presenter.photoBrowser(browser, setThumbnailHidden: true, at: 1)
        XCTAssertFalse(first.isHidden)
        XCTAssertTrue(second.isHidden)
    }

    func testDismissUsesFadeAndRestoresThumbnailWhenMotionIsReduced() {
        let url = URL(string: "https://www.nodeseek.com/a.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let photo = fixture(url: url, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        root.addSubview(photo)
        let presenter = DetailPhotoBrowserPresenter(imageURLs: [url], sourceRoot: root)
        let browser = JXPhotoBrowserViewController()
        presenter.photoBrowser(browser, setThumbnailHidden: true, at: 0)

        presenter.applyDismissTransition(on: browser, reduceMotion: true)

        XCTAssertFalse(photo.isHidden)
        guard case .fade = browser.transitionType else {
            return XCTFail("减少动态效果时应淡出")
        }
    }

    func testDismissKeepsZoomWhileSourceStaysOnScreen() {
        let url = URL(string: "https://www.nodeseek.com/a.png")!
        let (window, root) = makeWindow()
        defer { window.isHidden = true }
        let photo = fixture(url: url, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        root.addSubview(photo)
        let presenter = DetailPhotoBrowserPresenter(imageURLs: [url], sourceRoot: root)
        let browser = JXPhotoBrowserViewController()
        presenter.photoBrowser(browser, setThumbnailHidden: true, at: 0)

        presenter.applyDismissTransition(on: browser, reduceMotion: false)

        XCTAssertTrue(photo.isHidden)
        guard case .zoom = browser.transitionType else {
            return XCTFail("源图仍在屏幕上时应缩放回去")
        }
    }

    private func makeWindow() -> (UIWindow, UIView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        window.isHidden = false
        return (window, root)
    }

    private func fixture(url: URL, frame: CGRect) -> FixturePhotoView {
        let view = FixturePhotoView(url: url, frame: frame)
        view.image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return view
    }
}

private final class FixturePhotoView: UIImageView, DetailPhotoThumbnailSource {
    var detailPhotoThumbnailURL: URL?
    var detailPhotoThumbnailView: UIImageView { self }

    init(url: URL, frame: CGRect) {
        detailPhotoThumbnailURL = url
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
