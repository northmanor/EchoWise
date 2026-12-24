import AVFoundation
import XCTest
@testable import EchoWiseCore

final class AutoRecordTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func mtg(_ id: String, _ startMin: Double, _ endMin: Double, accepted: Bool = true, teams: Bool = true, allDay: Bool = false) -> CalendarMeeting {
        CalendarMeeting(id: id, title: id, start: t0.addingTimeInterval(startMin * 60), end: t0.addingTimeInterval(endMin * 60),
                        accepted: accepted, isTeams: teams, allDay: allDay)
    }

    func testCandidateRules() {
        let ms = [mtg("ok", 0, 45), mtg("declined", 0, 45, accepted: false), mtg("noTeams", 0, 45, teams: false),
                  mtg("allDay", -600, 900, allDay: true), mtg("later", 30, 60)]
        XCTAssertEqual(AutoRecordRules.candidate(at: t0.addingTimeInterval(60), meetings: ms, handled: [])?.id, "ok")
        XCTAssertNil(AutoRecordRules.candidate(at: t0.addingTimeInterval(60), meetings: ms, handled: ["ok"]), "recorded once only")
        XCTAssertEqual(AutoRecordRules.candidate(at: t0.addingTimeInterval(-4 * 60), meetings: ms, handled: [])?.id, "ok", "join 5 min early")
        XCTAssertNil(AutoRecordRules.candidate(at: t0.addingTimeInterval(-6 * 60), meetings: ms, handled: []))
        XCTAssertNil(AutoRecordRules.candidate(at: t0.addingTimeInterval(45 * 60), meetings: [mtg("ok", 0, 45)], handled: []), "ended")
        // overlapping: the one that started last
        let overlap = [mtg("grooming", 0, 120), mtg("drill", 30, 60)]
        XCTAssertEqual(AutoRecordRules.candidate(at: t0.addingTimeInterval(35 * 60), meetings: overlap, handled: [])?.id, "drill")
    }

    func testHandOverToNextMeeting() {
        // grooming 14:30-16:30 is being recorded (handled); the drill starting 15:00 is the next candidate
        let ms = [mtg("grooming", 0, 120), mtg("drill", 30, 60)]
        let next = AutoRecordRules.candidate(at: t0.addingTimeInterval(31 * 60), meetings: ms, handled: ["grooming"])
        XCTAssertEqual(next?.id, "drill")
        XCTAssertTrue(next!.start > ms[0].start, "only a LATER meeting takes over")
        // once the drill is handled too, nothing else takes over
        XCTAssertNil(AutoRecordRules.candidate(at: t0.addingTimeInterval(61 * 60), meetings: ms, handled: ["grooming", "drill"]))
    }

    func testDecide() {
        let m = { (x: Double) in self.t0.addingTimeInterval(x * 60) }
        let end = m(45)
        func d(_ now: Double, rec: Double, mic: Bool, off: Double? = nil, gone: Double? = nil, paused: Bool = false,
               _ c: AutoRecordConfig = .init()) -> AutoRecordRules.Action {
            AutoRecordRules.decide(now: m(now), startedAt: t0, recorded: rec * 60, meetingEnd: end, micOn: mic,
                                   micOffSince: off.map(m), windowGoneSince: gone.map(m), autoPaused: paused, c)
        }
        XCTAssertEqual(d(20, rec: 20, mic: true), .none)
        XCTAssertEqual(d(60, rec: 60, mic: true), .stop(.maxDuration))
        // audio turned off, still in the meeting (window there / unknown): pause, then resume when audio is back
        XCTAssertEqual(d(20, rec: 20, mic: false, off: 20), .pause)
        XCTAssertEqual(d(25, rec: 20, mic: false, off: 20, paused: true), .none)
        XCTAssertEqual(d(26, rec: 20, mic: true, paused: true), .resume)
        // max length counts recorded time only: paused minutes do not use it up
        XCTAssertEqual(d(70, rec: 50, mic: true), .none)
        // left (window gone): stop once gone for the debounce
        XCTAssertEqual(d(30.25, rec: 30, mic: false, off: 30, gone: 30, paused: true), .none)
        XCTAssertEqual(d(31, rec: 30, mic: false, off: 30, gone: 30, paused: true), .stop(.leftMeeting))
        // leaving early stops too (no grace any more: rejoining records a new part of the same meeting)
        XCTAssertEqual(d(9, rec: 8, mic: false, off: 8, gone: 8, paused: true), .stop(.leftMeeting))
        // the window is checked first: Teams still holding the microphone after you left does not keep it going
        XCTAssertEqual(d(9, rec: 8, mic: true, gone: 8), .stop(.leftMeeting))
        // still no audio when the scheduled meeting time is over: stop
        XCTAssertEqual(d(46, rec: 30, mic: false, off: 30, paused: true), .stop(.meetingOver))
        // custom numbers
        var c = AutoRecordConfig(); c.maxMinutes = 30
        XCTAssertEqual(d(30, rec: 30, mic: true, c), .stop(.maxDuration))
    }

    func testJoinedNeedsThisMeetingsWindow() {
        let g = CalendarMeeting(id: "g", title: "Atlas R2 Checkout Sprint-7 grooming", start: t0, end: t0.addingTimeInterval(3600), accepted: true, isTeams: true)
        // no audio: never joined
        XCTAssertFalse(AutoRecordRules.joined(g, micOn: false, windowTitles: ["Atlas R2 Checkout Sprint-7 grooming"]))
        // microphone open but no window of THIS meeting (in another call, or Teams holding the mic): not joined
        XCTAssertFalse(AutoRecordRules.joined(g, micOn: true, windowTitles: ["Chat | Lee, Alex", "Microsoft Teams", "Nova Weekly"]))
        XCTAssertFalse(AutoRecordRules.joined(g, micOn: true, windowTitles: []))
        // in the meeting with audio
        XCTAssertTrue(AutoRecordRules.joined(g, micOn: true, windowTitles: ["Atlas R2 Checkout Sprint-7 grooming"]))
        XCTAssertTrue(AutoRecordRules.joined(g, micOn: true, windowTitles: ["atlas r2 checkout sprint-7 grooming | Microsoft Teams"]))
        // a window title Teams shortened
        XCTAssertTrue(AutoRecordRules.joined(g, micOn: true, windowTitles: ["Atlas R2 Checkout Spr…"]))
        // window titles unreadable: microphone only
        XCTAssertTrue(AutoRecordRules.joined(g, micOn: true, windowTitles: nil))
        XCTAssertFalse(AutoRecordRules.isWindow("Microsoft Teams", for: "Nova"))
        XCTAssertGreaterThanOrEqual(AutoRecordRules.joinChecks, 2)
    }

    /// A meeting running late must not be cut when the next one's start time comes: only joining it in Teams switches.
    func testNextMeetingTakesOverOnlyWhenJoined() {
        let x = CalendarMeeting(id: "x", title: "Atlas R2 Order Ahead SIT Case Review 2", start: t0, end: t0.addingTimeInterval(3600), accepted: true, isTeams: true)
        let y = CalendarMeeting(id: "y", title: "Atlas R2 Order Ahead SIT Case Review 3", start: t0.addingTimeInterval(3600), end: t0.addingTimeInterval(7200), accepted: true, isTeams: true)
        let z = CalendarMeeting(id: "z", title: "Nova Sustainment Review", start: t0.addingTimeInterval(3600), end: t0.addingTimeInterval(7200), accepted: true, isTeams: true)
        let inX = ["Atlas R2 Order Ahead SIT Case Review 2 | Microsoft Teams", "Calendar | Microsoft Teams"]
        // still in X: a series title sharing its start, or Y's meeting chat, is not Y's meeting window
        XCTAssertFalse(AutoRecordRules.isWindow(inX[0], for: y.title))
        XCTAssertFalse(AutoRecordRules.joined(y, micOn: true, windowTitles: inX))
        XCTAssertFalse(AutoRecordRules.takesOver(y, from: x, micOn: true, windowTitles: inX))
        XCTAssertFalse(AutoRecordRules.takesOver(z, from: x, micOn: true, windowTitles: inX + ["Chat | Nova Sustainment Review"]))
        // window titles unreadable: the open microphone may still be X, so never switch
        XCTAssertFalse(AutoRecordRules.takesOver(z, from: x, micOn: true, windowTitles: nil))
        // joined Y in Teams (X may stay on hold in its own window)
        XCTAssertTrue(AutoRecordRules.takesOver(y, from: x, micOn: true, windowTitles: inX + ["Atlas R2 Order Ahead SIT Case Review 3 | Microsoft Teams"]))
        XCTAssertTrue(AutoRecordRules.takesOver(z, from: x, micOn: true, windowTitles: ["Nova Sustainment Review | Microsoft Teams"]))
        // a shortened title that fits both meetings is ambiguous: stay with X
        XCTAssertFalse(AutoRecordRules.takesOver(y, from: x, micOn: true, windowTitles: ["Atlas R2 Order Ahead SIT Case…"]))
        XCTAssertFalse(AutoRecordRules.takesOver(z, from: x, micOn: false, windowTitles: ["Nova Sustainment Review"]))
    }

    func testMeetingWindowTitle() {
        XCTAssertTrue(AutoRecordRules.isMeetingWindowTitle("Nova Story Review | Microsoft Teams", meeting: "Nova Story Review"))
        XCTAssertTrue(AutoRecordRules.isMeetingWindowTitle("Meeting in General | Microsoft Teams", meeting: "x"))
        XCTAssertFalse(AutoRecordRules.isMeetingWindowTitle("Chat | Kim, Sam", meeting: "Nova Story Review"))
        XCTAssertFalse(AutoRecordRules.isMeetingWindowTitle("Microsoft Teams", meeting: "Nova"))
        XCTAssertFalse(AutoRecordRules.isMeetingWindowTitle("Calendar | Microsoft Teams", meeting: "Weekly"))
    }

    func testConfigRoundTrip() throws {
        var c = AutoRecordConfig(); c.maxMinutes = 90; c.followUp = .correct
        let back = try JSONDecoder().decode(AutoRecordConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        XCTAssertEqual(AutoFollowUp.recordOnly.lastStep, nil)
        XCTAssertEqual(AutoFollowUp.correct.lastStep, .correct)
    }

    func testTeamsLinkDetection() {
        XCTAssertTrue(AutoRecordRules.isTeamsText("Join: https://teams.microsoft.com/l/meetup-join/19%3a..."))
        XCTAssertFalse(AutoRecordRules.isTeamsText("Room 3F / zoom.us/j/123"))
    }

    func testTeamsClientMatch() {
        XCTAssertTrue(AudioProcesses.isTeams(.init(pid: 1, bundleID: "com.microsoft.teams2", path: "", runningInput: true)))
        XCTAssertTrue(AudioProcesses.isTeams(.init(pid: 1, bundleID: "", path: "/Applications/Microsoft Teams.app", runningInput: true)))
        XCTAssertFalse(AudioProcesses.isTeams(.init(pid: 1, bundleID: "com.apple.FaceTime", path: "", runningInput: true)))
    }

    /// Reads the live Core Audio client list (no recording); prints it for a manual check.
    func testLiveClientList() {
        let cs = AudioProcesses.clients()
        for c in cs where !c.bundleID.isEmpty { print("AUDIO-CLIENT", c.bundleID, c.runningInput ? "INPUT" : "") }
        print("TEAMS-MIC", AudioProcesses.teamsUsingMicrophone(), "LOCKED", AudioProcesses.screenLocked())
    }

    func testMixTwoTracks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func tone(_ name: String, rate: Double, ch: AVAudioChannelCount, seconds: Double, hz: Float) throws -> URL {
            let u = dir.appendingPathComponent(name)
            let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: ch)!
            let f = try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: ch],
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let n = AVAudioFrameCount(rate * seconds)
            let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!; b.frameLength = n
            for c in 0..<Int(ch) { for i in 0..<Int(n) { b.floatChannelData![c][i] = 0.3 * sin(2 * .pi * hz * Float(i) / Float(rate)) } }
            try f.write(from: b)
            return u
        }
        let mic = try tone("mic.m4a", rate: 44_100, ch: 1, seconds: 2, hz: 440)
        let sys = try tone("sys.m4a", rate: 48_000, ch: 2, seconds: 3, hz: 660)
        let out = dir.appendingPathComponent("out.m4a")
        try AudioMixer.mix(mic, sys, to: out)
        let r = try AVAudioFile(forReading: out)
        XCTAssertEqual(r.processingFormat.channelCount, 1)
        XCTAssertEqual(Double(r.length) / r.processingFormat.sampleRate, 3, accuracy: 0.15, "as long as the longer track")
        // two parts of one meeting joined end to end: 2 s + 3 s
        let joined = dir.appendingPathComponent("joined.m4a")
        try AudioMixer.concat(mic, out, to: joined)
        let j = try AVAudioFile(forReading: joined)
        XCTAssertEqual(Double(j.length) / j.processingFormat.sampleRate, 5, accuracy: 0.2, "parts are joined, not overlaid")
        // the second part starts where the first ends: silence-free tone around 3.5 s (inside part 2)
        j.framePosition = AVAudioFramePosition(3.5 * j.processingFormat.sampleRate)
        let buf = AVAudioPCMBuffer(pcmFormat: j.processingFormat, frameCapacity: 4410)!
        try j.read(into: buf, frameCount: 4410)
        let peak = (0..<Int(buf.frameLength)).map { abs(buf.floatChannelData![0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.05)
    }
}

