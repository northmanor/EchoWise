import EventKit
import Foundation

/// One calendar event as the auto mode sees it.
public struct CalendarMeeting: Sendable, Hashable, Identifiable {
    public var id: String          // event identifier + start time (one occurrence of a recurring meeting)
    public var title: String
    public var start: Date
    public var end: Date
    public var accepted: Bool      // accepted by you, or organised by you
    public var isTeams: Bool       // has a Teams join link
    public var allDay: Bool
    /// Your reply as shown to you (已接受 / 暂定 / 未回复 …), for 当前状态.
    public var reply: String = ""
    /// Invitees' display names (organizer first, rooms / resources left out), for name spelling in the notes.
    public var attendees: [String] = []
    public init(id: String, title: String, start: Date, end: Date, accepted: Bool, isTeams: Bool, allDay: Bool = false) {
        self.id = id; self.title = title; self.start = start; self.end = end
        self.accepted = accepted; self.isTeams = isTeams; self.allDay = allDay
    }
}

/// What runs after an automatic recording ends.
public enum AutoFollowUp: String, Codable, CaseIterable, Sendable, Identifiable {
    case recordOnly, transcribe, correct, notes
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .recordOnly: return String(localized: "只录音")
        case .transcribe: return String(localized: "录音 + 自动转录")
        case .correct: return String(localized: "录音 + 自动转录 + 纠错")
        case .notes: return String(localized: "录音 + 自动转录 + 纠错 + 生成纪要")
        }
    }
    /// Last pipeline step to run automatically, nil = none.
    public var lastStep: PipelineStep? {
        switch self { case .recordOnly: return nil; case .transcribe: return .transcribe; case .correct: return .correct; case .notes: return .notes }
    }
}

/// User-editable numbers of 自动模式 (设置 → 录音与自动模式).
public struct AutoRecordConfig: Codable, Equatable, Sendable {
    /// An automatic recording never records longer than this (paused time does not count).
    public var maxMinutes: Double = 60
    /// No longer used since 0.2.2 (leaving stops; rejoining records a new part merged into the same meeting).
    /// Kept so settings saved by older versions still decode.
    public var rejoinGraceMinutes: Double = 10
    /// The meeting window must be gone (or audio off past the meeting end) this long before it counts.
    public var leaveDebounceSeconds: Double = 30
    /// How often the calendar, the screen and Teams are checked.
    public var checkIntervalSeconds: Double = 15
    /// While a meeting you could join is on and nothing records yet, check this often (fast start).
    public var joinCheckSeconds: Double = 3
    /// Consecutive checks that must see you in the meeting before recording starts (1 = start at once).
    public var joinConfirmChecks: Double = 2
    /// A meeting can be picked up this long before its scheduled start.
    public var earlyJoinMinutes: Double = 5
    /// New users: run all three steps (settings saved by older versions keep their own choice).
    public var followUp: AutoFollowUp = .notes

    // 白名单 / 黑名单 (only keywords you ticked count; the blacklist always wins)
    /// Only record meetings whose title contains a ticked whitelist keyword.
    public var whitelistOn = false
    public var whitelist: [KeywordItem] = []
    public var blacklist: [KeywordItem] = []
    public var skipWeekends = false
    /// 法定节假日（休） from the 节假日 calendar.
    public var skipHolidays = false
    /// 调休上班日（班） on a weekend still records when 周末不录制 is on.
    public var recordOnMakeupWorkdays = true
    /// Specific days (yyyy-MM-dd) with no automatic recording.
    public var blockedDates: [String] = []
    /// 手动设置: calendar meeting id (one occurrence) -> true = 一定自动录 / false = 不录. Overrides the
    /// accept / Teams checks and every 白名单 / 黑名单 rule for that meeting.
    public var overrides: [String: Bool] = [:]
    public init() {}

