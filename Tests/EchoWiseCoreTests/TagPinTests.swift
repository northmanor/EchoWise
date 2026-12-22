import XCTest
@testable import EchoWiseCore

final class TagPinTests: XCTestCase {
    func testCreateDedupesAndColoursDiffer() throws {
        var tags: [MeetingTag] = []
        let a = try XCTUnwrap(TagStore.create("Apollo", in: &tags))
        let b = try XCTUnwrap(TagStore.create("Order Ahead", in: &tags))
        XCTAssertEqual(TagStore.create(" apollo ", in: &tags)?.id, a.id)   // same name, any case: the existing tag
        XCTAssertNil(TagStore.create("  ", in: &tags))
        XCTAssertEqual(tags.count, 2)
        XCTAssertNotEqual(a.color, b.color)
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tags-\(UUID()).json")
        try TagStore.save(tags, to: u)
        XCTAssertEqual(TagStore.load(from: u), tags)
        try? FileManager.default.removeItem(at: u)
    }

    func testPinnedOrderAndLimit() {
        var a = Meeting.new(title: "a"), b = Meeting.new(title: "b"); let c = Meeting.new(title: "c")
        a.pinnedAt = Date(timeIntervalSince1970: 100); b.pinnedAt = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(PinRules.pinned([a, b, c]).map(\.title), ["b", "a"])   // newest pin first
        XCTAssertNil(PinRules.refusal(pinnedCount: 9, limit: 10))
        XCTAssertNotNil(PinRules.refusal(pinnedCount: 10, limit: 10))
        XCTAssertNil(b.relocated(to: URL(fileURLWithPath: NSTemporaryDirectory()), copy: true).pinnedAt)
    }
}

final class RecentSplitTests: XCTestCase {
    func testFoldsByCountAndAge() {
        let now = Date()
        let ms = (0..<20).map { i -> Meeting in Meeting.new(title: "m\(i)", date: now.addingTimeInterval(-Double(i) * 86400 * 3)) }
        // 20 meetings, one every 3 days: within 30 days = days 0..30 (11 meetings, day 30 included); limit 15 does not bite.
        let a = RecentSplit.split(ms, limit: 15, days: 30, now: now)
        XCTAssertEqual(a.recent.count, 11); XCTAssertEqual(a.past.count, 9)
        // limit 5 bites first
        let b = RecentSplit.split(ms, limit: 5, days: 365, now: now)
        XCTAssertEqual(b.recent.map(\.title), ["m0", "m1", "m2", "m3", "m4"])
        XCTAssertEqual(b.past.count, 15)
    }
}
