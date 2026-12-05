//
//  NotificationViewControllerTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/6/8.
//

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
        screen.table.setContentOffset(CGPoint(x: 0, y: 500), animated: false)
        try await Task.sleep(nanoseconds: 100_000_000)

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
        let viewController = NotificationViewController(client: client, currentAccountStore: makeCurrentAccountStore())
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
        #expect(text.contains("cancelled · NSURLErrorDomain -999"))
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

            #expect(input.bounds.width >= 260)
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

@MainActor
private final class StubDirectMessageLoader: DirectMessageLoading {
    var canFinish = false
    var error: Error?
    var historyOverride: DirectMessageHistory?
    var pauseLoadNumber: Int?
    var sendError: Error?
    private(set) var loadCount = 0
    private(set) var completedLoadCount = 0
    private(set) var sent: [String] = []

    func load(peerID: Int, as identity: DirectMessageIdentity) async throws -> DirectMessageHistory {
        loadCount += 1
        let number = loadCount
        while !canFinish || pauseLoadNumber == number { try await Task.sleep(nanoseconds: 10_000_000) }
        defer { completedLoadCount += 1 }
        if let error { throw error }
        if let historyOverride { return historyOverride }
        return try JSONDecoder().decode(DirectMessageHistory.self, from: Data("""
        {
            "success": true,
            "talkTo": {"member_id": 14496, "member_name": "林舟"},
            "msgArray": [
                {"id": 918, "sender_id": 14496, "receiver_id": 31037, "content": "旧消息", "created_at": 0, "viewed": 1, "is_markdown": 0},
                {"id": 919, "sender_id": 31037, "receiver_id": 14496, "content": "发出的消息", "created_at": 0, "viewed": 0, "is_markdown": 0},
                {"id": 920, "sender_id": 14496, "receiver_id": 31037, "content": "新消息", "created_at": 0, "viewed": 0, "is_markdown": 0}
            ]
        }
        """.utf8))
    }