    // Settings saved by an older version lack the newer keys: decode every field leniently.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoRecordConfig()
        maxMinutes = try c.decodeIfPresent(Double.self, forKey: .maxMinutes) ?? d.maxMinutes
        rejoinGraceMinutes = try c.decodeIfPresent(Double.self, forKey: .rejoinGraceMinutes) ?? d.rejoinGraceMinutes
        leaveDebounceSeconds = try c.decodeIfPresent(Double.self, forKey: .leaveDebounceSeconds) ?? d.leaveDebounceSeconds
        checkIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .checkIntervalSeconds) ?? d.checkIntervalSeconds
        joinCheckSeconds = try c.decodeIfPresent(Double.self, forKey: .joinCheckSeconds) ?? d.joinCheckSeconds
        joinConfirmChecks = try c.decodeIfPresent(Double.self, forKey: .joinConfirmChecks) ?? d.joinConfirmChecks
        earlyJoinMinutes = try c.decodeIfPresent(Double.self, forKey: .earlyJoinMinutes) ?? d.earlyJoinMinutes
        followUp = try c.decodeIfPresent(AutoFollowUp.self, forKey: .followUp) ?? d.followUp
        whitelistOn = try c.decodeIfPresent(Bool.self, forKey: .whitelistOn) ?? d.whitelistOn
        whitelist = try c.decodeIfPresent([KeywordItem].self, forKey: .whitelist) ?? []
        blacklist = try c.decodeIfPresent([KeywordItem].self, forKey: .blacklist) ?? []
        skipWeekends = try c.decodeIfPresent(Bool.self, forKey: .skipWeekends) ?? d.skipWeekends
        skipHolidays = try c.decodeIfPresent(Bool.self, forKey: .skipHolidays) ?? d.skipHolidays
        recordOnMakeupWorkdays = try c.decodeIfPresent(Bool.self, forKey: .recordOnMakeupWorkdays) ?? d.recordOnMakeupWorkdays
        blockedDates = try c.decodeIfPresent([String].self, forKey: .blockedDates) ?? []
        overrides = try c.decodeIfPresent([String: Bool].self, forKey: .overrides) ?? [:]
    }

    /// Forget overrides of meetings that ended more than two days ago (ids end in "@<start seconds>").
    public mutating func pruneOverrides(now: Date = Date()) {
        overrides = overrides.filter { k, _ in
            guard let t = k.split(separator: "@").last.flatMap({ Double($0) }) else { return true }
            return t > now.timeIntervalSince1970 - 2 * 86400
        }
    }

    public var maxDuration: TimeInterval { maxMinutes * 60 }
    public var rejoinGrace: TimeInterval { rejoinGraceMinutes * 60 }
    public var leaveDebounce: TimeInterval { leaveDebounceSeconds }
    public var earlyJoin: TimeInterval { earlyJoinMinutes * 60 }
    public var interval: TimeInterval { max(5, checkIntervalSeconds) }
    public var joinInterval: TimeInterval { min(interval, max(1, joinCheckSeconds)) }
    public var joinChecksNeeded: Int { max(1, Int(joinConfirmChecks.rounded())) }
}

/// A whitelist / blacklist keyword. Only ticked (`on`) keywords take effect; suggestions arrive unticked.
public struct KeywordItem: Codable, Hashable, Sendable, Identifiable {
    public var text: String
    public var on: Bool
    public var id: String { KeywordItem.norm(text) }
    public init(_ text: String, on: Bool = false) { self.text = text.trimmingCharacters(in: .whitespaces); self.on = on }
    /// Case-, width- and space-insensitive: "Room 3" matches "Room3".
    static func norm(_ s: String) -> String {
        (s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s).lowercased().filter { !$0.isWhitespace }
    }
    /// Short English keywords (≤ 4 letters, e.g. AL, SL, POC, KPI) must match a whole word, so "AL" does not hit
    /// "Alignment". Everything else matches anywhere, ignoring case, width and spaces.
    public func matches(_ title: String) -> Bool {
        let k = id
        guard !k.isEmpty else { return false }
        if k.count <= 4, k.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            let t = (title.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? title).lowercased()
            return t.range(of: "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: k) + "(?![a-z0-9])", options: .regularExpression) != nil
        }
        return KeywordItem.norm(title).contains(k)
    }
}