final class AutoOverrideTests: XCTestCase {
    func testManualSettingBeatsRules() {
        let now = Date()
        var unaccepted = CalendarMeeting(id: "a@1", title: "Lunch with team", start: now.addingTimeInterval(-60), end: now.addingTimeInterval(1800),
                                         accepted: false, isTeams: false)
        unaccepted.reply = "未知"
        let ok = CalendarMeeting(id: "b@1", title: "Nova review", start: now.addingTimeInterval(-60), end: now.addingTimeInterval(1800),
                                 accepted: true, isTeams: true)
        var c = AutoRecordConfig()
        c.blacklist = [KeywordItem("Lunch", on: true)]
        XCTAssertNotNil(AutoRecordRules.reason(unaccepted, c))
        XCTAssertFalse(AutoRecordRules.eligible(unaccepted, at: now, c))
        c.overrides["a@1"] = true      // 一定自动录: not accepted, not Teams, blacklisted -- still recorded
        XCTAssertNil(AutoRecordRules.reason(unaccepted, c))
        XCTAssertTrue(AutoRecordRules.eligible(unaccepted, at: now, c))
        XCTAssertEqual(AutoRecordRules.candidate(at: now, meetings: [unaccepted], handled: [], c)?.id, "a@1")
        c.overrides["b@1"] = false     // 不录 wins over a meeting the rules would record
        XCTAssertEqual(AutoRecordRules.reason(ok, c), "你手动设为不录")
        XCTAssertNil(AutoRecordRules.candidate(at: now, meetings: [ok], handled: [], c))
        c.overrides["old@100"] = true
        c.pruneOverrides(now: now)
        XCTAssertNil(c.overrides["old@100"])
    }
}
