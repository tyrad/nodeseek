//
//  PostDetailViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit

enum PostDetailLinkDestination {
    case vote(Int)
    case stardust(StardustReceipt)
    case currentPageAnchor(String)
    case nativePost(postID: String, page: Int, url: URL)
    case directMessage(peerID: Int)
    case userProfile(URL)
    /// 正文里的 @用户名，链接只带名字，需要换成 uid 才能进原生个人页。
    case memberName(String, URL)
    case web(URL)
    case safari(URL)
    case externalApp(URL)
}

enum PostDetailActionConfirmationContext: Equatable {
    case postLike
    case commentLike
    case postChickenLeg
    case commentChickenLeg
    case postOppose
    case commentOppose
    case pinComment
    case unpinComment

    var title: String {
        switch self {
        case .pinComment: return DetailListStrings.text("pin")
        case .unpinComment: return DetailListStrings.text("unpin")
        case .postLike:
            return AppL10n.text("点赞帖子？")
        case .commentLike:
            return AppL10n.text("点赞评论？")
        case .postChickenLeg:
            return AppL10n.text("给帖子投放鸡腿？")
        case .commentChickenLeg:
            return AppL10n.text("给评论投放鸡腿？")
        case .postOppose:
            return AppL10n.text("反对帖子？")
        case .commentOppose:
            return AppL10n.text("反对评论？")
        }
    }

    var message: String {
        switch self {
        case .pinComment: return DetailListStrings.text("pin-confirm")
        case .unpinComment: return DetailListStrings.text("unpin-confirm")
        case .postLike, .commentLike:
            return AppL10n.text("操作成功后会标记为已点赞。")
        case .postChickenLeg, .commentChickenLeg:
            return AppL10n.text("将投放 1 个鸡腿，成功后会标记为已投放。")
        case .postOppose, .commentOppose:
            return AppL10n.text("操作成功后会标记为已反对。")
        }
    }

    var confirmTitle: String {
        switch self {
        case .pinComment: return DetailListStrings.text("pin")
        case .unpinComment: return DetailListStrings.text("unpin")
        case .postLike, .commentLike:
            return AppL10n.text("确认点赞")
        case .postChickenLeg, .commentChickenLeg:
            return AppL10n.text("投放 1 个")
        case .postOppose, .commentOppose:
            return AppL10n.text("确认反对")
        }
    }
}

typealias PostDetailActionConfirmationPresenter = @MainActor (
    _ viewController: UIViewController,
    _ context: PostDetailActionConfirmationContext,
    _ onConfirm: @escaping @MainActor () -> Void
) -> Void

typealias PasteboardStringWriter = @MainActor (String) -> Void

enum PostDetailReplySendButtonStyle {
    static let foregroundColor = UIColor.systemBackground
    static let backgroundColor = UIColor.label
    static var font: UIFont { AppTypography.font(basePointSize: 13, weight: .semibold) }
    static let activityIndicatorColorTransformer = UIConfigurationColorTransformer { _ in
        foregroundColor
    }
}

enum PostDetailLinkResolver {
    static func destination(
        for url: URL,
        baseURL: URL,
        currentPostID: String? = nil,
        currentPage: Int = 1
    ) -> PostDetailLinkDestination? {
        guard let resolvedURL = URL(string: url.relativeString, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }

        if resolvedURL.scheme?.lowercased() == "nsapp", resolvedURL.host?.lowercased() == "stardust-receive" {
            return StardustReceipt(url: resolvedURL).map(PostDetailLinkDestination.stardust)
        }
        if resolvedURL.scheme?.lowercased() == "nsapp", resolvedURL.host?.lowercased() == "vote" {
            return NodeSeekVoteParser.voteID(in: resolvedURL).map(PostDetailLinkDestination.vote)
        }

        guard isNodeSeekHost(resolvedURL) else {
            return isHTTPURL(resolvedURL) ? .safari(resolvedURL) : .externalApp(resolvedURL)
        }

        if let redirectTargetURL = decodedHTTPRedirectTarget(from: resolvedURL) {
            return .safari(redirectTargetURL)
        }

        if isNodeSeekRedirector(resolvedURL) {
            return .safari(resolvedURL)
        }

        if let anchorID = normalizedAnchorID(from: resolvedURL),
           resolvedURL.path.isEmpty || resolvedURL.path == "/" {
            return .currentPageAnchor(anchorID)
        }

        if case let .peer(id) = DirectMessageLinkTarget(url: resolvedURL) {
            return .directMessage(peerID: id)
        }

        let path = resolvedURL.path
        if path == "/member", let name = URLComponents(url: resolvedURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "t" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return .memberName(name, resolvedURL)
        }
        if isUserProfilePath(path) {
            return .userProfile(resolvedURL)
        }

        if let route = NodeSeekPostRouteResolver.route(for: resolvedURL, baseURL: baseURL) {
            if let anchorID = route.anchorID,
               route.postID == currentPostID,
               route.page == max(currentPage, 1) {
                return .currentPageAnchor(anchorID)
            }
            // TODO: 支持当前帖子跨页锚点在目标页加载完成后自动定位。
            return .nativePost(postID: route.postID, page: route.page, url: route.url)
        }

        return .web(resolvedURL)
    }

