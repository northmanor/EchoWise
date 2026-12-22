import Charts
import EchoWiseCore
import SwiftUI

/// Sidebar footer: 历史 / 本月 / 本季度 recording counts and the 录音日历 entry.
struct RecordingCountsBar: View {
    @EnvironmentObject var model: AppModel
    @Binding var showCalendar: Bool
    var body: some View {
        let dates = model.meetings.map(\.date)
        HStack(spacing: 10) {
            item("历史", dates.count)
            item("本月", RecordingStats.count(dates, in: RecordingStats.thisMonth()))
            item("本季度", RecordingStats.count(dates, in: RecordingStats.thisQuarter()))
            Spacer()
            Button { showCalendar.toggle() } label: { Image(systemName: "calendar") }
                .buttonStyle(.borderless).help("录音日历和累计曲线")
        }
        .font(.caption).padding(.horizontal, 12).padding(.top, 4)
        .help("录音场次（含已归档的会议）")
    }
    private func item(_ label: LocalizedStringKey, _ n: Int) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Text("\(n)").monospacedDigit().fontWeight(.semibold)
        }
    }
}

/// The drawer: a month calendar with meetings per day, and the cumulative recording curve.
struct RecordingStatsDrawer: View {
    @EnvironmentObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())!.start
    enum Preset: String, CaseIterable {
        case month = "本月", three = "过去三个月", year = "过去一年", custom = "自定义"
        var label: String { NSLocalizedString(rawValue, comment: "") }  // rawValue is the localization key
    }
    @State private var preset: Preset = .month
    @State private var from = Calendar.current.dateInterval(of: .month, for: Date())!.start
    @State private var to = Date()

    private let cal = Calendar.current
    private var dates: [Date] { model.meetings.map(\.date) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("录音统计").font(.title3.bold())
                    Spacer()
                    Button { isPresented = false } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("关闭")
                }
                calendarView
                Divider()
                chartView
            }
            .padding(16)
        }
        .frame(minWidth: 380)
    }

    // MARK: calendar

    private var calendarView: some View {
        let perDay = RecordingStats.perDay(dates)
        let first = month
        let days = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let cells: [Date?] = Array(repeating: nil, count: lead) + (0..<days).map { cal.date(byAdding: .day, value: $0, to: first) }
        let monthTotal = (0..<days).reduce(0) { $0 + (perDay[cal.date(byAdding: .day, value: $1, to: first)!] ?? 0) }
        let symbols = cal.veryShortWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { month = cal.date(byAdding: .month, value: -1, to: month)! } label: { Image(systemName: "chevron.left") }
                Text(month.formatted(.dateTime.year().month(.wide))).font(.headline).frame(minWidth: 110)
                Button { month = cal.date(byAdding: .month, value: 1, to: month)! } label: { Image(systemName: "chevron.right") }
                Spacer()
                Text("本月 \(monthTotal) 场").font(.caption).foregroundStyle(.secondary)
                Button("今天") { month = cal.dateInterval(of: .month, for: Date())!.start }.font(.caption)
            }.buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(ordered, id: \.self) { s in Text(s).font(.caption2).foregroundStyle(.secondary) }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, d in
                    if let d { dayCell(d, perDay[d] ?? 0) } else { Color.clear.frame(height: 38) }
                }
            }
        }
    }

    private func dayCell(_ d: Date, _ n: Int) -> some View {
        let today = cal.isDateInToday(d)
        return VStack(spacing: 2) {
            Text("\(cal.component(.day, from: d))").font(.caption).fontWeight(today ? .bold : .regular)
                .foregroundStyle(today ? Color.accentColor : .primary)
            Text(n > 0 ? "\(n)" : " ").font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                .frame(minWidth: 16).padding(.horizontal, 3)
                .background(Capsule().fill(n > 0 ? Color.accentColor.opacity(min(1, 0.45 + Double(n) * 0.15)) : Color.clear))
        }
        .frame(maxWidth: .infinity, minHeight: 38)
        .background(RoundedRectangle(cornerRadius: 6).fill(today ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.05)))
        .help(n > 0 ? "\(d.formatted(date: .abbreviated, time: .omitted))：录音 \(n) 场" : "")
    }

    // MARK: chart

    private var range: (Date, Date, Bool) {
        let now = Date()
        switch preset {
        case .month: return (RecordingStats.thisMonth(now).lowerBound, now, false)
        case .three: return (cal.date(byAdding: .month, value: -3, to: now)!, now, false)
        case .year:  // the last 12 months, month by month
            let s = cal.date(byAdding: .month, value: -11, to: cal.dateInterval(of: .month, for: now)!.start)!
            return (s, now, true)
        case .custom: return (min(from, to), max(from, to), false)
        }
    }

    private var chartView: some View {
        let (a, b, monthly) = range
        let pts = RecordingStats.cumulative(dates, from: a, to: b, monthly: monthly)
        let total = pts.last?.total ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("累计录音").font(.headline)
                Spacer()
                Text("共 \(total) 场").font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            Picker("", selection: $preset) { ForEach(Preset.allCases, id: \.self) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            if preset == .custom {
                HStack {
                    DatePicker("从", selection: $from, displayedComponents: .date)
                    DatePicker("到", selection: $to, displayedComponents: .date)
                }.font(.caption)
            }
            Chart {
                ForEach(pts, id: \.date) { p in
                    LineMark(x: .value("日期", p.date, unit: monthly ? .month : .day), y: .value("累计", p.total))
                        .interpolationMethod(.monotone).foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2.5))
                }
                RuleMark(y: .value("零", 0)).foregroundStyle(Color.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .chartYScale(domain: 0...max(4, Double(total) * 1.15))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel(format: monthly ? .dateTime.month(.abbreviated) : .dateTime.month(.abbreviated).day())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15)); AxisValueLabel()
                }
            }
            .frame(height: 220)
            Text(monthly ? "过去一年按月统计，每个点是到该月为止的累计场次。" : "按天统计，每个点是到当天为止的累计场次。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