/// Rest days and make-up workdays read from a 节假日 calendar ("国庆节（休）" / "国庆节（班）"), as yyyy-MM-dd.
public struct HolidayDays: Sendable, Equatable {
    public var rest: Set<String> = []
    public var work: Set<String> = []
    public init(rest: Set<String> = [], work: Set<String> = []) { self.rest = rest; self.work = work }
}

/// 自动模式的规则（纯逻辑，便于测试）。
public enum AutoRecordRules {
    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    public static func dayKey(_ d: Date) -> String { dayFormat.string(from: d) }

    public static func eligible(_ m: CalendarMeeting, at now: Date, _ c: AutoRecordConfig = .init()) -> Bool {
        let rules = c.overrides[m.id] ?? (m.accepted && m.isTeams)
        return rules && !m.allDay && now >= m.start.addingTimeInterval(-c.earlyJoin) && now < m.end
    }

    /// Why this meeting will not be recorded automatically (nil = it will). A manual setting wins over everything:
    /// 一定自动录 skips the accept / Teams checks and the 白名单 / 黑名单; 不录 always blocks.
    public static func reason(_ m: CalendarMeeting, _ c: AutoRecordConfig, days: HolidayDays = .init()) -> String? {
        if let o = c.overrides[m.id] { return o ? nil : String(localized: "你手动设为不录") }
        if !m.isTeams { return String(localized: "不是 Teams 会议") }
        if !m.accepted { return String(localized: "未接受（\(m.reply)）") }
        return blockReason(title: m.title, start: m.start, c, days: days)
    }

    /// Why 白名单 / 黑名单 keeps this meeting from being recorded automatically, or nil when it may be.
    /// The blacklist (keywords and days) is checked first and always wins over the whitelist.
    public static func blockReason(title: String, start: Date, _ c: AutoRecordConfig, days: HolidayDays = .init(),
                                   calendar: Calendar = .current) -> String? {
        let key = dayKey(start)
        if c.blockedDates.contains(key) { return String(localized: "黑名单日期") }
        if c.skipHolidays, days.rest.contains(key) { return String(localized: "法定节假日") }
        if c.skipWeekends, calendar.isDateInWeekend(start), !(c.recordOnMakeupWorkdays && days.work.contains(key)) { return String(localized: "周末") }
        if let k = c.blacklist.first(where: { $0.on && $0.matches(title) }) { return String(localized: "黑名单关键词「\(k.text)」") }
        if c.whitelistOn {
            let ticked = c.whitelist.filter(\.on)
            if ticked.isEmpty { return String(localized: "白名单为空") }
            if !ticked.contains(where: { $0.matches(title) }) { return String(localized: "不在白名单") }
        }
        return nil
    }

