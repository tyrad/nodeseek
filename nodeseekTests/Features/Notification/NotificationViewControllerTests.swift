//
//  NotificationViewControllerTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/6/8.
//

import TabStripKit
import Testing
import UIKit
@testable import nodeseek

@Suite(.serialized)
@MainActor
struct NotificationViewControllerTests {
    @Test(arguments: [NodeSeekNotificationTab.atMe, .reply])
    func initialTabSelectsAndLoadsOnlyTarget(tab: NodeSeekNotificationTab) async throws {
        let client = StubNotificationViewClient(unreadCount: .zero)
        let viewController = NotificationViewController(
            initialTab: tab, client: client, currentAccountStore: makeCurrentAccountStore()
        )
        viewController.loadViewIfNeeded()
        let control = try #require(viewController.view.firstSubview(of: UISegmentedControl.self))
        #expect(control.selectedSegmentIndex == tab.rawValue)
        try await waitUntilAsync { await client.loadedTabs().isEmpty == false }
        #expect(await client.loadedTabs() == [tab])
    }

    @Test func rapidSegmentTapsImmediatelyShowTheSelectedList() throws {
        let screen = try makeNotificationScreen(client: StubNotificationViewClient(unreadCount: .zero))
        defer { screen.window.isHidden = true }

        for tab in [NodeSeekNotificationTab.reply, .message, .atMe, .message, .reply] {
            screen.select(tab)
            #expect(!screen.pager.isTransitioning)
            #expect(screen.pager.visibleID == tab)
            #expect(screen.control.selectedSegmentIndex == tab.rawValue)
        }
    }

    @Test func previewDoesNotLoadOrOpenRowsUntilPagingCommits() async throws {
        let client = StubNotificationViewClient(
            unreadCount: .zero,
            atMeRecords: [makeNotificationRecord(id: 1, viewed: 0)],
            replyRecords: [makeNotificationRecord(id: 2, viewed: 0)]
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }

        let pager = screen.systemPager
        let source = try #require(pager.dataSource)
        let delegate = try #require(pager.delegate)
        let firstPage = try #require(pager.viewControllers?.first)
        let firstTable = screen.table
        let replyPage = try #require(source.pageViewController(pager, viewControllerAfter: firstPage))
        let messagePage = try #require(source.pageViewController(pager, viewControllerAfter: replyPage))
        #expect(source.pageViewController(pager, viewControllerBefore: firstPage) == nil)
        #expect(source.pageViewController(pager, viewControllerAfter: messagePage) == nil)
        replyPage.loadViewIfNeeded()

        delegate.pageViewController?(pager, willTransitionTo: [replyPage])
        screen.select(.message)
        screen.controller.tableView(firstTable, didSelectRowAt: IndexPath(row: 0, section: 0))
        #expect(screen.control.selectedSegmentIndex == NodeSeekNotificationTab.atMe.rawValue)
        #expect(screen.controller.navigationController?.topViewController === screen.controller)
        delegate.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: [firstPage], transitionCompleted: false)
        try await waitUntil { !screen.pager.isTransitioning }
        #expect(screen.pager.visibleID == .atMe)
        #expect(screen.control.selectedSegmentIndex == NodeSeekNotificationTab.atMe.rawValue)
        #expect(await client.loadedTabs() == [.atMe])
        #expect(await client.markViewedCalls().isEmpty)