    private static func normalizedAnchorID(from url: URL) -> String? {
        guard let fragment = url.fragment?.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
              fragment.isEmpty == false else {
            return nil
        }
        return fragment.hasPrefix("#") ? String(fragment.dropFirst()) : fragment
    }

    private static func isNodeSeekRedirector(_ url: URL) -> Bool {
        url.path == "/jump"
    }

    private static func decodedHTTPRedirectTarget(from url: URL) -> URL? {
        guard isNodeSeekRedirector(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawTarget = components.queryItems?.first(where: { $0.name == "to" })?.value?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              rawTarget.isEmpty == false,
              let targetURL = URL(string: rawTarget),
              isHTTPURL(targetURL) else {
            return nil
        }
        return targetURL
    }

    private static func isHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private static func isUserProfilePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count == 2, components[0] == "space" else { return false }
        return components[1].isEmpty == false
    }

    private static func isNodeSeekHost(_ url: URL) -> Bool {
        NodeSeekSite.isNodeSeekHost(url)
    }
}

class PostDetailViewController: UIViewController {
    enum DisplayMode {
        case content
        case pageSkeleton
        case skeleton
    }

    enum Layout {
        static let horizontalInset: CGFloat = PostDetailContentLayout.horizontalInset
        static let replyBarHorizontalInset: CGFloat = 16
        static let replyBarBottomInset: CGFloat = 8
        static let replyBarMinimumHeight: CGFloat = 44
        /// 列表底部在评论栏之上再多留的距离，避免最后一层贴着评论栏。
        static let replyBarContentSpacing: CGFloat = 12
    }

    let presenter: PostDetailPresenterProtocol
    let baseURL = NodeSeekSite.baseURL
    var currentPage: Int
    let initialPage: Int
    /// 实际打开的起始页：一般等于 initialPage，记住的页不存在而退回时为第 1 页。
    var openedPage: Int
    /// 打开前列表给出的标题和头像；无权查看时页面只剩提示页的标题。
    let initialHeaderContent: PostDetailHeaderContent?
    let wasOpenedFromInitialAnchor: Bool
    var currentHeaderContent: PostDetailHeaderContent?
    var authorRiskWarningPostID: String?
    var pagination: PostDetailPagination?
    var ownerPinnedCommentIDs: Set<String>?
    var comments: [Comment] = []
    var loadedCommentPageRanges: [Int: Range<Int>] = [:]
    var detailImageSizeCache: [URL: CGSize] = [:]
    let sourcePostURL: URL?
    var photoBrowserPresenter: DetailPhotoBrowserPresenter?
    var pendingInitialAnchorID: String?
    var displayMode: DisplayMode = .skeleton
    var hasRenderedDetailContent = false
    var showsReplyEntry = false
    /// 判断滚动方向的基准位置：跟随当前方向上的最远点，反向累计够距离才切换评论栏形态。
    var replyBarScrollAnchorY: CGFloat = 0
    var pageIndicatorExpandedConstraints: [NSLayoutConstraint] = []
    var pageIndicatorCollapsedConstraints: [NSLayoutConstraint] = []
    let stickerCookieSession = NodeSeekCookieSession()
    var replyStickerLoadTask: Task<Void, Never>?
    var replyComposerMode: CommentComposerMode = .plain
    var replyContextBarHeightConstraint: NSLayoutConstraint?
    var replyStickerPickerHeightConstraint: NSLayoutConstraint?
    let leadingScreensForBatching: CGFloat = 2.0
    var authorFilter: PostDetailAuthorFilter?
    var authorFilterAutoLoadStreak = 0
    var authorFilterAutoLoadWorkItem: DispatchWorkItem?
    var pageIndicatorHideWorkItem: DispatchWorkItem?
    /// 跳页结果渲染后滚到目标页开头，而不是停在旧的滚动位置。
    var pendingPageJumpScroll = false
    /// 前往末页时跳页结果渲染后停在页底，而不是页首。
    var pendingPageJumpScrollsToEnd = false
    /// 用户在本页跳过页后，提示行改为说明当前起始页。
    var hasJumpedCommentPage = false
    var actionConfirmationPresenter: PostDetailActionConfirmationPresenter = { viewController, context, onConfirm in
        let alert = UIAlertController(
            title: context.title,
            message: context.message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: DetailListStrings.text("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: context.confirmTitle, style: .default) { _ in
            Task { @MainActor in
                onConfirm()
            }
        })
        viewController.present(alert, animated: true)
    }
    #if DEBUG
    var testVisibleAnchorIDs: Set<String>?
    var testPresentedLoadedCommentID: String?
    var testHighlightedAnchorID: String?
    var testPresentedPreviewUsesCommentCellRendering = false
    var testPresentedPreviewPreferredHeight: CGFloat?
    var testPresentedPreviewKeepsCloseButtonOutsideContent = false
    var testPresentedPreviewUsesBottomSheet = false
    var testPresentedPreviewShowsFullPostButton = false
    var testOpenedFullPostPage: Int?
    var testOpenedFullPostAnchorWasNil = false
    #endif
    let skeletonCommentRowCount = 4
    var loginCheckTask: Task<Void, Never>?
    let accountRefresher: any CurrentAccountRefreshing
    let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    let nodeImageUploadClient: NodeImageUploading
    let pasteboardStringWriter: PasteboardStringWriter
    /// 按名字查 uid，供 @用户 跳原生个人页。
    var memberFinder: any UserSearchLoading = NodeSeekUserContentClient()
    var memberLookupTask: Task<Void, Never>?
    var imageUploadTask: Task<Void, Never>?
    var readLaterStore: ReadLaterStore = .shared
    var readLaterSettings: ReadLaterSettings = .shared
    let readLaterSwipe = ReadLaterSwipeCoordinator()
    /// 离开时是否更新稍后阅读里记住的页码：从清单打开或本次刚加入时为 true。
    var tracksReadLaterPage = false
    let initialContentRevealTimeout: TimeInterval = 0.6

