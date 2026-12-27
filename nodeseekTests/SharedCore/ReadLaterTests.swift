import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct ReadLaterListTests {
    private func record(_ id: String, page: Int = 1) -> ReadLaterRecord {
        ReadLaterRecord(
            postID: id, title: "帖子 \(id)", url: URL(string: "https://www.nodeseek.com/post-\(id)-1")!,
            addedAt: Date(timeIntervalSinceReferenceDate: 1000), page: page
        )
    }

    @Test func newestRecordComesFirstAndReAddingMovesItUp() {
        var list = ReadLaterList()
        list.add(record("1"))
        list.add(record("2"))
        list.add(record("1", page: 4))
        #expect(list.records.map(\.postID) == ["1", "2"])
        #expect(list.record(postID: "1")?.page == 4)
    }

    @Test func progressOnlyUpdatesExistingRecordsAndKeepsOrder() {
        var list = ReadLaterList()
        list.add(record("1"))
        list.add(record("2"))
        list.updateProgress(postID: "1", page: 5, title: "", avatarURL: nil)
        list.updateProgress(postID: "3", page: 9)
        #expect(list.records.map(\.postID) == ["2", "1"])
        #expect(list.record(postID: "1")?.page == 5)
        #expect(list.record(postID: "1")?.title == "帖子 1")
        list.updateProgress(postID: "1", page: 0, title: "新标题")
        #expect(list.record(postID: "1")?.page == 1)
        #expect(list.record(postID: "1")?.title == "新标题")
    }

    @Test func fileRoundTripsAndMissingFileIsEmpty() throws {
        let file = ReadLaterFile(url: temporaryURL())
        #expect(try file.read().records.isEmpty)
        var list = ReadLaterList()
        list.add(record("1", page: 3))
        list.markOpened(postID: "1", at: Date(timeIntervalSinceReferenceDate: 2000))
        try file.write(list)
        #expect(try file.read() == list)
    }

    @Test func unreadableOrNewerFileIsRejected() throws {
        let file = ReadLaterFile(url: temporaryURL())
        try file.write(ReadLaterList())
        try Data("oops".utf8).write(to: file.url)
        #expect(throws: (any Error).self) { try file.read() }
        try Data(#"{"version":2,"records":[]}"#.utf8).write(to: file.url)
        #expect(throws: (any Error).self) { try file.read() }
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("read-later-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("list.json")
    }
}

struct ReadLaterSwipeTrackerTests {
    private func tracker(start: CGPoint, direction: CGFloat = 1) -> ReadLaterSwipeTracker {
        ReadLaterSwipeTracker(
            corner: CGPoint(x: direction > 0 ? 390 : 0, y: 844), radius: 160, direction: direction, start: start
        )
    }

    @Test func draggingIntoZoneArmsAfterDwell() {
        var tracker = tracker(start: CGPoint(x: 5, y: 400))
        tracker.update(location: CGPoint(x: 20, y: 400), time: 0)
        #expect(tracker.isRevealed == false)
        tracker.update(location: CGPoint(x: 200, y: 600), time: 0.1)
        #expect(tracker.isRevealed)
        tracker.update(location: CGPoint(x: 340, y: 780), time: 0.3)
        #expect(tracker.isArmed == false)
        #expect(tracker.isWaitingForDwell)
        tracker.update(location: CGPoint(x: 340, y: 780), time: 0.43)
        #expect(tracker.isArmed)
    }

    @Test func quickFlickThroughZoneDoesNotArm() {
        var tracker = tracker(start: CGPoint(x: 150, y: 760))
        tracker.update(location: CGPoint(x: 180, y: 760), time: 0)
        tracker.update(location: CGPoint(x: 300, y: 760), time: 0.04)
        tracker.update(location: CGPoint(x: 380, y: 760), time: 0.09)
        #expect(tracker.isArmed == false)
    }

    @Test func startingInsideZoneNeverArmsUntilItLeaves() {
        var tracker = tracker(start: CGPoint(x: 250, y: 800))
        tracker.update(location: CGPoint(x: 252, y: 800), time: 0)
        tracker.update(location: CGPoint(x: 385, y: 800), time: 0.2)
        tracker.update(location: CGPoint(x: 385, y: 800), time: 1)
        #expect(tracker.isArmed == false)
    }

    @Test func leavingZoneDisarmsWithSmallMargin() {
        var tracker = tracker(start: CGPoint(x: 5, y: 400))
        tracker.update(location: CGPoint(x: 200, y: 600), time: 0)
        tracker.update(location: CGPoint(x: 340, y: 780), time: 0.1)
        tracker.update(location: CGPoint(x: 340, y: 780), time: 0.3)
        #expect(tracker.isArmed)
        tracker.update(location: CGPoint(x: 220, y: 844), time: 0.4)
        #expect(tracker.isArmed)
        tracker.update(location: CGPoint(x: 200, y: 844), time: 0.5)
        #expect(tracker.isArmed == false)
    }

    @Test func mirrorsForRightToLeft() {
        var tracker = tracker(start: CGPoint(x: 385, y: 400), direction: -1)
        tracker.update(location: CGPoint(x: 200, y: 600), time: 0)
        tracker.update(location: CGPoint(x: 40, y: 780), time: 0.1)
        tracker.update(location: CGPoint(x: 40, y: 780), time: 0.3)
        #expect(tracker.isArmed)
    }
}