        delegate.pageViewController?(pager, willTransitionTo: [replyPage])
        screen.select(.message)
        pager.setViewControllers([replyPage], direction: .forward, animated: false)
        delegate.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: [firstPage], transitionCompleted: true)
        try await waitUntil { !screen.pager.isTransitioning }
        #expect(screen.pager.visibleID == .reply)
        #expect(screen.control.selectedSegmentIndex == NodeSeekNotificationTab.reply.rawValue)
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        #expect(screen.table !== firstTable)
        #expect(await client.loadedTabs() == [.atMe, .reply])
    }

    @Test(arguments: NodeSeekNotificationTab.allCases)
    func switchingToUnloadedTabClearsRowsBeforeScrolling(tab: NodeSeekNotificationTab) async throws {
        let notifications = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let messages = NotificationLoadQueue<[NodeSeekMessageConversationRecord]>()
        let records = (0..<80).map { makeNotificationRecord(id: 3_000_000 + $0, viewed: 1) }
        let client = StubNotificationViewClient(
            unreadCount: .zero,
            atMeRecords: records,
            replyRecords: records,
            atMeLoads: tab == .atMe ? notifications : nil,
            replyLoads: tab == .reply ? notifications : nil,
            messageLoads: tab == .message ? messages : nil
        )
        let screen = try makeNotificationScreen(client: client, initialTab: tab == .atMe ? .reply : .atMe)
        defer {
            screen.window.isHidden = true
            Task {
                await notifications.finishAll(returning: [])
                await messages.finishAll(returning: [])
            }
        }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 80 }
        screen.window.layoutIfNeeded()
        let previousTable = screen.table
        previousTable.setContentOffset(CGPoint(x: 0, y: 500), animated: false)
        try await Task.sleep(nanoseconds: 100_000_000)
        let previousOffset = previousTable.contentOffset.y
        #expect(previousOffset > 0)

        screen.select(tab)

        #expect(screen.table.numberOfRows(inSection: 0) == 0)
        #expect(screen.controller.tableView(screen.table, numberOfRowsInSection: 0) == 0)
        // 保留真实滚动与预取路径，回归 TestFlight 中的数组越界。
        screen.table.setContentOffset(CGPoint(x: 0, y: 900), animated: true)
        try await Task.sleep(nanoseconds: 400_000_000)
        if tab == .message {
            let id = try await nextLoadID(in: messages)
            await messages.complete(id: id, returning: [])
        } else {
            let id = try await nextLoadID(in: notifications)
            await notifications.complete(id: id, returning: [])
        }
        try await waitUntil { screen.table.backgroundView is UILabel }
        #expect(screen.table.numberOfRows(inSection: 0) == 0)
        #expect(screen.table !== previousTable)

        screen.select(tab == .atMe ? .reply : .atMe)
        screen.window.layoutIfNeeded()
        #expect(screen.table === previousTable)
        #expect(screen.table.numberOfRows(inSection: 0) == 80)
        #expect(abs(screen.table.contentOffset.y - previousOffset) < 1)
    }

    @Test(arguments: NodeSeekNotificationTab.allCases)
    func staleCellRequestsAreIgnoredDuringLoadingAndOutsideCurrentRows(tab: NodeSeekNotificationTab) async throws {
        let notifications = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let messages = NotificationLoadQueue<[NodeSeekMessageConversationRecord]>()
        let client = StubNotificationViewClient(
            unreadCount: .zero,
            atMeLoads: tab == .atMe ? notifications : nil,
            replyLoads: tab == .reply ? notifications : nil,
            messageLoads: tab == .message ? messages : nil
        )
        let screen = try makeNotificationScreen(client: client, initialTab: tab)
        defer { screen.window.isHidden = true }
        let loadingCell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(type(of: loadingCell) == UITableViewCell.self)

        if tab == .message {
            let id = try await nextLoadID(in: messages)
            await messages.complete(id: id, returning: [makeMessageRecord()])
        } else {
            let id = try await nextLoadID(in: notifications)
            await notifications.complete(id: id, returning: [makeNotificationRecord(id: 1, viewed: 1)])
        }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        let staleCell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 20, section: 0))
        #expect(type(of: staleCell) == UITableViewCell.self)
        let validCell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(type(of: validCell) != UITableViewCell.self)
    }

    @Test(arguments: [false, true])
    func markAllClearsEachSuccessfulCategoryFromTheMentionsTab(replyFails: Bool) async throws {
        let unread = NodeSeekNotificationUnreadCount(message: 2, atMe: 1, reply: 1, all: 4)
        let client = StubNotificationViewClient(unreadCount: unread, failingBulkTab: replyFails ? .reply : nil)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.control.titleForSegment(at: 2) == "私信 2" }

        try screen.tapMarkAll()
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(screen.control.titleForSegment(at: 0) == "@我")
        #expect(screen.control.titleForSegment(at: 1) == (replyFails ? "回复主题 1" : "回复主题"))
        #expect(screen.control.titleForSegment(at: 2) == "私信")
    }

    @Test func switchingAccountDuringUnreadQueryStopsBulkRead() async throws {
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: .zero, unreadLoads: counts)
        let store = makeCurrentAccountStore()
        let screen = try makeNotificationScreen(client: client, accountStore: store)
        defer { screen.window.isHidden = true }
        await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)

        try screen.tapMarkAll()
        let preCheck = try await nextLoadID(in: counts)
        _ = await store.rotateSessionID()
        await counts.complete(id: preCheck, returning: .zero)
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(await client.markAllTabs().isEmpty)
        await counts.finishAll(returning: .zero)
    }

    @Test func expiredUnreadCheckStopsMarkAllBeforeAnySubmission() async throws {
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: .zero, unreadLoads: counts)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)
        try screen.tapMarkAll()
        await counts.fail(id: try await nextLoadID(in: counts), error: NodeSeekNotificationClientError.sessionExpired)
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(await client.markAllTabs().isEmpty)
        await counts.finishAll(returning: .zero)
        #expect(screen.controller.view.notificationTestView(identifier: "notification-login-view")?.isHidden == false)
    }

    @Test func markAllSubmitsOnlyCategoriesWithServerUnread() async throws {
        // 本地显示 @我 1，服务端实际只有私信 1：以服务端为准
        let local = NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1)
        let server = NodeSeekNotificationUnreadCount(message: 1, atMe: 0, reply: 0, all: 1)
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: local, unreadLoads: counts)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        await counts.complete(id: try await nextLoadID(in: counts), returning: local)
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我 1" }

        try screen.tapMarkAll()
        await counts.complete(id: try await nextLoadID(in: counts), returning: server)
        let afterRead = try await nextLoadID(in: counts)
        #expect(await client.markAllTabs() == [.message])
        await counts.complete(id: afterRead, returning: .zero)
        try await waitUntil { screen.markAllButton?.isEnabled == true }
    }

    @Test(arguments: [false, true])
    func markAllSubmitsEveryCategoryWhenServerCountIsZeroOrUnavailable(queryFails: Bool) async throws {
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: .zero, unreadLoads: counts)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)

        try screen.tapMarkAll()
        let preCheck = try await nextLoadID(in: counts)
        if queryFails {
            await counts.fail(id: preCheck)
        } else {
            await counts.complete(id: preCheck, returning: .zero)
        }
        let afterRead = try await nextLoadID(in: counts)
        #expect(await client.markAllTabs() == [.atMe, .reply, .message])
        await counts.complete(id: afterRead, returning: .zero)
        try await waitUntil { screen.markAllButton?.isEnabled == true }
    }

    @Test func oldRefreshCannotRestoreBadgeAfterMarkAllRead() async throws {
        let one = NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1)
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: one, unreadLoads: counts)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: counts)
        await counts.complete(id: initial, returning: one)
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我 1" }

        screen.refresh()
        let older = try await nextLoadID(in: counts)
        try screen.tapMarkAll()
        let preCheck = try await nextLoadID(in: counts, excluding: [older])
        await counts.complete(id: preCheck, returning: one)
        let afterRead = try await nextLoadID(in: counts, excluding: [older])
        await counts.complete(id: afterRead, returning: .zero)
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我" }
        await counts.complete(id: older, returning: one)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(screen.control.titleForSegment(at: 0) == "@我")
    }

    @Test func olderRefreshDoesNotReplaceNewerRows() async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let client = StubNotificationViewClient(unreadCount: .zero, atMeLoads: loads)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: loads)
        await loads.complete(id: initial, returning: [makeNotificationRecord(id: 1, viewed: 1)])
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }

        screen.refresh()
        let older = try await nextLoadID(in: loads)
        screen.refresh()
        let newer = try await nextLoadID(in: loads, excluding: [older])
        await loads.complete(id: newer, returning: [
            makeNotificationRecord(id: 2, viewed: 1), makeNotificationRecord(id: 3, viewed: 1)
        ])
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 2 }
        await loads.complete(id: older, returning: [])
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(screen.controller.tableView(screen.table, numberOfRowsInSection: 0) == 2)
        #expect(screen.table.numberOfRows(inSection: 0) == 2)
    }

    @Test func returningToCachedTabDiscardsPendingRefresh() async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let client = StubNotificationViewClient(
            unreadCount: .zero, replyRecords: [makeNotificationRecord(id: 2, viewed: 1)], atMeLoads: loads
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: loads)
        await loads.complete(id: initial, returning: [makeNotificationRecord(id: 1, viewed: 1)])
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        screen.select(.reply)
        try await waitUntil {
            screen.table.numberOfRows(inSection: 0) == 1 && screen.table.backgroundView == nil
        }
        screen.select(.atMe)
        screen.refresh()
        let pending = try await nextLoadID(in: loads)
        screen.select(.reply)
        screen.select(.atMe)
        await loads.complete(id: pending, returning: [])
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(screen.controller.tableView(screen.table, numberOfRowsInSection: 0) == 1)
        #expect(screen.table.numberOfRows(inSection: 0) == 1)
    }

    @Test func obsoleteFailureDoesNotEndCurrentRefresh() async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let client = StubNotificationViewClient(unreadCount: .zero, atMeLoads: loads)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: loads)
        await loads.complete(id: initial, returning: [makeNotificationRecord(id: 1, viewed: 1)])
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        screen.refresh()
        let older = try await nextLoadID(in: loads)
        screen.refresh()
        let current = try await nextLoadID(in: loads, excluding: [older])
        try #require(screen.table.refreshControl?.isRefreshing == true)
        await loads.fail(id: older)
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(screen.table.refreshControl?.isRefreshing == true)
        #expect(screen.table.numberOfRows(inSection: 0) == 1)
        await loads.complete(id: current, returning: [])
        try await waitUntil { screen.table.backgroundView is UILabel }
        #expect(screen.table.refreshControl?.isRefreshing == false)
        #expect(screen.table.numberOfRows(inSection: 0) == 0)
    }

    @Test(arguments: [true, false])
    func loggedOutActionsPromptForLoginWithoutSubmitting(bulk: Bool) async throws {
        let client = StubNotificationViewClient(
            unreadCount: .zero, atMeRecords: [makeNotificationRecord(id: 1, viewed: 0)]
        )
        let screen = try makeNotificationScreen(client: client, isLoggedIn: false)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        if bulk {
            try screen.tapMarkAll()
        } else {
            let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
            let button = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
            button.sendActions(for: .touchUpInside)
        }
        let login = try #require(screen.controller.view.notificationTestView(identifier: "notification-login-view"))
        try await waitUntil { !login.isHidden }
        #expect(await client.markAllTabs().isEmpty)
        #expect(await client.markViewedCallCount() == 0)
    }

    @Test(arguments: [false, true])
    func expiredListOverridesCachedLoginAndBlocksMarkAll(duringPrecheck: Bool) async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(unreadCount: .zero, unreadLoads: duringPrecheck ? counts : nil, atMeLoads: loads)
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        if duringPrecheck {
            await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)
            try screen.tapMarkAll()
            try await waitUntilAsync { await counts.pendingIDs().isEmpty == false }
        }
        await loads.fail(id: try await nextLoadID(in: loads), error: NodeSeekNotificationClientError.sessionExpired)
        let login = try #require(screen.controller.view.notificationTestView(identifier: "notification-login-view"))
        let error = try #require(screen.controller.view.notificationTestView(identifier: "notification-error-view"))
        try await waitUntil { !login.isHidden || !error.isHidden }
        #expect(!login.isHidden)
        #expect(login.subviews.contains { ($0 as? UILabel)?.text == NSLocalizedString("登录状态已失效，请重新登录。", comment: "") })
        if duringPrecheck {
            await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)
        } else {
            try screen.tapMarkAll()
        }
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(await client.markAllTabs().isEmpty)
        await counts.finishAll(returning: .zero)
    }

    @Test func expiredFirstSubmissionSkipsRemainingCategories() async throws {
        let client = StubNotificationViewClient(
            unreadCount: .zero, failingBulkTab: .atMe, bulkError: NodeSeekNotificationClientError.sessionExpired
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.backgroundView is UILabel }
        try screen.tapMarkAll()
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(await client.markAllTabs() == [.atMe])
        #expect(screen.controller.view.notificationTestView(identifier: "notification-login-view")?.isHidden == false)
    }

    @Test func failedLoadWhileLoggedOutShowsLoginPrompt() async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let client = StubNotificationViewClient(unreadCount: .zero, atMeLoads: loads)
        let screen = try makeNotificationScreen(client: client, isLoggedIn: false)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: loads)
        await loads.fail(id: initial)

        let loginView = try #require(screen.controller.view.notificationTestView(identifier: "notification-login-view"))
        let errorView = try #require(screen.controller.view.notificationTestView(identifier: "notification-error-view"))
        try await waitUntil { loginView.isHidden == false }
        #expect(errorView.isHidden)
    }

    @Test func failedSingleMarkReadRestoresUnreadCountAndRowState() async throws {
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1),
            atMeRecords: [makeNotificationRecord(id: 3056861, viewed: 0)],
            markViewedError: URLError(.badServerResponse)
        )
        let viewController = NotificationViewController(client: client, currentAccountStore: makeCurrentAccountStore(), isLoggedIn: { true })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let navigationController = UINavigationController(rootViewController: viewController)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        viewController.loadViewIfNeeded()
        let tableView = try #require(viewController.view.firstSubview(of: UITableView.self))
        let segmentedControl = try #require(viewController.view.firstSubview(of: UISegmentedControl.self))
        try await waitUntil {
            tableView.numberOfRows(inSection: 0) == 1
                && segmentedControl.titleForSegment(at: NodeSeekNotificationTab.atMe.rawValue) == "@我 1"
        }

        let cell = viewController.tableView(tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let markReadButton = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        #expect(markReadButton.isHidden == false)
        markReadButton.sendActions(for: .touchUpInside)

        try await waitUntilAsync {
            await client.markViewedCallCount() == 1
        }
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(segmentedControl.titleForSegment(at: NodeSeekNotificationTab.atMe.rawValue) == "@我 1")
        let rollbackCell = viewController.tableView(tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let rollbackButton = try #require(rollbackCell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        #expect(rollbackButton.isHidden == false)
    }

    @Test func failedReadWhenOpeningNotificationLeavesRowAvailableToRetry() async throws {
        let one = NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1)
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(
            unreadCount: one, unreadLoads: counts,
            atMeRecords: [makeNotificationRecord(id: 11, viewed: 0)],
            markViewedError: URLError(.badServerResponse)
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        let initial = try await nextLoadID(in: counts)
        await counts.complete(id: initial, returning: one)
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 && screen.control.titleForSegment(at: 0) == "@我 1" }

        let index = IndexPath(row: 0, section: 0)
        screen.controller.tableView(screen.table, didSelectRowAt: index)
        let afterFailure = try await nextLoadID(in: counts)
        await counts.complete(id: afterFailure, returning: one)
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我 1" }
        let cell = screen.controller.tableView(screen.table, cellForRowAt: index)
        let retry = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        #expect(!retry.isHidden)
    }

    @Test func openingUnreadMentionMarksOtherUnreadMentionsInSamePost() async throws {
        // 同帖被 @ 两次，另有一条其他帖子的未读：只清同帖的两条
        let records = [
            makeNotificationRecord(id: 201, viewed: 0),
            makeNotificationRecord(id: 202, viewed: 0, postID: 999),
            makeNotificationRecord(id: 203, viewed: 0),
            makeNotificationRecord(id: 204, viewed: 1)
        ]
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 3, reply: 0, all: 3),
            atMeRecords: records
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 4 }
        screen.controller.tableView(screen.table, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitUntilAsync {
            await client.markViewedCalls() == [StubNotificationViewClient.MarkViewedCall(ids: [201, 203], tab: .atMe)]
        }
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我 1" }
    }

    @Test func interruptedPageShowsReasonWhenTappingMarkRead() async throws {
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1),
            atMeRecords: [makeNotificationRecord(id: 7, viewed: 0)],
            markViewedError: URLError(.cancelled)
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        let button = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        button.sendActions(for: .touchUpInside)

        try await waitUntil {
            let toast = screen.window.subviews.first { $0.accessibilityIdentifier == BottomToast.accessibilityIdentifier }
            return toast?.subviews.compactMap { ($0 as? UILabel)?.text }.first?
                .contains(NSLocalizedString("通知页加载中断，自动重试后仍未能标记已读。请稍后再试。", comment: "")) == true
        }
    }

    @Test func cancelledRequestDoesNotStopRemainingCategories() async throws {
        let unread = NodeSeekNotificationUnreadCount(message: 1, atMe: 1, reply: 1, all: 3)
        let client = StubNotificationViewClient(
            unreadCount: unread, failingBulkTab: .atMe, bulkError: URLError(.cancelled)
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.control.titleForSegment(at: 2) == "私信 1" }

        try screen.tapMarkAll()
        try await waitUntilAsync { await client.markAllTabs() == [.atMe, .reply, .message] }
        try await waitUntil { screen.markAllButton?.isEnabled == true && screen.control.titleForSegment(at: 2) == "私信" }
        let toast = try #require(screen.window.subviews.first { $0.accessibilityIdentifier == BottomToast.accessibilityIdentifier })
        let labels = toast.subviews.compactMap { ($0 as? UILabel)?.text }
        let text = try #require(labels.first)
        #expect(text.contains(NSLocalizedString("通知页加载中断，自动重试后仍未能标记已读。请稍后再试。", comment: "")))
        #expect(text.contains("GET /notification · NSURLErrorDomain -999"))
        #expect(text.contains("[#"))
    }

    @Test func markAllFailureClearedOnServerShowsSuccess() async throws {
        let unread = NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1)
        let client = StubNotificationViewClient(
            unreadCount: unread, atMeRecords: [makeNotificationRecord(id: 7, viewed: 0)],
            failingBulkTab: .atMe, failsAfterServerApplied: true
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 && screen.control.titleForSegment(at: 0) == "@我 1" }

        try screen.tapMarkAll()
        try await waitUntil { screen.markAllButton?.isEnabled == true && screen.control.titleForSegment(at: 0) == "@我" }
        let toast = try #require(screen.window.subviews.first { $0.accessibilityIdentifier == BottomToast.accessibilityIdentifier })
        let labels = toast.subviews.compactMap { ($0 as? UILabel)?.text }
        #expect(labels.first == "已全部标为已读")
        let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button")?.isHidden != false)
    }

    @Test func openingNotificationWithUnconfirmedReadClearedOnServerMarksRowRead() async throws {
        // #24：进帖时已读请求报错，但服务端其实已处理，行内红点不应残留
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1),
            atMeRecords: [makeNotificationRecord(id: 9, viewed: 0)],
            markViewedError: URLError(.cancelled),
            failsAfterServerApplied: true
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 && screen.control.titleForSegment(at: 0) == "@我 1" }

        let index = IndexPath(row: 0, section: 0)
        screen.controller.tableView(screen.table, didSelectRowAt: index)
        try await waitUntilAsync { await client.markViewedCallCount() == 1 }
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我" }
        let cell = screen.controller.tableView(screen.table, cellForRowAt: index)
        #expect(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button")?.isHidden != false)
    }

    @Test func markAllAlsoSubmitsCategoryWhoseCachedRowsAreUnread() async throws {
        // 服务端 @我 计数已为 0，但本地列表仍显示未读行：一并提交，避免切回后红点还在
        let server = NodeSeekNotificationUnreadCount(message: 1, atMe: 0, reply: 0, all: 1)
        let client = StubNotificationViewClient(
            unreadCount: server, atMeRecords: [makeNotificationRecord(id: 21, viewed: 0)]
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 && screen.control.titleForSegment(at: 2) == "私信 1" }

        try screen.tapMarkAll()
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(await client.markAllTabs() == [.atMe, .message])
        let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        let button = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        #expect(button.isHidden)
    }

    @Test func lateListResponseCannotRestoreConfirmedReadRow() async throws {
        let loads = NotificationLoadQueue<[NodeSeekNotificationRecord]>()
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1), atMeLoads: loads
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        await loads.complete(id: try await nextLoadID(in: loads), returning: [makeNotificationRecord(id: 31, viewed: 0)])
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }

        // 列表刷新先发出，已读确认后旧结果才返回
        screen.refresh()
        let stale = try await nextLoadID(in: loads)
        screen.controller.tableView(screen.table, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitUntilAsync { await client.markViewedCallCount() == 1 }
        try await Task.sleep(nanoseconds: 100_000_000)
        await loads.complete(id: stale, returning: [makeNotificationRecord(id: 31, viewed: 0)])
        try await Task.sleep(nanoseconds: 100_000_000)

        let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: 0, section: 0))
        let button = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
        #expect(button.isHidden)
    }

    @Test func openingReadMentionStillMarksOtherUnreadMentionsInSamePost() async throws {
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1),
            atMeRecords: [makeNotificationRecord(id: 41, viewed: 1), makeNotificationRecord(id: 42, viewed: 0)]
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 2 }
        screen.controller.tableView(screen.table, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitUntilAsync {
            await client.markViewedCalls() == [StubNotificationViewClient.MarkViewedCall(ids: [42], tab: .atMe)]
        }
    }

    @Test(arguments: [NodeSeekNotificationTab.atMe, .reply])
    func openingNotificationMarksPairedRecordOfSameComment(from tab: NodeSeekNotificationTab) async throws {
        // 同一条评论同时产生 @ 和回复两条通知；同帖其他楼层的通知保持未读
        let atMe = [makeNotificationRecord(id: 51, viewed: 0, commentID: 700)]
        let replies = [
            makeNotificationRecord(id: 61, viewed: 0, commentID: 700),
            makeNotificationRecord(id: 62, viewed: 0, commentID: 701)
        ]
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 2, all: 3),
            atMeRecords: atMe, replyRecords: replies
        )
        let screen = try makeNotificationScreen(client: client, initialTab: tab)
        defer { screen.window.isHidden = true }
        try await waitUntil {
            screen.table.numberOfRows(inSection: 0) > 0 && screen.control.titleForSegment(at: 1) == "回复主题 2"
        }
        screen.controller.tableView(screen.table, didSelectRowAt: IndexPath(row: 0, section: 0))

        let expected: Set<StubNotificationViewClient.MarkViewedCall> = tab == .atMe
            ? [.init(ids: [51], tab: .atMe), .init(ids: [61], tab: .reply)]
            // 同帖两条回复属同一分类，按同帖规则一起清；配对只额外清同评论的 @
            : [.init(ids: [61, 62], tab: .reply), .init(ids: [51], tab: .atMe)]
        try await waitUntilAsync { await Set(client.markViewedCalls()) == expected }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await client.markViewedCallCount() == 2)
    }

    @Test func foregroundPushRefreshesVisibleListAndCount() async throws {
        let counts = NotificationLoadQueue<NodeSeekNotificationUnreadCount>()
        let client = StubNotificationViewClient(
            unreadCount: .zero, unreadLoads: counts, atMeRecords: [makeNotificationRecord(id: 71, viewed: 0)]
        )
        let screen = try makeNotificationScreen(client: client)
        defer { screen.window.isHidden = true }
        await counts.complete(id: try await nextLoadID(in: counts), returning: .zero)
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 1 }
        #expect(await client.loadedTabs() == [.atMe])

        NotificationCenter.default.post(name: .nodeSeekRemoteNotificationDidArrive, object: nil)
        let afterPush = try await nextLoadID(in: counts)
        await counts.complete(id: afterPush, returning: NodeSeekNotificationUnreadCount(message: 0, atMe: 1, reply: 0, all: 1))
        try await waitUntil { screen.control.titleForSegment(at: 0) == "@我 1" }
        #expect(await client.loadedTabs() == [.atMe, .atMe])
    }

    @Test func openingUnreadReplyMarksOnlyThatRowViewed() async throws {
        let records = [makeNotificationRecord(id: 101, viewed: 0), makeNotificationRecord(id: 102, viewed: 0, postID: 999)]
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 0, atMe: 0, reply: 2, all: 2),
            replyRecords: records
        )
        let screen = try makeNotificationScreen(client: client, initialTab: .reply)
        defer { screen.window.isHidden = true }
        try await waitUntil { screen.table.numberOfRows(inSection: 0) == 2 }
        let first = IndexPath(row: 0, section: 0)
        screen.controller.tableView(screen.table, didSelectRowAt: first)
        try await waitUntilAsync {
            await client.markViewedCalls() == [StubNotificationViewClient.MarkViewedCall(ids: [101], tab: .reply)]
        }
        #expect(screen.controller.navigationController?.topViewController is PostDetailViewController)
        for (index, expectedHidden) in [true, false].enumerated() {
            let cell = screen.controller.tableView(screen.table, cellForRowAt: IndexPath(row: index, section: 0))
            let button = try #require(cell.firstButton(accessibilityIdentifier: "notification-mark-read-button"))
            #expect(button.isHidden == expectedHidden)
        }
    }

    @Test func markAllKeepsPeerUnreadHintOnConversationsISentLast() async throws {
        let sent = NodeSeekMessageConversationRecord(
            receiverID: 14496, senderID: 31037, maxID: 930, content: "明天发你",
            createdAt: Date(timeIntervalSince1970: 2_000), viewed: 0, senderName: "我", receiverName: "林舟"
        )
        let received = NodeSeekMessageConversationRecord(
            receiverID: 31037, senderID: 24060, maxID: 920, content: "hello",
            createdAt: Date(timeIntervalSince1970: 1_000), viewed: 0, senderName: "kiya", receiverName: "我"
        )
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 1, atMe: 0, reply: 0, all: 1),
            messageRecords: [sent, received]
        )
        let accountStore = makeCurrentAccountStore()
        await accountStore.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let screen = try makeNotificationScreen(client: client, accountStore: accountStore, initialTab: .message)
        defer { screen.window.isHidden = true }
        let hint = DirectMessageL10n.text("对方未读")
        func label(_ row: Int) -> String? {
            screen.table.cellForRow(at: IndexPath(row: row, section: 0))?.accessibilityLabel
        }
        try await waitUntil { label(0)?.hasSuffix(hint) == true }

        try screen.tapMarkAll()
        try await waitUntilAsync { await client.markAllTabs().contains(.message) }
        try await waitUntil { screen.markAllButton?.isEnabled == true }
        #expect(label(0)?.hasSuffix(hint) == true)

        // 服务端仍返回对方未读，刷新后不能被本地的全部已读记录盖掉。
        screen.refresh()
        try await waitUntil { screen.table.refreshControl?.isRefreshing == false }
        #expect(label(0)?.hasSuffix(hint) == true)
    }

    @Test(arguments: [false, true], [false, true])
    func selectingConversationOpensNativeChatWithoutPreemptiveMark(inTabs: Bool, chattingWithSelf: Bool) async throws {
        let peer = chattingWithSelf ? 31037 : 14496
        let client = StubNotificationViewClient(
            unreadCount: NodeSeekNotificationUnreadCount(message: 1, atMe: 0, reply: 0, all: 1),
            messageRecords: [
                NodeSeekMessageConversationRecord(
                    receiverID: 31037, senderID: peer, maxID: 920, content: "hello",
                    createdAt: Date(timeIntervalSince1970: 1_000), viewed: 0, senderName: "林舟",
                    receiverName: chattingWithSelf ? "林舟" : "我"
                )
            ]
        )
        let accountStore = makeCurrentAccountStore()
        await accountStore.save(AccountResponse(
            displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/31037")
        ))
        let messages = StubDirectMessageLoader()
        let viewController = NotificationViewController(
            initialTab: .message, client: client, currentAccountStore: accountStore, directMessages: messages
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root: UIViewController
        if inTabs {
            let tabs = UITabBarController()
            tabs.viewControllers = [UIViewController(), viewController]
            tabs.selectedIndex = 1
            root = tabs
        } else {
            root = viewController
        }
        let navigationController = UINavigationController(rootViewController: root)
        root.navigationItem.title = "用户主页"
        root.navigationItem.backButtonTitle = "林舟"
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let tableView = try #require(viewController.view.firstSubview(of: UITableView.self))
        try await waitUntil { tableView.numberOfRows(inSection: 0) == 1 }
        viewController.tableView(tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        try await waitUntil { navigationController.topViewController is DirectMessageViewController }
        #expect((navigationController.topViewController as? DirectMessageViewController)?.peerID == peer)
        #expect(root.navigationItem.backButtonDisplayMode == .minimal)
        #expect(await client.markViewedCalls().isEmpty)
        messages.canFinish = true
    }

}

private func makeNotificationRecord(
    id: Int, viewed: Int, postID: Int = 763505, commentID: Int = 10503771
) -> NodeSeekNotificationRecord {
    NodeSeekNotificationRecord(
        id: id,
        viewed: viewed,
        commentID: commentID,
        floorID: 11,
        createdAt: Date(timeIntervalSince1970: 1_000),
        commenterID: 24060,
        title: "通知标题",
        postID: postID,
        firstCommentID: 10501640,
        commenterName: "kiya"
    )
}

private func nextLoadID<Value: Sendable>(
    in queue: NotificationLoadQueue<Value>, excluding ids: Set<Int> = []
) async throws -> Int {
    try await waitUntilAsync { await queue.pendingIDs().subtracting(ids).isEmpty == false }
    let pending = await queue.pendingIDs().subtracting(ids)
    return try #require(pending.min())
}

@MainActor
private struct NotificationScreen {
    let window: UIWindow
    let controller: NotificationViewController
    let pager: TabPager<NodeSeekNotificationTab>
    let systemPager: UIPageViewController
    let control: UISegmentedControl

    var table: UITableView { systemPager.viewControllers!.first!.view as! UITableView }

    var markAllButton: UIBarButtonItem? { controller.navigationItem.rightBarButtonItems?.first }

    func tapMarkAll() throws {
        let button = try #require(markAllButton)
        let action = try #require(button.action)
        try #require(UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil))
    }

    func select(_ tab: NodeSeekNotificationTab) {
        control.selectedSegmentIndex = tab.rawValue
        control.sendActions(for: .valueChanged)
    }

    func refresh() {
        window.layoutIfNeeded()
        table.setContentOffset(
            CGPoint(x: 0, y: -table.adjustedContentInset.top - 100), animated: false
        )
        table.refreshControl?.beginRefreshing()
        table.refreshControl?.sendActions(for: .valueChanged)
    }
}

@MainActor
private func makeNotificationScreen(
    client: NodeSeekNotificationClientProtocol,
    accountStore: CurrentAccountStore? = nil,
    initialTab: NodeSeekNotificationTab = .atMe,
    isLoggedIn: Bool = true,
    peerReadSettings: DirectMessagePeerReadSettings? = nil
) throws -> NotificationScreen {
    let peerReadSettings = try peerReadSettings ?? makePeerReadSettings()
    let controller = NotificationViewController(
        initialTab: initialTab,
        client: client,
        currentAccountStore: accountStore ?? makeCurrentAccountStore(),
        isLoggedIn: { isLoggedIn },
        peerReadSettings: peerReadSettings
    )
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    window.rootViewController = UINavigationController(rootViewController: controller)
    window.makeKeyAndVisible()
    controller.loadViewIfNeeded()
    window.layoutIfNeeded()
    let pager = try #require(controller.children.compactMap { $0 as? TabPager<NodeSeekNotificationTab> }.first)
    let systemPager = try #require(pager.children.compactMap { $0 as? UIPageViewController }.first)
    let control = try #require(controller.view.firstSubview(of: UISegmentedControl.self))
    return NotificationScreen(window: window, controller: controller, pager: pager, systemPager: systemPager, control: control)
}

/// 用独立存储并清空，避免读到模拟器上 App 自身保存的开关。
private func makePeerReadSettings() throws -> DirectMessagePeerReadSettings {
    let suiteName = "notification-view-peer-unread"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    return DirectMessagePeerReadSettings(userDefaults: defaults, storageKey: "peer-unread")
}

private func makeMessageRecord() -> NodeSeekMessageConversationRecord {
    NodeSeekMessageConversationRecord(
        receiverID: 31037, senderID: 14496, maxID: 920, content: "hello",
        createdAt: Date(timeIntervalSince1970: 1_000), viewed: 1, senderName: "kiya", receiverName: "mistj"
    )
}

private extension UIView {
    func firstSubview<View: UIView>(of type: View.Type) -> View? {
        if let view = self as? View {
            return view
        }
        for subview in subviews {
            if let match = subview.firstSubview(of: type) {
                return match
            }
        }
        return nil
    }

    func firstButton(accessibilityIdentifier: String) -> UIButton? {
        if let button = self as? UIButton, button.accessibilityIdentifier == accessibilityIdentifier {
            return button
        }
        for subview in subviews {
            if let match = subview.firstButton(accessibilityIdentifier: accessibilityIdentifier) {
                return match
            }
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
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
    throw NotificationTestError.timedOut
}