    private(set) lazy var collectionList = PostDetailCollectionList(page: self)
    var detailScrollView: UIScrollView { collectionList.view }
    /// 竖排栏时代替底部评论栏的入口，由系统排进侧栏。
    private(set) lazy var verticalReplyBarItem: UIBarButtonItem = {
        // 图标和标题都给：竖排用图标，溢出菜单用标题。
        let item = UIBarButtonItem(
            title: AppL10n.text("写评论"),
            image: UIImage(systemName: "text.bubble"),
            primaryAction: UIAction { [weak self] _ in self?.replyButtonTapped() }
        )
        item.accessibilityIdentifier = "post-detail-vertical-reply-item"
        return item
    }()
    var toastHideWorkItem: DispatchWorkItem?
    var isPageJumpToastVisible = false
    /// 当前提示的点击操作；没有操作时提示只展示。
    var toastAction: (() -> Void)?
    /// 末页已在列表里时点了「前往末页」：回复后的末页刷新若晚于点击，刷新完成后再贴一次底。
    var replyRefreshEndPinDeadline: Date?
    lazy var toastIconWidthConstraint = toastIconView.widthAnchor.constraint(equalToConstant: 18)
    lazy var toastLabelLeadingConstraint = toastLabel.leadingAnchor.constraint(equalTo: toastIconView.trailingAnchor, constant: 8)
    lazy var toastChevronWidthConstraint = toastChevronView.widthAnchor.constraint(equalToConstant: 0)
    lazy var toastLabelTrailingConstraint = toastLabel.trailingAnchor.constraint(equalTo: toastChevronView.leadingAnchor, constant: -2)
    /// 可点击提示至少 44pt 高，保证点击区域。
    lazy var toastMinimumHeightConstraint = toastContainerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    let navigationAuthorTitleView = PostDetailNavigationAuthorTitleView()
    var isNavigationAuthorTitleVisible = false

    enum DetailRow {
        case header
        case entryHint
        case replyPagination
        case postRepliesDivider
        case authorFilterBanner
        case comment(Int)
        case skeletonComment(Int)
    }

