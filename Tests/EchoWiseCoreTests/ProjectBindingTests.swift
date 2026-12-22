import XCTest
@testable import EchoWiseCore

final class ProjectBindingTests: XCTestCase {
    func testBindOnceAndPublishIntoProject() throws {
        let proj = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-proj-\(UUID().uuidString)")
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-other-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: proj); try? FileManager.default.removeItem(at: other) }
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)

        var m = Meeting.new(title: "ICC/采购:讨论", date: Date(timeIntervalSince1970: 1_792_137_600))
        XCTAssertNil(m.outputDir)
        XCTAssertTrue(m.bindProject(proj))
        XCTAssertFalse(m.bindProject(other), "project binding must be immutable")
        XCTAssertEqual(m.projectPath, proj.standardizedFileURL.path)
        XCTAssertEqual(m.outputFolderName, "\(m.dateString)-ICC-采购-讨论")

        let u = try m.publish("hello", as: "原始稿.txt")
        XCTAssertEqual(u.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, Meeting.projectNotesDir)
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "hello")
        XCTAssertTrue(u.path.hasPrefix(proj.standardizedFileURL.path))
        XCTAssertFalse(u.path.hasPrefix(AppPaths.root.path), "user files must not land in app data")

        // a second meeting with the same date+title gets its own folder
        var m2 = Meeting.new(title: "ICC/采购:讨论", date: m.date)
        m2.bindProject(proj)
        XCTAssertEqual(m2.outputFolderName, "\(m.dateString)-ICC-采购-讨论-2")
    }

    func testStepStates() {
        var m = Meeting.new(title: "s")
        XCTAssertEqual(m.state(of: .transcribe), .notDone)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        m.markDone(.transcribe, at: t0)
        m.markDone(.correct, at: t0.addingTimeInterval(60))
        m.markDone(.notes, at: t0.addingTimeInterval(120))
        XCTAssertEqual(m.state(of: .notes), .done)
        // re-run transcription later -> correction and notes become stale, transcription is done
        m.markDone(.transcribe, at: t0.addingTimeInterval(600))
        XCTAssertEqual(m.state(of: .transcribe), .done)
        XCTAssertEqual(m.state(of: .correct), .stale)
        XCTAssertEqual(m.state(of: .notes), .stale)
        // redo correction -> notes still stale (older than correction), correction done
        m.markDone(.correct, at: t0.addingTimeInterval(700))
        XCTAssertEqual(m.state(of: .correct), .done)
        XCTAssertEqual(m.state(of: .notes), .stale)
    }

    func testLifecycleLabels() {
        let expected: [MeetingStatus: String] = [.recording: "录音中", .paused: "录音暂停", .recorded: "待转录",
                                                 .transcribing: "待转录", .transcribed: "待纠错", .reviewing: "待纠错",
                                                 .corrected: "待总结", .done: "已总结", .failed: "失败"]
        for (s, l) in expected { XCTAssertEqual(s.label, l, "\(s)") }
    }

    func testLegacyMeetingDecodesWithoutProject() throws {
        let json = #"{"audioFile":"audio.m4a","context":"","date":"2026-10-16T10:28:49Z","duration":13.8,"id":"x","model":"","outputs":{},"status":"failed","title":"测试1"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let m = try d.decode(Meeting.self, from: Data(json.utf8))
        XCTAssertNil(m.projectPath)
        XCTAssertNil(m.outputDir)
    }
}

final class QuickRecordTests: XCTestCase {
    func testHomeProjectAndTranscribeOnlyFlagRoundTrip() throws {
        let home = AppPaths.homeProject
        XCTAssertEqual(home.lastPathComponent, "主页")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.path))
        var m = Meeting.new(title: "一键")
        m.transcribeOnly = true
        XCTAssertTrue(m.bindProject(home))
        let d = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(Meeting.self, from: d).transcribeOnly, true)
        XCTAssertEqual(m.outputDir?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "主页")
    }
}
