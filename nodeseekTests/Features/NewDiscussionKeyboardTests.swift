import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class NewDiscussionKeyboardTests: XCTestCase {
    func testDismissAfterSelectingStickerAndResumeTyping() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let post = EditableDiscussion(postID: -1, title: "标题", content: "正文", category: nil, rank: .everyone, userLevel: 1)
        let navigation = NewDiscussionRouter.createEditModule(editable: post, onSaved: {})
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let editor = try XCTUnwrap(navigation.topViewController)
        window.layoutIfNeeded()
        let body: UITextView = try XCTUnwrap(find(in: editor.view) { $0.accessibilityIdentifier == "new-discussion-body" })
        XCTAssertTrue(body.becomeFirstResponder())
        let toolbar = try XCTUnwrap(body.inputAccessoryView)
        let stickers: UIButton = try XCTUnwrap(find(in: toolbar) { $0.accessibilityLabel == "表情" })
        let dismiss: UIButton = try XCTUnwrap(find(in: toolbar) { $0.accessibilityLabel == "收起键盘" })
        stickers.sendActions(for: .touchUpInside)
        for _ in 0..<100 where body.inputView?.window == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let panel = try XCTUnwrap(body.inputView)
        let grid: UICollectionView = try XCTUnwrap(find(in: panel) { $0.accessibilityIdentifier == "post-detail-sticker-grid" })
        grid.delegate?.collectionView?(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
        let content = try XCTUnwrap(body.text)
        XCTAssertTrue(content.contains(NodeSeekStickerLibrary.defaultPacks[0].items[0].token))
        dismiss.sendActions(for: .touchUpInside)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(body.isFirstResponder)
        XCTAssertLessThanOrEqual(editor.view.keyboardLayoutGuide.layoutFrame.height,
                                 editor.view.safeAreaInsets.bottom + 1)
        XCTAssertTrue(body.becomeFirstResponder())
        XCTAssertNil(body.inputView)
        XCTAssertTrue(body.inputAccessoryView === toolbar)
        body.insertText("续写")
        XCTAssertTrue(body.text.contains("续写"))
        XCTAssertTrue(body.text.contains(NodeSeekStickerLibrary.defaultPacks[0].items[0].token))
        window.endEditing(true)
    }

    private func find<T: UIView>(in view: UIView, matching predicate: (T) -> Bool) -> T? {
        if let match = view as? T, predicate(match) { return match }
        for child in view.subviews {
            if let match = find(in: child, matching: predicate) { return match }
        }
        return nil
    }
}
