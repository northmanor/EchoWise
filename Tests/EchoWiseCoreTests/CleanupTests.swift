import XCTest
@testable import EchoWiseCore

/// 设置 → 清除历史: which files each mode removes, sizes, and the date filter. Uses a temp project folder;
/// the meeting's app folder is created under AppPaths.meetings with a unique id and removed afterwards.
final class CleanupTests: XCTestCase {
    var project: URL!
    var m: Meeting!

    override func setUpWithError() throws {
        let fm = FileManager.default
        project = fm.temporaryDirectory.appendingPathComponent("echowise-cleanup-\(UUID().uuidString)")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        m = Meeting.new(title: "清除测试")
        m.id = "test-cleanup-\(UUID().uuidString.prefix(8))"
        m.bindProject(project)
        try fm.createDirectory(at: m.folder, withIntermediateDirectories: true)
        func write(_ u: URL, _ n: Int) throws { try Data(repeating: 1, count: n).write(to: u) }
        try write(m.audioURL, 1000)
        try write(m.micAudioURL, 400)
        try write(m.systemAudioURL, 300)
        try write(m.partMicURL(2), 200)
        try write(m.rawTextURL, 50)
        try write(m.srtURL, 20)
        try write(m.correctedURL, 30)
        try write(m.folder.appendingPathComponent("精要.md"), 40)
        try write(m.folder.appendingPathComponent("meeting.json"), 10)
        let out = m.outputDir!
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try write(out.appendingPathComponent("原始稿.txt"), 50)
        try write(out.appendingPathComponent("纠错稿.txt"), 30)
        try write(out.appendingPathComponent("会议纪要精要.md"), 40)
        m.outputs = ["精要": out.appendingPathComponent("会议纪要精要.md").path]
        m.hasSystemAudio = true
        m.markDone(.transcribe); m.markDone(.correct); m.markDone(.notes)
        m.status = .done
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: m.folder)
        try? FileManager.default.removeItem(at: project)
    }

    func testUsageSplitsAudioAndText() {
        let u = Cleanup.usage(m)
        XCTAssertEqual(u.audio, 1900)
        XCTAssertEqual(u.text, 50 + 20 + 30 + 40 + 10 + 50 + 30 + 40)
    }

    func testDeleteAudioOnlyKeepsAllText() throws {
        var c = m!
        let freed = try Cleanup.apply(.audio, to: &c, trash: false)
        XCTAssertEqual(freed, 1900)
        XCTAssertTrue(Cleanup.audioFiles(c).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.rawTextURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.outputDir!.appendingPathComponent("原始稿.txt").path))
        XCTAssertEqual(c.audioCleared, true)
        XCTAssertNil(c.transcriptsCleared)
        XCTAssertFalse(c.needsMix, "no leftover mix job once the tracks are gone")
        XCTAssertEqual(c.status, .done)
    }

    func testDeleteAudioAndTranscriptsKeepsNotes() throws {
        var c = m!
        let freed = try Cleanup.apply(.audioAndTranscripts, to: &c, trash: false)
        XCTAssertEqual(freed, 1900 + 50 + 20 + 30 + 50 + 30)
        let fm = FileManager.default
        for u in [c.rawTextURL, c.srtURL, c.correctedURL, c.outputDir!.appendingPathComponent("原始稿.txt"),
                  c.outputDir!.appendingPathComponent("纠错稿.txt")] { XCTAssertFalse(fm.fileExists(atPath: u.path), u.lastPathComponent) }
        XCTAssertTrue(fm.fileExists(atPath: c.folder.appendingPathComponent("精要.md").path), "纪要 stays")
        XCTAssertTrue(fm.fileExists(atPath: c.outputDir!.appendingPathComponent("会议纪要精要.md").path), "published 纪要 stays")
        XCTAssertTrue(fm.fileExists(atPath: c.folder.appendingPathComponent("meeting.json").path))
        XCTAssertEqual(c.transcriptsCleared, true)
        XCTAssertNil(c.stepTimes?[PipelineStep.transcribe.rawValue])
        XCTAssertNotNil(c.stepTimes?[PipelineStep.notes.rawValue])
    }

    func testDeleteAllTrashesMeetingButNotProject() throws {
        let trashed = try MeetingStore().trash(m)
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.outputDir!.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path), "the project folder itself is kept")
        for u in trashed { try? FileManager.default.removeItem(at: u) }
    }

    func testDateFilterIncludesBothDays() {
        let cal = Calendar.current
        let d = { (s: String) -> Date in let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)! }
        func mk(_ s: String) -> Meeting { var x = Meeting.new(title: s); x.date = d(s); return x }
        let ms = [mk("2026-11-01 09:00"), mk("2026-11-05 23:59"), mk("2026-11-06 00:00"), mk("2026-10-31 23:59")]
        let r = Cleanup.filter(ms, from: d("2026-11-05 15:00"), to: d("2026-11-01 08:00"), calendar: cal)
        XCTAssertEqual(r.map(\.title), ["2026-11-01 09:00", "2026-11-05 23:59"])
    }
}

final class AfterNotesDeletionTests: XCTestCase {
    func testDeletesOnlyChosenFiles() throws {
        var m = Meeting.new(title: "after-notes-test")
        m.id = "test-after-notes-\(UUID().uuidString.prefix(6))"
        let fm = FileManager.default
        try fm.createDirectory(at: m.folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: m.folder) }
        for n in ["audio.m4a", "raw.txt", "raw.srt", "corrected.txt", "会议纪要完整版.md", "纠错还原稿.md", "qa.json"] {
            try Data("x".utf8).write(to: m.folder.appendingPathComponent(n))
        }
        let freed = try Cleanup.deleteAfterNotes(AfterNotesDeletion(audio: true, raw: true), from: &m, trash: false)
        XCTAssertEqual(freed, 3)
        let left = Set(try fm.contentsOfDirectory(atPath: m.folder.path))
        XCTAssertEqual(left, ["corrected.txt", "会议纪要完整版.md", "纠错还原稿.md", "qa.json"])
        XCTAssertEqual(m.audioCleared, true); XCTAssertEqual(m.transcriptsCleared, true)
        _ = try Cleanup.deleteAfterNotes(AfterNotesDeletion(corrected: true, restored: true), from: &m, trash: false)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: m.folder.path)), ["会议纪要完整版.md", "qa.json"])
        XCTAssertEqual(try Cleanup.deleteAfterNotes(AfterNotesDeletion(), from: &m, trash: false), 0)
    }
}