    /// The meeting to record now, or nil. Meetings already recorded (or skipped) are in `handled`.
    /// Two overlapping meetings: the one that started last (you most likely switched to it).
    public static func candidate(at now: Date, meetings: [CalendarMeeting], handled: Set<String>, _ c: AutoRecordConfig = .init(),
                                 days: HolidayDays = .init()) -> CalendarMeeting? {
        meetings.filter { eligible($0, at: now, c) && !handled.contains($0.id) && reason($0, c, days: days) == nil }
            .max { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    public enum StopReason: Equatable, Sendable { case maxDuration, leftMeeting, meetingOver }
    public enum Action: Equatable, Sendable { case none, pause, resume, stop(StopReason) }

    /// What a running automatic recording should do on this check.
    /// - `micOn`: Teams has the microphone open (you are in the meeting with audio).
    /// - `micOffSince`: when Teams released the microphone (nil while it has it).
    /// - `windowGoneSince`: when the Teams meeting window disappeared (nil while it is there, or when EchoWise
    ///   cannot read window titles -- then 「关闭音频」 and 「离开会议」 look the same and the recording waits,
    ///   paused, until the scheduled end of the meeting).
    /// - `autoPaused`: the recording is paused because audio went off (a pause you made yourself is not resumed).
    /// Leaving the meeting (its window gone for `leaveDebounce`) always stops the recording; rejoining later starts
    /// a new part that is merged into the same meeting (see `AppModel.autoTick`). The window is checked before the
    /// microphone, because Teams can keep the microphone open for a moment after you leave.
    public static func decide(now: Date, startedAt: Date, recorded: TimeInterval, meetingEnd: Date, micOn: Bool,
                              micOffSince: Date?, windowGoneSince: Date?, autoPaused: Bool, _ c: AutoRecordConfig = .init()) -> Action {
        if recorded >= c.maxDuration { return .stop(.maxDuration) }
        if let g = windowGoneSince, now.timeIntervalSince(g) >= c.leaveDebounce { return .stop(.leftMeeting) }
        if micOn { return autoPaused ? .resume : .none }
        if let off = micOffSince, now >= meetingEnd, now.timeIntervalSince(off) >= c.leaveDebounce { return .stop(.meetingOver) }
        return autoPaused ? .none : .pause
    }

    /// Checks in a row the join signal must hold before a recording starts (filters out the pre-join screen's
    /// microphone test and a few seconds of Teams holding the microphone).
    public static let joinChecks = 2

    /// You are in THIS meeting with audio: Teams has the microphone open and, when window titles are readable,
    /// a Teams window carries this meeting's title. `windowTitles == nil` = titles cannot be read (microphone only).
    public static func joined(_ meeting: CalendarMeeting, micOn: Bool, windowTitles: [String]?) -> Bool {
        guard micOn else { return false }
        guard let ts = windowTitles else { return true }
        return ts.contains { isWindow($0, for: meeting.title) }
    }

    /// While `current` is being recorded, has the user really moved to `next` in Teams? Only when a Teams meeting
    /// window names `next` and that same window does not also name `current` (a series such as "... Review 2" /
    /// "... Review 3" shares a long common start). When EchoWise cannot read window titles, the open microphone
    /// cannot tell the two meetings apart, so the running recording is never cut by the calendar alone.
    public static func takesOver(_ next: CalendarMeeting, from current: CalendarMeeting, micOn: Bool, windowTitles: [String]?) -> Bool {
        guard micOn, let ts = windowTitles else { return false }
        return ts.contains { isWindow($0, for: next.title) && !isWindow($0, for: current.title) }
    }

    /// A Teams window title that names this calendar meeting (case-, width- and space-insensitive). Teams shortens
    /// long titles with "…": only then may a window carry just the start of the title. Chat, calendar and other
    /// views of the main window never count, even when they show the meeting's name (e.g. its meeting chat).
    public static func isWindow(_ window: String, for meeting: String) -> Bool {
        let m = KeywordItem.norm(meeting)
        guard !m.isEmpty else { return false }
        let lower = window.trimmingCharacters(in: .whitespaces).lowercased()
        for p in nonMeetingPrefixes where lower.hasPrefix(p) { return false }
        for part in window.components(separatedBy: "|") {
            let raw = part.trimmingCharacters(in: .whitespaces)
            let w = KeywordItem.norm(raw)
            guard !w.isEmpty else { continue }
            if w == m || w.contains(m) { return true }
            for mark in ["…", "..."] where raw.hasSuffix(mark) {
                let core = KeywordItem.norm(String(raw.dropLast(mark.count)))
                if core.count >= 8, m.hasPrefix(core) { return true }
            }
        }
        return false
    }

    /// Main-window views of Teams (not a meeting you are in).
    static let nonMeetingPrefixes = ["chat |", "聊天 |", "calendar |", "日历 |", "activity |", "活动 |", "teams |", "团队 |",
                                     "files |", "文件 |", "apps |", "应用 |"]

    static func isTeamsText(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("teams.microsoft.com") || l.contains("teams.live.com") || l.contains("teams.microsoft.us")
            || l.contains("microsoft teams meeting") || l.contains("microsoft teams 会议") || l.contains("teams 会议")
    }

    /// A Teams window title that looks like the meeting itself (not the main window's chat / calendar views).
    public static func isMeetingWindowTitle(_ title: String, meeting: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        let l = t.lowercased()
        guard !t.isEmpty, l != "microsoft teams", l != "window", !l.hasPrefix("teams nrc") else { return false }
        for p in nonMeetingPrefixes where l.hasPrefix(p) { return false }
        if isWindow(t, for: meeting) { return true }
        return ["meeting", "会议", "通话", " call", "call |"].contains { l.contains($0) }
    }
}

/// Reads the macOS Calendar (which syncs your Exchange / Outlook calendar once the account is added in
/// 系统设置 → 互联网账户). Read-only.
public final class CalendarReader: @unchecked Sendable {
    private let store = EKEventStore()
    public init() {}

    public static var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    public static var denied: Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        return s == .denied || s == .restricted
    }

    public func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Whether an Exchange / Outlook (Microsoft 365) account syncs into the macOS Calendar. nil = no access yet.
    public func hasWorkCalendar() -> Bool? {
        guard Self.authorized else { return nil }
        return store.calendars(for: .event).contains { c in
            c.source.sourceType == .exchange
                || ["exchange", "outlook", "microsoft", "office"].contains { c.source.title.lowercased().contains($0) }
        }
    }

    /// 「（休）」 / 「（班）」 all-day events from any calendar (e.g. the subscribed 中国大陆节假日), day by day.
    public func holidays(from: Date, to: Date) -> HolidayDays {
        guard Self.authorized else { return .init() }
        var out = HolidayDays()
        let cal = Calendar.current
        for e in store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)) where e.isAllDay {
            let t = (e.title ?? "").replacingOccurrences(of: "(", with: "（").replacingOccurrences(of: ")", with: "）")
            let rest = t.contains("（休）"), work = t.contains("（班）")
            guard rest || work else { continue }
            var d = cal.startOfDay(for: e.startDate)
            while d < e.endDate {
                if rest { out.rest.insert(AutoRecordRules.dayKey(d)) } else { out.work.insert(AutoRecordRules.dayKey(d)) }
                guard let n = cal.date(byAdding: .day, value: 1, to: d) else { break }
                d = n
            }
        }
        return out
    }

    /// Events overlapping [from, to].
    /// Exchange often marks only SOME events with "this attendee is you", so your address is learned from the events
    /// that are marked (plus `knownSelf`) and then used to find your reply on every other event.
    public func meetings(from: Date, to: Date, knownSelf: Set<String> = []) -> [CalendarMeeting] {
        guard Self.authorized else { return [] }
        let pred = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        let events = store.events(matching: pred).filter { $0.status != .canceled }
        func email(_ p: EKParticipant) -> String? {
            let s = p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive).lowercased()
            return s.contains("@") ? s : nil
        }
        var me = knownSelf
        for e in events {
            for p in (e.attendees ?? []) where p.isCurrentUser { if let m = email(p) { me.insert(m) } }
            if let o = e.organizer, o.isCurrentUser, let m = email(o) { me.insert(m) }
        }
        learnedSelf = me
        return events.map { e in
            let mine = e.attendees?.first { $0.isCurrentUser || (email($0).map(me.contains) ?? false) }
            let organizedByMe = e.organizer.map { $0.isCurrentUser || (email($0).map(me.contains) ?? false) } ?? false
            // no attendee list at all = an event in your own calendar (not an invitation): treat as yours
            let accepted = mine?.participantStatus == .accepted || organizedByMe || (e.attendees?.isEmpty ?? true)
            let text = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
            let stamp = String(Int(e.startDate.timeIntervalSince1970))
            var m = CalendarMeeting(id: (e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? e.title ?? "") + "@" + stamp,
                                    title: (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                    start: e.startDate, end: e.endDate, accepted: accepted,
                                    isTeams: AutoRecordRules.isTeamsText(text), allDay: e.isAllDay)
            m.reply = mine.map { Self.replyText($0.participantStatus) } ?? (organizedByMe ? String(localized: "你组织的") : (e.attendees?.isEmpty ?? true) ? String(localized: "你的日程") : String(localized: "未找到你的回复"))
            let people = ([e.organizer].compactMap { $0 } + (e.attendees ?? []))
                .filter { $0.participantType != .room && $0.participantType != .resource }
                .map { $0.name ?? email($0) ?? "" }
            m.attendees = PeopleHints.clean(people)
            return m
        }.sorted { $0.start < $1.start }
    }

    /// Addresses recognised as you during the last read (saved by the app so later reads start with them).
    public private(set) var learnedSelf: Set<String> = []

    static func replyText(_ s: EKParticipantStatus) -> String {
        switch s {
        case .accepted: return String(localized: "已接受")
        case .tentative: return String(localized: "暂定")
        case .declined: return String(localized: "已拒绝")
        case .pending: return String(localized: "未回复")
        case .delegated: return String(localized: "已委托")
        default: return String(localized: "未知")
        }
    }
}