    let loadingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        return indicator
    }()

    let loadMoreCommentsIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        return indicator
    }()

    let loadMoreCommentsRefreshButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 8, bottom: 12, trailing: 8)
        button.configuration = configuration
        // 「已经到底了」是状态，用更浅的颜色；「刷新」才是操作，颜色和字重稍强。
        button.configurationUpdateHandler = { button in
            let font = AppTypography.font(.footnote)
            let actionFont = AppTypography.font(basePointSize: 13, weight: .medium)
            let title = NSMutableAttributedString(
                string: DetailListStrings.text("comments-end") + " · ",
                attributes: [.font: font, .foregroundColor: UIColor.tertiaryLabel]
            )
            let action: [NSAttributedString.Key: Any] = [.font: actionFont, .foregroundColor: UIColor.secondaryLabel]
            if let icon = UIImage(
                systemName: "arrow.clockwise",
                withConfiguration: UIImage.SymbolConfiguration(font: actionFont, scale: .small)
            ) {
                let attachment = NSTextAttachment(image: icon)
                title.append(NSAttributedString(attachment: attachment))
                title.addAttributes(action, range: NSRange(location: title.length - 1, length: 1))
                title.append(NSAttributedString(string: " ", attributes: action))
            }
            title.append(NSAttributedString(string: DetailListStrings.text("comments-refresh"), attributes: action))
            var updated = button.configuration
            updated?.attributedTitle = AttributedString(title)
            updated?.titleLineBreakMode = .byTruncatingTail
            button.configuration = updated
        }
        button.accessibilityLabel = DetailListStrings.text("comments-end") + ", " + DetailListStrings.text("comments-refresh")
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityIdentifier = "post-detail-refresh-comments-at-end-button"
        return button
    }()

    lazy var loadMoreCommentsContainer: UIView = {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
        container.addSubview(loadMoreCommentsIndicator)
        container.addSubview(loadMoreCommentsRefreshButton)
        let button = loadMoreCommentsRefreshButton
        NSLayoutConstraint.activate([
            loadMoreCommentsIndicator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            loadMoreCommentsIndicator.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16)
        ])
        return container
    }()

    let loginButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = AppL10n.text("登录查看")
        configuration.image = UIImage(systemName: "person.crop.circle.badge.plus")
        configuration.imagePadding = 8
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-login-button"
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// 置底评论栏：点按展开回复编辑器，有草稿时显示草稿首行；往下读时收成小圆钮。
    let replyBarView = PostDetailReplyBarView()

    /// 低版本没有滚动边缘效果，用渐隐遮罩让正文在评论栏下方淡出。
    let replyBarFadeView = PostDetailReplyBarFadeView()

    var replyButton: UIButton { replyBarView.button }

    let replyEditorBackdrop: UIControl = {
        let control = UIControl()
        control.backgroundColor = UIColor.black.withAlphaComponent(0.08)
        control.accessibilityIdentifier = "post-detail-reply-backdrop"
        control.isHidden = true
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }()

    let replyEditorContainer: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.systemBackground
        view.layer.cornerRadius = 18
        view.layer.borderColor = UIColor.separator.cgColor
        view.layer.borderWidth = 1
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.12
        view.layer.shadowRadius = 16
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.accessibilityIdentifier = "post-detail-reply-editor"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let replyContextBar: UIView = {
        let view = UIView()
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 10
        view.accessibilityIdentifier = "post-detail-reply-context-bar"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let replyContextStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.distribution = .fill
        stackView.spacing = 2
        stackView.accessibilityIdentifier = "post-detail-reply-context-stack"
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    let replyContextScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = false
        scrollView.accessibilityIdentifier = "post-detail-reply-context-scroll-view"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    let replyContextBarMaximumHeight: CGFloat = 86

    var restoreReplyFocusAfterPreview = false
    var replyMeasurementSize = CGSize.zero
    lazy var replyTextHeight = replyTextView.heightAnchor.constraint(equalToConstant: 64)

    let replyPreviewButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "eye"), for: .normal)
        button.tintColor = .label
        button.accessibilityIdentifier = "post-detail-reply-preview-button"
        button.accessibilityLabel = DetailListStrings.text("reply-preview")
        return button
    }()

    let replyTextView: UITextView = {
        let textView = UITextView()
        textView.font = AppTypography.font(.body)
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.accessibilityIdentifier = "post-detail-reply-text-view"
        textView.translatesAutoresizingMaskIntoConstraints = false
        return textView
    }()

    let replyToolbarView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fill
        stackView.spacing = 8
        stackView.accessibilityIdentifier = "post-detail-reply-toolbar"
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    let replyToolbarSpacer = UIView()

    let replyImageUploadButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "photo")
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .clear
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-reply-image-upload-button"
        button.accessibilityLabel = AppL10n.text("上传图片")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let inlineReplySendButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = AppL10n.text("发送")
        configuration.baseForegroundColor = PostDetailReplySendButtonStyle.foregroundColor
        configuration.background.backgroundColor = PostDetailReplySendButtonStyle.backgroundColor
        configuration.background.cornerRadius = 8
        configuration.setTitleFont(PostDetailReplySendButtonStyle.font)
        configuration.activityIndicatorColorTransformer = PostDetailReplySendButtonStyle.activityIndicatorColorTransformer
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        button.configuration = configuration
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.9
        button.layer.cornerRadius = 8
        button.clipsToBounds = true
        button.accessibilityIdentifier = "post-detail-reply-send-button"
        button.accessibilityLabel = AppL10n.text("发送")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let replyStickerButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "face.smiling")
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .clear
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-reply-sticker-button"
        button.accessibilityLabel = AppL10n.text("表情")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let replyStickerPickerView = NodeSeekStickerPickerView()

    /// 滚动时浮出的页码胶囊，点一下打开页码面板。
    let pageIndicatorButton: UIButton = {
        let button = UIButton(type: .system)
        // 与评论栏同款玻璃胶囊，避免实心黑块压在评论栏和楼层操作上显得突兀。
        var configuration = PostDetailReplyBarStyle.glassConfiguration()
        configuration.baseForegroundColor = .label
        configuration.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 4
        configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in .secondaryLabel }
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 10)
        configuration.setTitleFont(AppTypography.monospacedDigitFont(basePointSize: 13, weight: .semibold))
        button.configuration = configuration
        if #unavailable(iOS 26.0) {
            button.layer.shadowColor = UIColor.black.cgColor
            button.layer.shadowOpacity = 0.08
            button.layer.shadowRadius = 8
            button.layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        button.accessibilityIdentifier = "post-detail-page-indicator"
        button.isHidden = true
        button.alpha = 0
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let toastContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.label.withAlphaComponent(0.92)
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.18
        view.layer.shadowRadius = 14
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.isHidden = true
        view.alpha = 0
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let toastIconView: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        imageView.tintColor = .systemGreen
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    let toastChevronView: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "chevron.forward"))
        imageView.tintColor = .systemBackground
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        imageView.isHidden = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    let toastLabel: UILabel = {
        let label = UILabel()
        label.font = AppTypography.font(.footnote)
        label.textColor = .systemBackground
        label.backgroundColor = .clear
        label.textAlignment = .natural
        label.numberOfLines = 0
        label.accessibilityIdentifier = "post-detail-toast-label"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    init(
        presenter: PostDetailPresenterProtocol,
        initialHeader: PostDetailHeaderContent? = nil,
        sourcePostURL: URL? = nil,
        currentPage: Int = 1,
        initialAnchorID: String? = nil,
        accountRefresher: (any CurrentAccountRefreshing)? = nil,
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        nodeImageUploadClient: NodeImageUploading = NodeImageUploadClient(),
        pasteboardStringWriter: @escaping PasteboardStringWriter = { UIPasteboard.general.string = $0 }
    ) {
        self.presenter = presenter
        self.sourcePostURL = sourcePostURL
        let normalizedInitialPage = max(currentPage, 1)
        self.currentPage = normalizedInitialPage
        self.initialPage = normalizedInitialPage
        self.openedPage = normalizedInitialPage
        self.initialHeaderContent = initialHeader
        self.pendingInitialAnchorID = initialAnchorID
        self.wasOpenedFromInitialAnchor = initialAnchorID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        self.accountRefresher = accountRefresher ?? CurrentAccountRefresher.shared
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.nodeImageUploadClient = nodeImageUploadClient
        self.pasteboardStringWriter = pasteboardStringWriter
        super.init(nibName: nil, bundle: nil)

        _ = collectionList
        currentHeaderContent = initialHeader
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        toastHideWorkItem?.cancel()
        authorFilterAutoLoadWorkItem?.cancel()
        pageIndicatorHideWorkItem?.cancel()
        imageUploadTask?.cancel()
        memberLookupTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureNavigationItems()
        if #available(iOS 27.1, *) {
            // iPhone Duo 开合或旋转时竖排状态会变，作者标题要跟着挂上或撤下。
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Self, _) in
                self.updateNavigationTitleViewPlacement()
                self.updateReplyButtonVisibility()
            }
        }
        setupUI()
        observeReadLaterBackgroundSave()
        presenter.viewDidLoad()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        readLaterSwipe.attach(to: navigationController)
        if restoreReplyFocusAfterPreview {
            restoreReplyFocusAfterPreview = false
            if !replyEditorContainer.isHidden { replyTextView.becomeFirstResponder() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        saveReadLaterPage()
        beginReadLaterSwipeIfNeeded()
        cancelPendingReplyStickers()
        loginCheckTask?.cancel()
        loginCheckTask = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        readLaterSwipe.detach()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateTableContentInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let measurement = CGSize(width: replyTextView.bounds.width, height: replyTextView.font?.lineHeight ?? 0)
        if !replyEditorContainer.isHidden, measurement != replyMeasurementSize {
            replyMeasurementSize = measurement
            updateReplyEditorSize()
        }
        collectionList.updateAppearance()
        updateTableContentInsets()
    }

    /// 系统把导航栏、Tab 栏竖排在侧边（iPhone Duo 外屏等）。
    var usesVerticalBar: Bool {
        guard #available(iOS 27.1, *) else { return false }
        return traitCollection.verticalBarEdge != .unspecified
    }

    /// 导航栏竖排时，自定义 titleView 会让系统在顶部额外保留一条横向导航栏，
    /// 正文上方空出一大块；此时不挂作者标题。
    func updateNavigationTitleViewPlacement() {
        let titleView: UIView? = usesVerticalBar ? nil : navigationAuthorTitleView
        guard navigationItem.titleView !== titleView else { return }
        navigationItem.titleView = titleView
    }

    func configureNavigationItems() {
        title = nil
        updateNavigationTitleViewPlacement()
        navigationAuthorTitleView.setVisible(false, animated: false)
        if let currentHeaderContent {
            configureNavigationAuthorTitle(with: currentHeaderContent)
        }

        let browserAction = UIAction(
            title: DetailListStrings.text("open-in-browser"),
            image: UIImage(systemName: "safari")
        ) { [weak self] _ in
            self?.openInBrowserTapped()
        }

        var moreButton: UIBarButtonItem?
        let refreshAction = UIAction(
            title: AppL10n.text("刷新"),
            image: UIImage(systemName: "arrow.clockwise")
        ) { [weak self] _ in
            self?.refreshTapped()
        }
        let shareAction = UIAction(
            title: AppL10n.text("分享"),
            image: UIImage(systemName: "square.and.arrow.up")
        ) { [weak self] _ in
            self?.shareCurrentPost(sourceItem: moreButton)
        }
        let copyLinkAction = UIAction(
            title: AppL10n.text("复制链接"),
            image: UIImage(systemName: "link")
        ) { [weak self] _ in
            self?.copyCurrentPostLink()
        }

        // 是否本人要等详情加载完才知道，每次打开菜单时再判断。
        let editAction = UIDeferredMenuElement.uncached { [weak self] completion in
            guard self?.currentHeaderContent?.isOwnPost == true else {
                completion([])
                return
            }
            completion([
                UIAction(title: AppL10n.text("编辑帖子"), image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
                    self?.presenter.didTapEditPost()
                }
            ])
        }

        moreButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [editAction, makeReadLaterMenuElement(), refreshAction, copyLinkAction, shareAction, browserAction])
        )
        moreButton?.accessibilityLabel = AppL10n.text("更多")

        navigationItem.rightBarButtonItem = moreButton
        updateVerticalReplyBarItem(visible: false)
    }

    func updateTableContentInsets() {
        var bottomInset = view.safeAreaInsets.bottom
        if replyBarView.isHidden == false, replyBarView.frame.isEmpty == false {
            // 评论栏盖在列表上方，列表底部要让出评论栏占用的高度。
            bottomInset = max(bottomInset, view.bounds.maxY - replyBarView.frame.minY + Layout.replyBarContentSpacing)
        }
        guard collectionList.view.contentInset.bottom != bottomInset else { return }
        let insets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        collectionList.view.contentInset = insets
        detailScrollView.verticalScrollIndicatorInsets.bottom = bottomInset
    }

    func setupUI() {
        view.backgroundColor = UIColor.systemBackground
        updateTableContentInsets()
        detailScrollView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(detailScrollView)
        view.addSubview(loadingIndicator)
        loginButton.addTarget(self, action: #selector(loginButtonTapped), for: .touchUpInside)
        loadMoreCommentsRefreshButton.addTarget(self, action: #selector(refreshCommentsAtEndTapped), for: .touchUpInside)
        view.addSubview(loginButton)
        toastContainerView.addSubview(toastIconView)
        toastContainerView.addSubview(toastLabel)
        toastContainerView.addSubview(toastChevronView)
        toastContainerView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toastTapped)))
        view.addSubview(toastContainerView)
        configureDismissKeyboardGesture()
        configureReplyEditor()
        configurePageIndicator()

        let replyEditorBottomConstraint = replyEditorContainer.bottomAnchor.constraint(
            equalTo: view.keyboardLayoutGuide.topAnchor,
            constant: -12
        )
        let replyContextBarHeightConstraint = replyContextBar.heightAnchor.constraint(equalToConstant: 0)
        let replyStickerPickerHeightConstraint = replyStickerPickerView.heightAnchor.constraint(equalToConstant: 0)
        let replyContextScrollTopConstraint = replyContextScrollView.topAnchor.constraint(
            equalTo: replyContextBar.topAnchor,
            constant: 4
        )
        let replyContextScrollBottomConstraint = replyContextScrollView.bottomAnchor.constraint(
            equalTo: replyContextBar.bottomAnchor,
            constant: -4
        )
        replyContextScrollTopConstraint.priority = UILayoutPriority(999)
        replyContextScrollBottomConstraint.priority = UILayoutPriority(999)
        self.replyContextBarHeightConstraint = replyContextBarHeightConstraint
        // 空间不足时先压缩正文，极矮布局再压缩表情面板和引用栏。
        // 提示高度默认贴合文字；可点击时被最小高度撑高，文字居中。
        let toastLabelTopConstraint = toastLabel.topAnchor.constraint(equalTo: toastContainerView.topAnchor, constant: 10)
        toastLabelTopConstraint.priority = .defaultHigh
        toastLabelTopConstraint.isActive = true
        replyTextHeight.priority = .defaultHigh
        replyStickerPickerHeightConstraint.priority = UILayoutPriority(990)
        replyContextBarHeightConstraint.priority = UILayoutPriority(991)
        self.replyStickerPickerHeightConstraint = replyStickerPickerHeightConstraint
        NSLayoutConstraint.activate([
            // 左右贴安全区：iPhone Duo 外屏导航栏竖排在侧边，横屏刘海同理，正文不能钻到下面。
            detailScrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            detailScrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            detailScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            detailScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            loginButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loginButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),

            // 左右贴安全区：iPhone Duo 竖栏在侧边时，提示和箭头不能被侧栏挡住。
            toastContainerView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            toastContainerView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            toastContainerView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            toastContainerView.bottomAnchor.constraint(equalTo: replyBarView.topAnchor, constant: -12),

            toastIconView.leadingAnchor.constraint(equalTo: toastContainerView.leadingAnchor, constant: 12),
            toastIconView.centerYAnchor.constraint(equalTo: toastContainerView.centerYAnchor),
            toastIconWidthConstraint,
            toastIconView.heightAnchor.constraint(equalToConstant: 18),

            toastLabelLeadingConstraint,
            toastLabelTrailingConstraint,
            toastLabel.topAnchor.constraint(greaterThanOrEqualTo: toastContainerView.topAnchor, constant: 10),
            toastLabel.bottomAnchor.constraint(lessThanOrEqualTo: toastContainerView.bottomAnchor, constant: -10),
            toastLabel.centerYAnchor.constraint(equalTo: toastContainerView.centerYAnchor),

            toastChevronWidthConstraint,
            toastChevronView.trailingAnchor.constraint(equalTo: toastContainerView.trailingAnchor, constant: -12),
            toastChevronView.centerYAnchor.constraint(equalTo: toastContainerView.centerYAnchor),

            replyBarView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Layout.replyBarHorizontalInset),
            replyBarView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Layout.replyBarHorizontalInset),
            replyBarView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Layout.replyBarBottomInset),
            replyBarView.heightAnchor.constraint(greaterThanOrEqualToConstant: Layout.replyBarMinimumHeight),
            replyBarFadeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            replyBarFadeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            replyBarFadeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            replyBarFadeView.topAnchor.constraint(equalTo: replyBarView.topAnchor, constant: -24),

            replyEditorBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            replyEditorBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            replyEditorBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            replyEditorBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            replyEditorContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            replyEditorContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            replyEditorBottomConstraint,
            replyEditorContainer.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor),

            replyContextBar.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyContextBar.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyContextBar.topAnchor.constraint(equalTo: replyEditorContainer.topAnchor, constant: 12),
            replyContextBarHeightConstraint,

            replyContextScrollView.leadingAnchor.constraint(equalTo: replyContextBar.leadingAnchor, constant: 10),
            replyContextScrollView.trailingAnchor.constraint(equalTo: replyContextBar.trailingAnchor, constant: -6),
            replyContextScrollTopConstraint,
            replyContextScrollBottomConstraint,

            replyContextStackView.leadingAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.leadingAnchor),
            replyContextStackView.trailingAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.trailingAnchor),
            replyContextStackView.topAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.topAnchor),
            replyContextStackView.bottomAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.bottomAnchor),
            replyContextStackView.widthAnchor.constraint(equalTo: replyContextScrollView.frameLayoutGuide.widthAnchor),

            replyTextView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyTextView.topAnchor.constraint(equalTo: replyToolbarView.bottomAnchor, constant: 8),
            replyTextView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyTextHeight,
            replyTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            replyPreviewButton.widthAnchor.constraint(equalToConstant: 44),
            replyPreviewButton.heightAnchor.constraint(equalTo: replyToolbarView.heightAnchor),

            replyToolbarView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyToolbarView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyToolbarView.topAnchor.constraint(equalTo: replyContextBar.bottomAnchor, constant: 8),
            replyToolbarView.heightAnchor.constraint(equalToConstant: 36),

            replyImageUploadButton.widthAnchor.constraint(equalToConstant: 36),
            replyImageUploadButton.heightAnchor.constraint(equalToConstant: 36),

            replyStickerButton.widthAnchor.constraint(equalToConstant: 36),
            replyStickerButton.heightAnchor.constraint(equalToConstant: 36),

            inlineReplySendButton.widthAnchor.constraint(equalToConstant: 64),
            inlineReplySendButton.heightAnchor.constraint(equalToConstant: 36),

            replyStickerPickerView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyStickerPickerView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyStickerPickerView.topAnchor.constraint(equalTo: replyTextView.bottomAnchor, constant: 10),
            replyStickerPickerView.bottomAnchor.constraint(equalTo: replyEditorContainer.bottomAnchor, constant: -12),
            replyStickerPickerHeightConstraint
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange(_:)),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(postSignatureDisplayDidChange(_:)),
            name: PostSignatureDisplaySettings.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(replyPaginationDisplayDidChange(_:)),
            name: ReplyPaginationDisplaySettings.didChangeNotification,
            object: nil
        )

        reloadTableData()
        updateReplyButtonVisibility()
    }

    @objc
    func refreshCommentsAtEndTapped() {
        AppLog.info(.postDetail, "点击详情评论到底 footer 更新按钮: currentPage=\(currentPage), totalComments=\(comments.count)")
        presenter.didTapRefreshCommentsAtEnd()
    }

    @objc
    func appTextSizeDidChange(_ notification: Notification) {
        invalidateRenderedContentAndReload()
    }

    @objc
    func postSignatureDisplayDidChange(_ notification: Notification) {
        invalidateRenderedContentAndReload()
    }

    @objc
    func replyPaginationDisplayDidChange(_ notification: Notification) {
        reloadTableData()
    }

    private func invalidateRenderedContentAndReload() {
        collectionList.invalidate()
    }

    func configureReplyEditor() {
        configureReplyBar()
        // 提示放在评论栏和渐隐遮罩之上，避免底边被遮罩盖住；仍在编辑器遮罩之下。
        view.insertSubview(toastContainerView, aboveSubview: replyBarView)
        replyTextView.delegate = self
        replyEditorBackdrop.addTarget(self, action: #selector(dismissReplyEditor), for: .touchUpInside)
        view.addSubview(replyEditorBackdrop)
        inlineReplySendButton.addTarget(self, action: #selector(sendReplyTapped), for: .touchUpInside)
        replyStickerButton.addTarget(self, action: #selector(toggleStickerPicker), for: .touchUpInside)
        replyImageUploadButton.addTarget(self, action: #selector(uploadImageTapped), for: .touchUpInside)
        replyStickerPickerView.onSelectSticker = { [weak self] item in
            self?.insertStickerToken(item.token)
        }
        replyContextBar.addSubview(replyContextScrollView)
        replyContextScrollView.addSubview(replyContextStackView)
        replyToolbarSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replyToolbarView.addArrangedSubview(replyImageUploadButton)
        replyToolbarView.addArrangedSubview(replyStickerButton)
        replyToolbarView.addArrangedSubview(replyToolbarSpacer)
        replyPreviewButton.addTarget(self, action: #selector(previewReply), for: .touchUpInside)
        replyToolbarView.addArrangedSubview(replyPreviewButton)
        replyToolbarView.addArrangedSubview(inlineReplySendButton)
        replyEditorContainer.addSubview(replyContextBar)
        replyEditorContainer.addSubview(replyToolbarView)
        replyEditorContainer.addSubview(replyTextView)
        replyEditorContainer.addSubview(replyStickerPickerView)
        view.addSubview(replyEditorContainer)
        applyReplyEditorGlassIfAvailable()
    }

    /// iOS 26 起回复弹窗改用液态玻璃，低版本保留原来的实色卡片。
    private func applyReplyEditorGlassIfAvailable() {
        guard #available(iOS 26.0, *) else { return }
        let glassView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        glassView.isUserInteractionEnabled = false
        glassView.layer.cornerRadius = replyEditorContainer.layer.cornerRadius
        glassView.layer.cornerCurve = .continuous
        glassView.clipsToBounds = true
        glassView.translatesAutoresizingMaskIntoConstraints = false
        replyEditorContainer.insertSubview(glassView, at: 0)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor),
            glassView.topAnchor.constraint(equalTo: replyEditorContainer.topAnchor),
            glassView.bottomAnchor.constraint(equalTo: replyEditorContainer.bottomAnchor)
        ])
        // 玻璃自带边缘高光和阴影，去掉实色背景、描边与投影，避免叠出脏边。
        replyEditorContainer.backgroundColor = .clear
        replyEditorContainer.layer.borderWidth = 0
        replyEditorContainer.layer.shadowOpacity = 0
        // 内部区块改半透明填充色，让玻璃透出来，同时保持输入区可辨认。
        replyTextView.backgroundColor = .tertiarySystemFill
        replyContextBar.backgroundColor = .quaternarySystemFill
        replyStickerPickerView.backgroundColor = .quaternarySystemFill
    }

    func configureDismissKeyboardGesture() {
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboardFromBackgroundTap(_:)))
        tapGesture.cancelsTouchesInView = false
        tapGesture.delegate = self
        view.addGestureRecognizer(tapGesture)
        detailScrollView.keyboardDismissMode = .onDrag
    }

    func configureHeader(_ content: PostDetailHeaderContent) {
        currentHeaderContent = content
        configureNavigationAuthorTitle(with: content)
        updateNavigationAuthorVisibility(contentOffsetY: detailScrollView.contentOffset.y, animated: false)
    }

    func configureNavigationAuthorTitle(with content: PostDetailHeaderContent) {
        navigationAuthorTitleView.configure(
            postID: content.postID,
            authorName: content.authorName,
            avatarURL: content.avatarURL
        )
    }

    func updateNavigationAuthorVisibility(contentOffsetY: CGFloat, animated: Bool = false) {
        guard AuthorDisplayPolicy.isDisplayable(currentHeaderContent?.authorName ?? "") else {
            setNavigationAuthorTitleVisible(false, animated: animated)
            return
        }

        let showThreshold: CGFloat = 72
        let hideThreshold: CGFloat = 24
        let shouldShow = isNavigationAuthorTitleVisible
            ? contentOffsetY > hideThreshold
            : contentOffsetY > showThreshold
        setNavigationAuthorTitleVisible(shouldShow, animated: animated)
    }

    private func setNavigationAuthorTitleVisible(_ isVisible: Bool, animated: Bool) {
        guard isNavigationAuthorTitleVisible != isVisible else { return }
        isNavigationAuthorTitleVisible = isVisible
        navigationAuthorTitleView.setVisible(isVisible, animated: animated)
    }

    func reloadTableData() {
        guard isViewLoaded else { return }
        collectionList.reload()
    }

    func cachedDetailImageSize(for url: URL) -> CGSize? {
        guard let resolvedURL = ImageURLResolver.resolve(url),
              let size = detailImageSizeCache[resolvedURL],
              size.width > 0,
              size.height > 0 else {
            return nil
        }
        return size
    }

    func cacheDetailImageSize(_ size: CGSize, for url: URL) {
        guard size.width > 0,
              size.height > 0,
              let resolvedURL = ImageURLResolver.resolve(url) else {
            return
        }
        detailImageSizeCache[resolvedURL] = size
    }

    #if DEBUG
    var testPendingInitialAnchorID: String? {
        pendingInitialAnchorID
    }
    #endif

    func showLoadingSkeletonIfNeeded() {
        guard hasRenderedDetailContent == false else { return }
        guard displayMode != .skeleton else { return }
        displayMode = .skeleton
        reloadTableData()
    }

    func hideLoadingSkeleton() {
        guard displayMode != .content else { return }
        displayMode = .content
        reloadTableData()
    }

    @objc
    func refreshTapped() {
        presenter.refreshInitialPage()
    }

    @objc
    func loginButtonTapped() {
        presenter.didTapLogin()
    }

}