    func send(_ text: String, to peerID: Int, as identity: DirectMessageIdentity) async throws {
        sent.append(text)
        if let sendError { throw sendError }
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

private func makeCurrentAccountStore() -> CurrentAccountStore {
    let suiteName = "notification-view-controller-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return CurrentAccountStore(userDefaults: defaults, storageKey: "account")
}

private actor StubNotificationViewClient: NodeSeekNotificationClientProtocol {
    struct MarkViewedCall: Hashable {
        let ids: [Int]
        let tab: NodeSeekNotificationTab
    }

    private var unreadCount: NodeSeekNotificationUnreadCount
    private let unreadLoads: NotificationLoadQueue<NodeSeekNotificationUnreadCount>?
    private let atMeRecords: [NodeSeekNotificationRecord]
    private let replyRecords: [NodeSeekNotificationRecord]
    private let messageRecords: [NodeSeekMessageConversationRecord]
    private let failingBulkTab: NodeSeekNotificationTab?
    private let bulkError: URLError
    private let markViewedError: Error?
    /// 模拟服务端已处理、但 App 没拿到确认（例如 WebKit 无法传回脚本结果）。
    private let failsAfterServerApplied: Bool
    private let atMeLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>?
    private let replyLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>?
    private let messageLoads: NotificationLoadQueue<[NodeSeekMessageConversationRecord]>?
    private var loadedTabValues: [NodeSeekNotificationTab] = []
    private var markViewedCallValues: [MarkViewedCall] = []
    private var markAllTabValues: [NodeSeekNotificationTab] = []

    init(
        unreadCount: NodeSeekNotificationUnreadCount,
        unreadLoads: NotificationLoadQueue<NodeSeekNotificationUnreadCount>? = nil,
        atMeRecords: [NodeSeekNotificationRecord] = [],
        replyRecords: [NodeSeekNotificationRecord] = [],
        messageRecords: [NodeSeekMessageConversationRecord] = [],
        failingBulkTab: NodeSeekNotificationTab? = nil,
        bulkError: URLError = URLError(.badServerResponse),
        markViewedError: Error? = nil,
        failsAfterServerApplied: Bool = false,
        atMeLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>? = nil,
        replyLoads: NotificationLoadQueue<[NodeSeekNotificationRecord]>? = nil,
        messageLoads: NotificationLoadQueue<[NodeSeekMessageConversationRecord]>? = nil
    ) {
        self.unreadCount = unreadCount
        self.unreadLoads = unreadLoads
        self.atMeRecords = atMeRecords
        self.replyRecords = replyRecords
        self.messageRecords = messageRecords
        self.failingBulkTab = failingBulkTab
        self.bulkError = bulkError
        self.markViewedError = markViewedError
        self.failsAfterServerApplied = failsAfterServerApplied
        self.atMeLoads = atMeLoads
        self.replyLoads = replyLoads
        self.messageLoads = messageLoads
    }

    func loadedTabs() -> [NodeSeekNotificationTab] { loadedTabValues }

    func markViewedCallCount() -> Int {
        markViewedCallValues.count
    }

    func markViewedCalls() -> [MarkViewedCall] {
        markViewedCallValues
    }

    func markAllTabs() -> [NodeSeekNotificationTab] { markAllTabValues }

    func loadUnreadCount() async throws -> NodeSeekNotificationUnreadCount {
        if let unreadLoads { return try await unreadLoads.load() }
        return unreadCount
    }

    func loadAtMe() async throws -> [NodeSeekNotificationRecord] {
        loadedTabValues.append(.atMe)
        if let atMeLoads { return try await atMeLoads.load() }
        return atMeRecords
    }

    func loadReplies() async throws -> [NodeSeekNotificationRecord] {
        loadedTabValues.append(.reply)
        if let replyLoads { return try await replyLoads.load() }
        return replyRecords
    }

    func loadMessageConversations() async throws -> [NodeSeekMessageConversationRecord] {
        loadedTabValues.append(.message)
        if let messageLoads { return try await messageLoads.load() }
        return messageRecords
    }

    func markViewed(ids: [Int], tab: NodeSeekNotificationTab) async throws {
        markViewedCallValues.append(MarkViewedCall(ids: ids, tab: tab))
        if failsAfterServerApplied { unreadCount.decrement(for: tab, by: ids.count) }
        if let markViewedError {
            throw markViewedError
        }
        unreadCount.decrement(for: tab, by: ids.count)
    }

    func markAllViewed(tab: NodeSeekNotificationTab) async throws {
        markAllTabValues.append(tab)
        if failsAfterServerApplied { unreadCount.setCount(0, for: tab) }
        if tab == failingBulkTab { throw bulkError }
        unreadCount.setCount(0, for: tab)
    }
}

private actor NotificationLoadQueue<Value: Sendable> {
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Value, Error>] = [:]

    func load() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            nextID += 1
            pending[nextID] = continuation
        }
    }

    func pendingIDs() -> Set<Int> { Set(pending.keys) }

    func complete(id: Int, returning value: Value) {
        pending.removeValue(forKey: id)?.resume(returning: value)
    }

    func fail(id: Int) {
        pending.removeValue(forKey: id)?.resume(throwing: URLError(.badServerResponse))
    }

    func finishAll(returning value: Value) {
        let continuations = Array(pending.values)
        pending.removeAll()
        for continuation in continuations { continuation.resume(returning: value) }
    }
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
    let table: UITableView
    let control: UISegmentedControl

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
    initialTab: NodeSeekNotificationTab = .atMe,
    isLoggedIn: Bool = true
) throws -> NotificationScreen {
    let controller = NotificationViewController(
        initialTab: initialTab,
        client: client,
        currentAccountStore: makeCurrentAccountStore(),
        isLoggedIn: { isLoggedIn }
    )
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    window.rootViewController = UINavigationController(rootViewController: controller)
    window.makeKeyAndVisible()
    controller.loadViewIfNeeded()
    window.layoutIfNeeded()
    let table = try #require(controller.view.firstSubview(of: UITableView.self))
    let control = try #require(controller.view.firstSubview(of: UISegmentedControl.self))
    return NotificationScreen(window: window, controller: controller, table: table, control: control)
}

private func makeMessageRecord() -> NodeSeekMessageConversationRecord {
    NodeSeekMessageConversationRecord(
        receiverID: 31037, senderID: 14496, maxID: 920, content: "hello",
        createdAt: Date(timeIntervalSince1970: 1_000), viewed: 1, senderName: "kiya", receiverName: "mistj"
    )
}

private extension UIView {
    func notificationTestView(identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let match = subview.notificationTestView(identifier: identifier) { return match }
        }
        return nil
    }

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

private func waitUntilAsync(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping () async -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if await condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
    throw NotificationTestError.timedOut
}

private enum NotificationTestError: Error {
    case timedOut
}