/// Keyword suggestions for 白名单 / 黑名单, from your own calendar. Nothing is ticked: you choose.
public enum KeywordSuggester {
    /// Project / topic terms worth offering for the whitelist when they appear in your meeting titles.
    static let projectSeeds = ["Story Review", "Design Review", "Grooming", "Sprint", "Demo", "Use Case", "POC", "Kickoff",
                               "Planning", "Retro", "Workshop", "Roadmap", "需求", "评审", "复盘", "周会", "例会"]
    /// Usually not worth recording: leave notices, cancelled slots, drills, personal items.
    public static let blacklistSeeds = ["OOO", "WFH", "SL", "AL", "Leave", "请假", "Canceled", "已取消", "Placeholder", "Hold",
                                        "Fire Evacuation", "Drill", "演练", "1-on-1", "Lunch", "午餐", "Birthday", "生日", "团建", "体检",
                                        "Townhall"]
    static let stop: Set<String> = ["meeting", "review", "weekly", "monthly", "bi-weekly", "sync", "up", "for", "on", "in", "the", "of",
                                    "and", "with", "to", "a", "pm", "am", "session", "discussion", "update", "status", "call", "team",
                                    "canceled", "catch-up", "catchup", "regroup", "next", "week", "topic", "app", "project",
                                    "late", "office", "sharing", "management", "push", "inform", "heads-up",
                                    "onboarding", "story", "case", "alignment", "solution", "standup", "daily",
                                    "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
                                    "to-all", "all", "new", "and", "or", "kick-off", "kickoff", "follow-up", "re", "fw"]

