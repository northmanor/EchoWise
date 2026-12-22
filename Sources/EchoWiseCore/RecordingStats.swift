import Foundation

/// 录音统计: how many meetings were recorded per day / month, and the cumulative curve.
public enum RecordingStats {
    public struct Point: Sendable, Equatable {
        public var date: Date      // start of the day (or month)
        public var count: Int      // meetings in that day / month
        public var total: Int      // cumulative from the start of the range
    }

    /// Meetings per day (start of day → count).
    public static func perDay(_ dates: [Date], calendar: Calendar = .current) -> [Date: Int] {
        var d: [Date: Int] = [:]
        for x in dates { d[calendar.startOfDay(for: x), default: 0] += 1 }
        return d
    }

    public static func count(_ dates: [Date], in r: Range<Date>) -> Int { dates.filter { r.contains($0) }.count }

    public static func thisMonth(_ now: Date = Date(), calendar: Calendar = .current) -> Range<Date> {
        let s = calendar.dateInterval(of: .month, for: now)!.start
        return s..<calendar.date(byAdding: .month, value: 1, to: s)!
    }

    public static func thisQuarter(_ now: Date = Date(), calendar: Calendar = .current) -> Range<Date> {
        let c = calendar.dateComponents([.year, .month], from: now)
        let qm = ((c.month! - 1) / 3) * 3 + 1
        let s = calendar.date(from: DateComponents(year: c.year, month: qm, day: 1))!
        return s..<calendar.date(byAdding: .month, value: 3, to: s)!
    }

    /// Cumulative series from `from` to `to` (both days included), one point per day, or per month when `monthly`.
    public static func cumulative(_ dates: [Date], from: Date, to: Date, monthly: Bool, calendar: Calendar = .current) -> [Point] {
        let unit: Calendar.Component = monthly ? .month : .day
        guard var cur = calendar.dateInterval(of: unit, for: min(from, to))?.start,
              let last = calendar.dateInterval(of: unit, for: max(from, to))?.start else { return [] }
        let starts = dates.compactMap { calendar.dateInterval(of: unit, for: $0)?.start }
        var counts: [Date: Int] = [:]
        for s in starts { counts[s, default: 0] += 1 }
        var out: [Point] = [], total = 0
        while cur <= last {
            let n = counts[cur] ?? 0
            total += n
            out.append(Point(date: cur, count: n, total: total))
            guard let next = calendar.date(byAdding: unit, value: 1, to: cur) else { break }
            cur = next
        }
        return out
    }
}
