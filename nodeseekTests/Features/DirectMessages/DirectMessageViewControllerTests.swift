//
//  DirectMessageViewControllerTests.swift
//  nodeseekTests
//
//  私信会话页：输入、发送、草稿归属、已读、骨架屏和加载更早消息。
//

import Testing
import UIKit
@testable import nodeseek

@Suite(.serialized)
@MainActor
struct DirectMessageViewControllerTests {
    @Test(arguments: ["评论", "示例用户"])
    func systemNotificationLinksOpenNativePages(label: String) async throws {
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true, profileURL: NodeSeekSite.baseURL.appendingPathComponent("space/31037")))
        let messages = StubDirectMessageLoader()
        let history = (1...30).map { id in
            DirectMessage(id: id, senderID: 5230, receiverID: 31037,
                          content: "您的 [评论](/post-123-6#60) 被用户 [示例用户](/space/42) 星辰点赞",
                          createdAt: .now, viewed: 1, isMarkdown: 1)
        }
        messages.historyOverride = .init(success: true, peer: .init(id: 5230, name: "系统通知"), messages: history)
        messages.canFinish = true
        let conversation = DirectMessageViewController(peerID: 5230, name: "系统通知", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), isForeground: { true })
        let navigation = UINavigationController(rootViewController: conversation)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        let table = try #require(conversation.view.firstSubview(of: UITableView.self))
        try await waitUntil(timeoutNanoseconds: 4_000_000_000) {
            table.layoutIfNeeded()
            return table.visibleCells.first?.firstSubview(of: DetailSelectableTextView.self) != nil
        }
        // 先回到最早的通知，验证从目标页返回不会跳到最新消息。
        _ = table.delegate?.scrollViewShouldScrollToTop?(table)
        table.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
        table.layoutIfNeeded()
        let offset = table.contentOffset.y
        let text = try #require(table.visibleCells.first?.firstSubview(of: DetailSelectableTextView.self))
        let elements = try #require(text.superview?.accessibilityElements as? [UIAccessibilityElement])
        let link = try #require(elements.first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.link) })
        #expect(link.accessibilityActivate())
        if label == "评论" {
            let detail = try #require(navigation.topViewController as? PostDetailViewController)
            #expect(detail.sourcePostURL?.path == "/post-123-6")
            #expect(detail.initialPage == 6)
            #expect(detail.pendingInitialAnchorID == "60")
        } else {
            try #require(navigation.topViewController is UserProfileViewController)
        }
        try await waitUntil(timeoutNanoseconds: 3_000_000_000) { navigation.transitionCoordinator == nil }
        navigation.popViewController(animated: false)
        #expect(navigation.topViewController === conversation)
        try await waitUntil { messages.completedLoadCount >= 2 }
        table.layoutIfNeeded()
        #expect(abs(table.contentOffset.y - offset) < 1)
    }

    @Test func visibleConversationIsKnownOnlyWhileThePageIsOnScreen() async throws {
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: DirectMessageDrafts(), isForeground: { true })
        #expect(DirectMessageViewController.visibleConversation == nil)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await waitUntil { DirectMessageViewController.visibleConversation?.peer == 14496 }
        try await waitUntil { DirectMessageViewController.visibleConversation?.owner == 31037 }

        window.rootViewController = UIViewController()
        try await waitUntil { DirectMessageViewController.visibleConversation == nil }
    }

    @Test func submitArrowStaysVisibleOnTheInvertedButtonInDarkMode() async throws {
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let drafts = DirectMessageDrafts()
        drafts.edit("你好", for: key)
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let submit = try #require(controller.view.notificationTestView(identifier: "direct-message-submit") as? UIButton)
        try await waitUntil { submit.isEnabled }

        let config = try #require(submit.configuration)
        // 按钮放在玻璃效果里，.systemBackground 会被玻璃画成白色，白底白箭头就看不见了。
        #expect(config.baseForegroundColor != .systemBackground)
        var white: CGFloat = 1
        config.baseForegroundColor?.resolvedColor(with: submit.traitCollection).getWhite(&white, alpha: nil)
        #expect(white < 0.2)
    }

    @Test func chatComposerGivesRemainingWidthToInputInEveryDeliveryState() async throws {
        let drafts = DirectMessageDrafts()
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(
            peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 912))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let input = try #require(controller.view.notificationTestView(identifier: "direct-message-input") as? UITextView)
        let button = try #require(controller.view.notificationTestView(identifier: "direct-message-submit") as? UIButton)
        let addImage = try #require(controller.view.notificationTestView(identifier: "direct-message-add-image") as? UIButton)
        try await waitUntil { input.isEditable }

        for delivery in [DirectMessageDrafts.Delivery.idle, .sending, .awaitingSync, .checking, .failed("发送失败"), .unconfirmed] {
            drafts[key] = .init(text: delivery == .idle ? "" : "第一行\n第二行", delivery: delivery)
            controller.additionalSafeAreaInsets.bottom = 310
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()

            // 胶囊里还放着表情按钮，输入框仍要留出足够宽度。
            #expect(input.bounds.width >= 240)
            #expect(addImage.bounds.width >= 44)
            #expect(button.bounds.width >= 44)
            if delivery == .idle || delivery == .sending {
                #expect(abs(button.bounds.width - 44) <= 1)
            }
            let inputBottom = input.convert(input.bounds, to: controller.view).maxY
            let keyboardTop = controller.view.keyboardLayoutGuide.layoutFrame.minY
            #expect(inputBottom <= keyboardTop)
        }

        let url = try #require(URL(string: "https://fixture.invalid/photo.png"))
        drafts[key] = .init(text: "草稿", attachments: [
            .init(id: "photo", thumbnail: UIImage(systemName: "photo"), state: .ready(url))
        ])
        controller.view.layoutIfNeeded()
        let strip = try #require(controller.view.notificationTestView(identifier: "direct-message-attachments"))
        let remove = try #require(controller.view.notificationTestView(identifier: "direct-message-attachment-remove") as? UIButton)
        #expect(!strip.isHidden)
        #expect(strip.convert(strip.bounds, to: controller.view).maxY < input.convert(input.bounds, to: controller.view).minY)
        remove.sendActions(for: .touchUpInside)
        #expect(strip.isHidden)
        #expect(input.text == "草稿")
    }

    @Test func stickerPanelReplacesKeyboardAndInsertsTokenIntoDraft() async throws {
        let drafts = DirectMessageDrafts()
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(
            peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let input = try #require(controller.view.notificationTestView(identifier: "direct-message-input") as? UITextView)
        let sticker = try #require(controller.view.notificationTestView(identifier: "direct-message-sticker") as? UIButton)
        try await waitUntil { input.isEditable }
        drafts[key] = .init(text: "太香了")
        #expect(input.text == "太香了")
        #expect(sticker.accessibilityLabel == DirectMessageL10n.text("表情"))

        sticker.sendActions(for: .touchUpInside)
        try await waitUntil(timeoutNanoseconds: 3_000_000_000) { input.inputView != nil }
        #expect(sticker.accessibilityLabel == DirectMessageL10n.text("文字键盘"))
        let grid = try #require(input.inputView?.notificationTestView(identifier: "post-detail-sticker-grid") as? UICollectionView)
        input.selectedRange = NSRange(location: (input.text as NSString).length, length: 0)
        grid.delegate?.collectionView?(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
        #expect(input.text == "太香了 :ac01: ")
        #expect(drafts[key].text == "太香了 :ac01: ")

        sticker.sendActions(for: .touchUpInside)
        #expect(input.inputView == nil)
        #expect(sticker.accessibilityLabel == DirectMessageL10n.text("表情"))
    }

    @Test(arguments: [false, true])
    func chatSendWaitsForFreshHistoryAndKeepsTheCorrectDeliveryState(confirmed: Bool) async throws {
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let drafts = DirectMessageDrafts()
        drafts.edit("原文", for: key)
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        messages.sendError = confirmed ? nil : DirectMessageError.unconfirmed
        let controller = DirectMessageViewController(peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let submit = try #require(controller.view.notificationTestView(identifier: "direct-message-submit") as? UIButton)
        let table = try #require(controller.view.firstSubview(of: UITableView.self))
        try await waitUntil { submit.isEnabled }

        messages.canFinish = false
        table.refreshControl?.sendActions(for: .valueChanged)
        try await waitUntil { messages.loadCount == 2 }
        submit.sendActions(for: .touchUpInside)
        let waiting: DirectMessageDrafts.Delivery = confirmed ? .awaitingSync : .checking
        try await waitUntil { drafts[key].delivery == waiting }
        #expect(drafts[key].text == (confirmed ? "" : "原文"))
        #expect(drafts.beginSending(key) == nil)
        if !confirmed { #expect(!submit.isEnabled) }

        // 发送之前已在途的旧响应不能结束发送后的回查。
        messages.pauseLoadNumber = 3
        messages.canFinish = true
        try await waitUntil { messages.loadCount == 3 }
        #expect(drafts[key].delivery == waiting)
        messages.error = URLError(.notConnectedToInternet)
        messages.pauseLoadNumber = nil
        try await waitUntil { table.refreshControl?.isRefreshing == false && messages.completedLoadCount == 3 }
        if confirmed {
            #expect(drafts[key].delivery == .awaitingSync)
            let status = try #require(controller.view.notificationTestView(identifier: "direct-message-delivery-status") as? UILabel)
            #expect(status.text == DirectMessageL10n.text("已发送，待同步"))
            messages.error = nil
            submit.sendActions(for: .touchUpInside)
            try await waitUntil { drafts[key].delivery == .idle }
        } else {
            try await waitUntil { drafts[key].delivery == .unconfirmed }
            #expect(drafts[key].text == "原文")
            #expect(submit.isEnabled)
        }
        #expect(messages.sent == ["原文"])
    }

    @Test func chatRejectsTypingWhileSendingSoTextIsNotLost() async throws {
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let drafts = DirectMessageDrafts()
        drafts.edit("原文", for: key)
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let submit = try #require(controller.view.notificationTestView(identifier: "direct-message-submit") as? UIButton)
        let input = try #require(controller.view.firstSubview(of: UITextView.self))
        try await waitUntil { submit.isEnabled }
        let range = NSRange(location: 0, length: 0)
        #expect(controller.textView(input, shouldChangeTextIn: range, replacementText: "下"))

        let submission = try #require(drafts.beginSending(key))
        #expect(!controller.textView(input, shouldChangeTextIn: range, replacementText: "下"))
        drafts.finishSending(key, submission: submission, delivery: .failed("发送失败"))
        #expect(drafts[key].text == "原文")
        #expect(controller.textView(input, shouldChangeTextIn: range, replacementText: "下"))
    }

    @Test(arguments: [false, true])
    func chatHidesOldDraftOnSessionChangeAndRestoresOnlyForItsOwner(sameOwner: Bool) async throws {
        let key = DirectMessageDrafts.Key(owner: 31037, peer: 14496)
        let store = makeCurrentAccountStore()
        await store.save(.init(displayName: "我", isLoggedIn: true,
                               profileURL: URL(string: "https://www.nodeseek.com/space/31037")))
        let drafts = DirectMessageDrafts()
        let url = try #require(URL(string: "https://fixture.invalid/photo.png"))
        drafts[key] = .init(text: "私有草稿", attachments: [
            .init(id: "photo", thumbnail: UIImage(systemName: "photo"), state: .ready(url))
        ])
        let messages = StubDirectMessageLoader()
        messages.canFinish = true
        let controller = DirectMessageViewController(peerID: key.peer, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), drafts: drafts, isForeground: { true })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            window.isHidden = true
        }
        let input = try #require(controller.view.notificationTestView(identifier: "direct-message-input") as? UITextView)
        let strip = try #require(controller.view.notificationTestView(identifier: "direct-message-attachments"))
        let table = try #require(controller.view.firstSubview(of: UITableView.self))
        let state = try #require(controller.view.notificationTestView(identifier: "direct-message-state-message") as? UILabel)
        try await waitUntil { input.text == "私有草稿" && table.numberOfRows(inSection: 0) == 3 }
        let uid = sameOwner ? key.owner : 31038
        await store.replaceSnapshot(.init(displayName: "已登录", isLoggedIn: true,
                                          profileURL: URL(string: "https://www.nodeseek.com/space/\(uid)")))
        NotificationCenter.default.post(name: .nodeSeekAccountSessionDidChange, object: nil)
        #expect(input.text.isEmpty)
        #expect(strip.isHidden && table.isHidden)

        if sameOwner {
            try await waitUntil { input.text == "私有草稿" && !strip.isHidden && !table.isHidden }
        } else {
            try await waitUntil { state.text == DirectMessageL10n.text("会话账号已切换") }
            #expect(input.text.isEmpty)
            #expect(table.isHidden && table.numberOfRows(inSection: 0) == 0)
            #expect(messages.loadCount == 1)
        }
        #expect(drafts[key].text == "私有草稿")
        #expect(drafts[key].attachments.map(\.id) == ["photo"])
    }

    @Test func privateChatMarksOnlyIncomingUnreadOnceHistoryLoads() async throws {
        let notifications = StubNotificationViewClient(unreadCount: .zero)
        let store = makeCurrentAccountStore()
        await store.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let messages = StubDirectMessageLoader()
        let controller = DirectMessageViewController(
            peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: notifications, isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            window.isHidden = true
        }
        let skeleton = try #require(controller.view.notificationTestView(identifier: "direct-message-skeleton"))
        #expect(!skeleton.isHidden)
        #expect(await notifications.markViewedCalls().isEmpty)
        messages.canFinish = true
        try await waitUntilAsync(timeoutNanoseconds: 3_000_000_000) {
            await notifications.markViewedCalls() == [StubNotificationViewClient.MarkViewedCall(ids: [920], tab: .message)]
        }
        #expect(skeleton.isHidden)
    }

    @Test func privateChatSkeletonReturnsOnRetryAndYieldsToEmptyState() async throws {
        let store = makeCurrentAccountStore()
        await store.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let messages = StubDirectMessageLoader()
        messages.error = URLError(.notConnectedToInternet)
        let controller = DirectMessageViewController(
            peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            window.isHidden = true
        }

        let skeleton = try #require(controller.view.notificationTestView(identifier: "direct-message-skeleton"))
        let retry = try #require(controller.view.notificationTestView(identifier: "direct-message-state-action") as? UIButton)
        let message = try #require(controller.view.notificationTestView(identifier: "direct-message-state-message") as? UILabel)
        #expect(!skeleton.isHidden)
        #expect(retry.isHidden)

        messages.canFinish = true
        try await waitUntil { !retry.isHidden }
        #expect(skeleton.isHidden)

        messages.canFinish = false
        messages.error = nil
        messages.historyOverride = .init(success: true, peer: .init(id: 14496, name: "林舟"), messages: [])
        retry.sendActions(for: .touchUpInside)
        #expect(!skeleton.isHidden)
        #expect(retry.isHidden)
        messages.canFinish = true
        try await waitUntil { message.text == DirectMessageL10n.text("还没有私信") }
        #expect(skeleton.isHidden)

        messages.canFinish = false
        let table = try #require(controller.view.firstSubview(of: UITableView.self))
        table.refreshControl?.sendActions(for: .valueChanged)
        #expect(skeleton.isHidden)
        #expect(message.text == DirectMessageL10n.text("还没有私信"))
    }

    @Test func leavingWhileEarlierRowsLoadStillFinishesThemWithContent() async throws {
        let store = makeCurrentAccountStore()
        await store.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let rows = (1...45).map { id in
            """
            {"id":\(id),"sender_id":31037,"receiver_id":14496,"content":"历史消息 \(id)","created_at":0,"viewed":1,"is_markdown":0}
            """
        }
        let fixture = """
        {"success":true,"talkTo":{"member_id":14496,"member_name":"林舟"},"msgArray":[\(rows.joined(separator: ","))]}
        """
        let messages = StubDirectMessageLoader()
        messages.historyOverride = try JSONDecoder().decode(DirectMessageHistory.self, from: Data(fixture.utf8))
        messages.canFinish = true
        let controller = DirectMessageViewController(
            peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let table = try #require(controller.view.firstSubview(of: UITableView.self))
        try await waitUntil { table.numberOfRows(inSection: 0) == 31 }

        // 点「加载更早消息」后马上离开再回来（比如点进对方主页又返回）。
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        table.layoutIfNeeded()
        table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()

        try await waitUntil { table.numberOfRows(inSection: 0) == 45 }
        table.layoutIfNeeded()
        let visible = table.visibleCells.compactMap { $0 as? DirectMessageCell }
        #expect(!visible.isEmpty)
        for cell in visible {
            let body = try #require(cell.firstSubview(of: DetailBlockStack.self))
            #expect(!body.arrangedSubviews.isEmpty, "\(cell.accessibilityIdentifier ?? "") 气泡为空")
        }
    }

    @Test func loadingEarlierChatRowsPreservesTheVisibleMessagePosition() async throws {
        let store = makeCurrentAccountStore()
        await store.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let rows = (1...45).map { id in
            """
            {"id":\(id),"sender_id":31037,"receiver_id":14496,"content":"历史消息 \(id)","created_at":0,"viewed":1,"is_markdown":0}
            """
        }
        let fixture = """
        {"success":true,"talkTo":{"member_id":14496,"member_name":"林舟"},"msgArray":[\(rows.joined(separator: ","))]}
        """
        let messages = StubDirectMessageLoader()
        messages.historyOverride = try JSONDecoder().decode(DirectMessageHistory.self, from: Data(fixture.utf8))
        messages.canFinish = true
        let controller = DirectMessageViewController(
            peerID: 14496, name: "林舟", accountStore: store, client: messages,
            notifications: StubNotificationViewClient(unreadCount: .zero), isForeground: { true }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            window.isHidden = true
        }
        let table = try #require(controller.view.firstSubview(of: UITableView.self))
        try await waitUntil { table.numberOfRows(inSection: 0) == 31 }
        controller.additionalSafeAreaInsets.bottom = 310
        controller.view.layoutIfNeeded()
        let lastRow = IndexPath(row: 30, section: 0)
        try await waitUntil { table.indexPathsForVisibleRows?.contains(lastRow) == true }
        #expect(table.rectForRow(at: lastRow).maxY <= table.bounds.maxY + 1)
        controller.additionalSafeAreaInsets.bottom = 0
        controller.view.layoutIfNeeded()
        await Task.yield()
        let oldIndex = IndexPath(row: 1, section: 0)
        table.setContentOffset(CGPoint(x: 0, y: 18), animated: false)
        table.layoutIfNeeded()
        let oldPosition = table.rectForRow(at: oldIndex).minY - table.contentOffset.y
        table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitUntil { table.numberOfRows(inSection: 0) == 45 }
        let newIndex = IndexPath(row: 15, section: 0)
        #expect(table.cellForRow(at: newIndex)?.accessibilityIdentifier == "direct-message-row-16")
        let newPosition = table.rectForRow(at: newIndex).minY - table.contentOffset.y
        #expect(abs(newPosition - oldPosition) <= 2)
    }
}

private extension UIView {
    func firstSubview<View: UIView>(of type: View.Type) -> View? {
        if let view = self as? View { return view }
        for subview in subviews {
            if let match = subview.firstSubview(of: type) { return match }
        }
        return nil
    }
}

@MainActor
private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping @MainActor () -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if condition() { return }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
    throw NotificationTestError.timedOut
}