    /// Whitelist suggestions, most frequent first, with how many meetings mention them. Only real meetings
    /// count (all-day leave notices excluded); already-listed keywords are left out.
    public static func whitelist(from meetings: [CalendarMeeting], excluding existing: [KeywordItem], limit: Int = 24) -> [(String, Int)] {
        let titles = Array(Set(meetings.filter { !$0.allDay }.map(\.title)))
        let taken = Set(existing.map(\.id))
        let black = blacklistSeeds.map { KeywordItem($0) }
        func count(_ k: String) -> Int { let item = KeywordItem(k); return titles.filter { item.matches($0) }.count }
        var out: [(String, Int)] = projectSeeds.map { ($0, count($0)) }.filter { $0.1 > 0 }
        // frequent words of your own titles (acronyms, product names) the seeds do not cover
        var freq: [String: (String, Int)] = [:]
        let re = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9.&\\-]{2,}|[\\p{Han}]{2,6}")
        for t in titles {
            let ns = t as NSString
            var seen = Set<String>()
            for m in re?.matches(in: t, range: NSRange(location: 0, length: ns.length)) ?? [] {
                let w = ns.substring(with: m.range)
                let k = KeywordItem.norm(w)
                guard !stop.contains(k), !seen.contains(k), !black.contains(where: { $0.matches(w) }) else { continue }
                seen.insert(k)
                freq[k] = (freq[k]?.0 ?? w, (freq[k]?.1 ?? 0) + 1)
            }
        }
        for (_, v) in freq where v.1 >= 3 && !out.contains(where: { KeywordItem($0.0).id == KeywordItem(v.0).id }) { out.append(v) }
        return Array(out.filter { !taken.contains(KeywordItem($0.0).id) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.prefix(limit))
    }

    /// Blacklist suggestions: the common ones, with how many of your titles they hit.
    public static func blacklist(from meetings: [CalendarMeeting], excluding existing: [KeywordItem]) -> [(String, Int)] {
        let titles = Array(Set(meetings.map(\.title)))
        let taken = Set(existing.map(\.id))
        return blacklistSeeds.filter { !taken.contains(KeywordItem($0).id) }
            .map { k in (k, titles.filter { KeywordItem(k).matches($0) }.count) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }
}
