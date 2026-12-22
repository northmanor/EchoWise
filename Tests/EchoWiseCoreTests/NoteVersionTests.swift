import XCTest
@testable import EchoWiseCore

final class NoteVersionTests: XCTestCase {
    func testSnapshotsAndNumbering() throws {
        var m = Meeting.new(title: "ver")
        m.id = "test-ver-\(UUID().uuidString.prefix(6))"
        let fm = FileManager.default
        try fm.createDirectory(at: m.folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: m.folder) }
        let note = m.folder.appendingPathComponent("会议纪要完整版.md")
        try "v1 text".write(to: note, atomically: true, encoding: .utf8)
        XCTAssertEqual(NoteVersions.current(m, .full), 1)
        XCTAssertEqual(try NoteVersions.snapshotCurrent(m, .full), 1)
        try "v2 text".write(to: note, atomically: true, encoding: .utf8)
        XCTAssertEqual(NoteVersions.current(m, .full), 2)
        XCTAssertEqual(try NoteVersions.snapshotCurrent(m, .full), 2)
        try "v3 text".write(to: note, atomically: true, encoding: .utf8)
        XCTAssertEqual(NoteVersions.current(m, .full), 3)
        XCTAssertEqual(try String(contentsOf: NoteVersions.url(m, .full, 1), encoding: .utf8), "v1 text")
        XCTAssertEqual(try String(contentsOf: NoteVersions.url(m, .full, 3), encoding: .utf8), "v3 text")
        XCTAssertEqual(NoteVersions.current(m, .brief), 1)
        XCTAssertEqual(NoteVersions.publishedURL(URL(fileURLWithPath: "/a/b/2026-会议纪要完整版.docx"), 2).path, "/a/b/2026-会议纪要完整版-v2.md")
    }

    func testParseNewVersion() {
        let (sum, md) = QAPrompts.parseNewVersion("把决议改成下周三。\n<<<ECHOWISE_NOTE\n# 会议纪要完整版｜X\n\n内容\nECHOWISE_NOTE>>>")
        XCTAssertEqual(sum, "把决议改成下周三。")
        XCTAssertEqual(md, "# 会议纪要完整版｜X\n\n内容\n")
        XCTAssertEqual(QAPrompts.parseNewVersion("# 只有纪要").1, "# 只有纪要\n")
    }
}
