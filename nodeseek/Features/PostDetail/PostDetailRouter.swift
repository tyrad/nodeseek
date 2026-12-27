//
//  PostDetailRouter.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation
import UIKit

class PostDetailRouter: PostDetailRouterProtocol {
    
    // MARK: - Properties
    weak var viewController: UIViewController?
    
    // MARK: - Static Methods
    static func createModule(
        post: PostSummary? = nil,
        page: Int = 1,
        initialAnchorID: String? = nil,
        opensFromReadLater: Bool = false
    ) -> UIViewController {
        let router = PostDetailRouter()
        let interactor = PostDetailInteractor(
            post: post,
            actionPagePreparer: WebViewPostActionPagePreparer(),
            page: page
        )
        let presenter = PostDetailPresenter(
            interactor: interactor,
            router: router,
            initialPage: page,
            visitedStore: VisitedPostStore.shared,
            fallsBackToFirstPage: opensFromReadLater
        )
        
        interactor.presenter = presenter
        
        let view = PostDetailViewController(
            presenter: presenter,
            initialHeader: post.map(PostDetailHeaderContent.init(post:)),
            sourcePostURL: post?.url,
            currentPage: page,
            initialAnchorID: initialAnchorID
        )
        view.tracksReadLaterPage = opensFromReadLater
        
        presenter.setView(view)
        router.viewController = view
        
        return view
    }

    func presentEditPost(_ editable: EditableDiscussion, onSaved: @escaping () -> Void) {
        let editor = NewDiscussionRouter.createEditModule(editable: editable, onSaved: onSaved)
        viewController?.present(editor, animated: true)
    }

    func presentEditComment(_ editable: EditableComment, onSaved: @escaping () -> Void) {
        let editor = NewDiscussionRouter.createEditModule(editable: editable, onSaved: onSaved)
        viewController?.present(editor, animated: true)
    }

    func navigateToLogin(onClose: @escaping @MainActor () -> Void) {
        LoginWebViewController.open(from: viewController, onClose: onClose)
    }

    func presentThreadedReplies(rootComment: Comment, coordinator: ThreadedReplyCoordinator) {
        guard let detailVC = viewController as? PostDetailViewController else { return }
        let sheetVC = ThreadedRepliesSheetViewController(
            rootComment: rootComment,
            coordinator: coordinator,
            renderer: detailVC.collectionList.renderer,
            onLink: { [weak detailVC] url in
                detailVC?.dismiss(animated: true) {
                    detailVC?.handleContentLinkTap(url)
                }
            },
            onAuthorTapped: { [weak detailVC] profileURL in
                detailVC?.dismiss(animated: true) {
                    detailVC?.openUserInfo(profileURL: profileURL)
                }
            },
            onRequireLogin: { [weak detailVC] in
                detailVC?.dismiss(animated: true) {
                    detailVC?.presenter.didTapLogin()
                }
            },
            imageSize: { [weak detailVC] url in detailVC?.cachedDetailImageSize(for: url) },
            onImageSize: { [weak detailVC] url, size in detailVC?.cacheDetailImageSize(size, for: url) }
        )
        sheetVC.modalPresentationStyle = .pageSheet
        if let sheet = sheetVC.sheetPresentationController {
            sheet.detents = Self.readingSheetDetents(for: detailVC.traitCollection)
            sheet.selectedDetentIdentifier = sheetVC.initialPreferredDetentIdentifier(
                in: detailVC.view.bounds.size,
                safeAreaInsets: detailVC.view.safeAreaInsets
            )
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
            sheet.preferredCornerRadius = 18
        }
        detailVC.present(sheetVC, animated: true)
    }

    static func readingSheetDetents(for traits: UITraitCollection) -> [UISheetPresentationController.Detent] {
        let detents: [UISheetPresentationController.Detent] = [.medium(), .large()]
        if #available(iOS 26.1, *), traits.userInterfaceStyle == .dark {
            for detent in detents {
                detent.backgroundEffect = UIColorEffect(color: .systemBackground)
            }
        }
        return detents
    }
}
