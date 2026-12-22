import XCTest
@testable import EchoWiseCore

final class RecordingStatsTests: XCTestCase {
    func testCumulativeDailyAndMonthly() {
        let cal = Calendar.current
        let d = { (m: Int, day: Int) in cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: 10))! }
        let dates = [d(11, 3), d(11, 3), d(11, 5), d(10, 20), d(9, 1)]
        let daily = RecordingStats.cumulative(dates, from: d(11, 1), to: d(11, 6), monthly: false)
        XCTAssertEqual(daily.map(\.total), [0, 0, 2, 2, 3, 3])
        XCTAssertEqual(daily[2].count, 2)
        let monthly = RecordingStats.cumulative(dates, from: d(9, 15), to: d(11, 25), monthly: true)
        XCTAssertEqual(monthly.map(\.count), [1, 1, 3]); XCTAssertEqual(monthly.last?.total, 5)
        XCTAssertEqual(RecordingStats.count(dates, in: RecordingStats.thisQuarter(d(11, 25))), 4)
        XCTAssertEqual(RecordingStats.count(dates, in: RecordingStats.thisMonth(d(11, 25))), 3)
    }
}
