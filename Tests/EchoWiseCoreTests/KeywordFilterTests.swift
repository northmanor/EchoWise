import XCTest
@testable import EchoWiseCore

final class KeywordFilterTests: XCTestCase {
    // 2026-11-11 is a Wednesday, 2026-11-14 a Saturday
    let wed = ISO8601DateFormatter().date(from: "2026-11-11T06:00:00Z")!
    let sat = ISO8601DateFormatter().date(from: "2026-11-14T06:00:00Z")!

    func testMatchingIgnoresCaseWidthAndSpaces() {
        XCTAssertTrue(KeywordItem("Hotel 3").matches("Hotel3 F&B Weekly Meeting"))
        XCTAssertTrue(KeywordItem("apollo").matches("Weekly Review APOLLO Story"))
        XCTAssertTrue(KeywordItem("ＭＯ3.0").matches("MO3.0 R2 Order Ahead"))
        XCTAssertFalse(KeywordItem("Orion").matches("MO standup meeting"))
        XCTAssertFalse(KeywordItem("AL").matches("T&D Weekly Solution Alignment Meeting"), "short words match whole words only")
        XCTAssertTrue(KeywordItem("AL").matches("Joy AL OoO"))
        XCTAssertTrue(KeywordItem("SL").matches("Mindy AM WFH & PM SL"))
    }

    func testWhitelistAndBlacklist() {
        var c = AutoRecordConfig()
        XCTAssertNil(AutoRecordRules.blockReason(title: "Anything", start: wed, c), "no lists = record everything")
        c.whitelistOn = true
        XCTAssertEqual(AutoRecordRules.blockReason(title: "Apollo Story Review", start: wed, c), "白名单为空")
        c.whitelist = [KeywordItem("Apollo", on: true), KeywordItem("Orion")]   // Orion suggested but not ticked
        XCTAssertNil(AutoRecordRules.blockReason(title: "Apollo Story Review", start: wed, c))
        XCTAssertEqual(AutoRecordRules.blockReason(title: "Weekly Orion Project Sync", start: wed, c), "不在白名单", "unticked does not count")
        // blacklist wins over the whitelist
        c.blacklist = [KeywordItem("Canceled", on: true), KeywordItem("Drill")]
        XCTAssertEqual(AutoRecordRules.blockReason(title: "Canceled: Apollo Story Review", start: wed, c), "黑名单关键词「Canceled」")
        XCTAssertNil(AutoRecordRules.blockReason(title: "Apollo Drill", start: wed, c), "unticked blacklist word does not count")
    }

    func testDays() {
        var c = AutoRecordConfig()
        c.skipWeekends = true
        XCTAssertEqual(AutoRecordRules.blockReason(title: "x", start: sat, c), "周末")
        XCTAssertNil(AutoRecordRules.blockReason(title: "x", start: sat, c, days: HolidayDays(work: ["2026-11-14"])), "调休上班日照常")
        c.recordOnMakeupWorkdays = false
        XCTAssertEqual(AutoRecordRules.blockReason(title: "x", start: sat, c, days: HolidayDays(work: ["2026-11-14"])), "周末")
        c = AutoRecordConfig(); c.skipHolidays = true
        XCTAssertEqual(AutoRecordRules.blockReason(title: "x", start: wed, c, days: HolidayDays(rest: ["2026-11-11"])), "法定节假日")
        c = AutoRecordConfig(); c.blockedDates = ["2026-11-11"]
        c.whitelistOn = true; c.whitelist = [KeywordItem("x", on: true)]
        XCTAssertEqual(AutoRecordRules.blockReason(title: "x", start: wed, c), "黑名单日期", "a blocked day beats the whitelist")
    }

