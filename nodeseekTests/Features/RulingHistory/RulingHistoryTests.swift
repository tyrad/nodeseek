import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
struct RulingHistoryTests {
    private static let sample = """
    {"items":[
      {"id":1214,"created_at":"2026-09-29T15:59:03+08:00","admin":"mod_demo",
       "action_summary":"因“申诉通过，解除禁言”被+100鸡腿\\n用户被取消禁言",
       "reason":"申诉通过，解除禁言","coin_diff":100,"suspend_days":0},
      {"id":1145,"created_at":"2026-09-28T09:44:01+08:00","admin":"mod_demo","post_id":100001,"floor":15,
       "action_summary":"因“示例理由”被-30鸡腿\\n用户被禁言15天\\n用户被隐藏全部内容",
       "reason":"示例理由","coin_diff":-30,"stardust_diff":-5,"suspend_days":15},
      {"id":30001,"created_at":"2026-09-27T10:00:00+08:00","admin":"tz","post_id":42,"floor":0,
       "action_summary":"帖子被移动到日常","coin_diff":0}
    ],"coverage_since":"2026-09-27T10:15:32+08:00","updated_at":"2026-12-12T12:40:45+08:00"}
    """

    @Test func decodesWorkerResponse() throws {
        let response = try RulingHistoryResponse.decode(Data(Self.sample.utf8))
        #expect(response.items.count == 3)
        #expect(response.coverageSince == RulingHistoryDate.parse("2026-09-27T02:15:32Z"))
        let first = response.items[0]
        #expect(first.createdAt == RulingHistoryDate.parse("2026-09-29T07:59:03Z"))
        #expect(first.postID == nil && first.floor == nil && first.stardustDiff == nil)
        #expect(first.chips == [.unsuspend, .coin(100)])
        #expect(first.extraActions.isEmpty)
        #expect(first.postURL == nil)
    }

    @Test func keepsOnlyActionsNotShownAsChips() throws {
        let items = try RulingHistoryResponse.decode(Data(Self.sample.utf8)).items
        #expect(items[1].chips == [.suspend(days: 15), .coin(-30), .stardust(-5)])
        #expect(items[1].extraActions == ["用户被隐藏全部内容"])
        // 没有理由和禁言字段时，摘要原样展示。
        #expect(items[2].chips.isEmpty)
        #expect(items[2].extraActions == ["帖子被移动到日常"])
    }

    @Test func buildsPostURLOnTheFloorsPage() throws {
        let items = try RulingHistoryResponse.decode(Data(Self.sample.utf8)).items
        #expect(items[1].postURL?.absoluteString == "https://www.nodeseek.com/post-100001-2#15")
        #expect(items[2].postURL?.absoluteString == "https://www.nodeseek.com/post-42-1")
    }

    @Test func clientCachesAndMapsRateLimit() async throws {
        final class Box: @unchecked Sendable { var calls = 0; var status = 200; var now = Date(timeIntervalSince1970: 0) }
        let box = Box()
        let data = Data(Self.sample.utf8)
        let client = RulingHistoryClient(load: { request in
            box.calls += 1
            #expect(request.url?.absoluteString == "https://ns-ruling.mistj.dev/v1/rulings?uid=7")
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: box.status, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }, now: { box.now })

        _ = try await client.history(uid: 7)
        _ = try await client.history(uid: 7)
        #expect(box.calls == 1)

        box.now = Date(timeIntervalSince1970: RulingHistoryClient.cacheLifetime + 1)
        box.status = 429
        await #expect(throws: RulingHistoryClient.Failure.rateLimited) { try await client.history(uid: 7) }
        box.status = 500
        await #expect(throws: RulingHistoryClient.Failure.unavailable) { try await client.history(uid: 7) }
        #expect(box.calls == 3)
    }

    @Test(arguments: ["临时禁言", "已封禁", "违规禁止", "骗子", "疑似骗子", "低信誉", "跑路", "疑似跑路", "已停用"])
    func entryIconFollowsTheFirstEligibleBadge(badge: String) throws {
        let cell = DetailFloorListCell(frame: CGRect(x: 0, y: 0, width: 390, height: 120))
        cell.configureRulingEntry(perform: {})
        cell.configureHeader(title: nil, requiredLevel: nil, name: "user_demo", badges: ["新身份", badge, "永久禁言"],
                             time: nil, floor: "#5")
        let button = try #require(Self.find(RulingHistoryEntryButton.self, in: cell))
        let row = try #require(button.superview as? UIStackView)
        let index = try #require(row.arrangedSubviews.firstIndex(of: button))
        let precedingBadge = row.arrangedSubviews.prefix(index).last as? AuthorBadgeLabel
        #expect(precedingBadge?.text == badge)

        // 没有入口动作或没有可查询的标签时，不放图标。
        cell.configureRulingEntry(perform: nil)
        cell.configureHeader(title: nil, requiredLevel: nil, name: "user_demo", badges: [badge], time: nil, floor: "#5")
        #expect(Self.find(RulingHistoryEntryButton.self, in: cell) == nil)
        cell.configureRulingEntry(perform: {})
        cell.configureHeader(title: nil, requiredLevel: nil, name: "user_demo", badges: ["新身份"], time: nil, floor: "#5")
        #expect(Self.find(RulingHistoryEntryButton.self, in: cell) == nil)
    }

    @Test func unrelatedBadgesDoNotEnableLookup() {
        #expect(!RulingHistoryEntry.supportsLookup("禁止转载"))
        #expect(!RulingHistoryEntry.supportsLookup("新身份"))
        #expect(!RulingHistoryEntry.supportsLookup("交易中介"))
    }

    @Test func stringsExistInAllLanguages() throws {
        var reference: Set<String>?
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let path = try #require(Bundle.main.path(forResource: "RulingHistory", ofType: "strings", inDirectory: nil, forLocalization: language))
            let entries = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
            if let reference { #expect(Set(entries.keys) == reference) }
            reference = Set(entries.keys)
        }
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }
}