    func testCandidateRespectsLists() {
        var c = AutoRecordConfig()
        c.blacklist = [KeywordItem("Drill", on: true)]
        let ms = [CalendarMeeting(id: "a", title: "Sprint-7 grooming", start: wed, end: wed.addingTimeInterval(7200), accepted: true, isTeams: true),
                  CalendarMeeting(id: "b", title: "PAB Fire Evacuation Drill", start: wed.addingTimeInterval(1800), end: wed.addingTimeInterval(3600), accepted: true, isTeams: true)]
        XCTAssertEqual(AutoRecordRules.candidate(at: wed.addingTimeInterval(2000), meetings: ms, handled: [], c)?.id, "a",
                       "the blacklisted overlap is skipped, the other meeting is recorded")
    }

    func testOldSettingsStillDecode() throws {
        let old = #"{"maxMinutes":45,"rejoinGraceMinutes":10,"leaveDebounceSeconds":30,"checkIntervalSeconds":15,"earlyJoinMinutes":5,"followUp":"transcribe"}"#
        let c = try JSONDecoder().decode(AutoRecordConfig.self, from: Data(old.utf8))
        XCTAssertEqual(c.maxMinutes, 45); XCTAssertEqual(c.followUp, .transcribe)
        XCTAssertFalse(c.whitelistOn); XCTAssertTrue(c.recordOnMakeupWorkdays)
    }

    func testNewUsersRunAllThreeSteps() throws {
        XCTAssertEqual(AutoRecordConfig().followUp, .notes)
        XCTAssertEqual(AutoFollowUp.notes.lastStep, .notes)
        let saved = #"{"maxMinutes":45,"followUp":"recordOnly"}"#   // an existing user's own choice is kept
        XCTAssertEqual(try JSONDecoder().decode(AutoRecordConfig.self, from: Data(saved.utf8)).followUp, .recordOnly)
    }

    func testSuggester() {
        let titles = ["Apollo Story Review", "Weekly Apollo Project Sync", "Apollo Design Review", "Orion R2 Sprint5 Grooming",
                      "Team Weekly Meeting", "Canceled: Portfolio Management Meeting"]
        var ms = titles.enumerated().map { CalendarMeeting(id: "\($0.offset)", title: $0.element, start: wed, end: wed, accepted: true, isTeams: true) }
        ms.append(CalendarMeeting(id: "l", title: "Harry OOO", start: wed, end: wed, accepted: true, isTeams: false, allDay: true))
        let w = KeywordSuggester.whitelist(from: ms, excluding: [KeywordItem("Story Review", on: true)]).map(\.0)
        XCTAssertTrue(w.contains("Apollo"), "a word in 3+ titles"); XCTAssertTrue(w.contains("Grooming"))
        XCTAssertFalse(w.contains("Story Review"), "already listed")
        XCTAssertFalse(w.map { $0.lowercased() }.contains("harry"), "leave notices are not topics")
        let b = KeywordSuggester.blacklist(from: ms, excluding: [])
        XCTAssertEqual(b.first { $0.0 == "OOO" }?.1, 1)
    }

    /// ECHOWISE_TITLES=<file with one meeting title per line>: print the suggestions for a manual look.
    func testSuggestFromRealTitles() throws {
        guard let p = ProcessInfo.processInfo.environment["ECHOWISE_TITLES"] else { throw XCTSkip("ECHOWISE_TITLES not set") }
        let ts = try String(contentsOfFile: p, encoding: .utf8).split(separator: "\n").map(String.init)
        let leave = ["ooo", "wfh", " sl", " al", "leave"]
        let ms = ts.enumerated().map { (i, t) in
            CalendarMeeting(id: "\(i)", title: t, start: wed, end: wed, accepted: true, isTeams: true,
                            allDay: leave.contains { t.lowercased().contains($0) })
        }
        print("WHITE", KeywordSuggester.whitelist(from: ms, excluding: [], limit: 30).map { "\($0.0)(\($0.1))" }.joined(separator: " "))
        print("BLACK", KeywordSuggester.blacklist(from: ms, excluding: []).map { "\($0.0)(\($0.1))" }.joined(separator: " "))
    }
}
