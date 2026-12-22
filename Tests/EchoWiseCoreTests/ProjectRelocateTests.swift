import XCTest
@testable import EchoWiseCore

final class ProjectRelocateTests: XCTestCase {
    private var tmp: [URL] = []
    override func tearDown() { for u in tmp { try? FileManager.default.removeItem(at: u) } }
    private func dir(_ n: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-\(n)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); tmp.append(u); return u
    }

    private func published(in a: URL) throws -> Meeting {
        var m = Meeting.new(title: "季度复盘", date: Date(timeIntervalSince1970: 1_792_137_600))
        m.bindProject(a)
        try m.publish("raw", as: "原始稿.txt")
        let notes = try m.publish("# 纪要", as: "会议纪要精要.md")
        try FileManager.default.createDirectory(at: m.outputDir!.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "x".write(to: m.outputDir!.appendingPathComponent("sub/问答附件.txt"), atomically: true, encoding: .utf8)
        m.outputs["会议纪要精要"] = notes.path
        m.outputs["外部"] = "/elsewhere/x.md"
        return m
    }

    func testMoveKeepsStructureAndLeavesNothingBehind() throws {
        let a = try dir("a"), b = try dir("b")
        let m = try published(in: a)
        let r = m.relocated(to: b, copy: false)
        XCTAssertEqual(r.id, m.id)
        XCTAssertEqual(r.projectPath, b.standardizedFileURL.path)
        try MeetingStore().relocatePublished(from: m, to: r, copy: false)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: r.outputDir!.appendingPathComponent("原始稿.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: r.outputDir!.appendingPathComponent("sub/问答附件.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: a.appendingPathComponent(Meeting.projectNotesDir).path),
                       "move must leave nothing of the meeting in the old project")
        XCTAssertEqual(r.outputs["会议纪要精要"], r.outputDir!.appendingPathComponent("会议纪要精要.md").path)
        XCTAssertEqual(r.outputs["外部"], "/elsewhere/x.md", "paths outside the meeting folder are left alone")
        XCTAssertTrue(fm.fileExists(atPath: r.outputs["会议纪要精要"]!))
    }

    func testMoveKeepsOtherMeetingsInOldProject() throws {
        let a = try dir("a"), b = try dir("b")
        let m = try published(in: a)
        var other = Meeting.new(title: "别的会", date: m.date); other.bindProject(a)
        try other.publish("o", as: "原始稿.txt")
        let r = m.relocated(to: b, copy: false)
        try MeetingStore().relocatePublished(from: m, to: r, copy: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.outputDir!.path))
    }

    func testCopyDuplicatesAndKeepsOriginal() throws {
        let a = try dir("a"), b = try dir("b")
        let m = try published(in: a)
        let r = m.relocated(to: b, copy: true)
        XCTAssertNotEqual(r.id, m.id, "a copy is an independent meeting")
        try MeetingStore().relocatePublished(from: m, to: r, copy: true)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: m.outputDir!.appendingPathComponent("会议纪要精要.md").path))
        XCTAssertEqual(try String(contentsOf: r.outputDir!.appendingPathComponent("会议纪要精要.md"), encoding: .utf8), "# 纪要")
        XCTAssertTrue(fm.fileExists(atPath: r.outputDir!.appendingPathComponent("sub/问答附件.txt").path))
    }

    func testDestinationNameClashGetsSuffix() throws {
        let a = try dir("a"), b = try dir("b")
        let m = try published(in: a)
        try FileManager.default.createDirectory(at: b.appendingPathComponent(Meeting.projectNotesDir).appendingPathComponent(m.outputFolderName!),
                                                withIntermediateDirectories: true)
        XCTAssertEqual(m.relocated(to: b, copy: false).outputFolderName, m.outputFolderName! + "-2")
    }

    func testRelocateRejectsSameProject() throws {
        let a = try dir("a")
        let m = try published(in: a)
        XCTAssertThrowsError(try MeetingStore().relocate(m, to: a, copy: false))
    }

    func testCreateProject() throws {
        let p = try dir("parent")
        let e = try ProjectSetup.create(name: " 新能源/复盘 ", parent: p, subfolder: true, existing: [:])
        XCTAssertEqual(e.name, "新能源/复盘")
        XCTAssertEqual(e.path, p.standardizedFileURL.appendingPathComponent("新能源-复盘").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.path))
        XCTAssertThrowsError(try ProjectSetup.create(name: "x", parent: p, subfolder: false, existing: [p.standardizedFileURL.path: "旧"]))
        XCTAssertThrowsError(try ProjectSetup.create(name: "  ", parent: p, subfolder: true, existing: [:]))
        XCTAssertThrowsError(try ProjectSetup.create(name: "x", parent: nil, subfolder: true, existing: [:]))
        // using the chosen folder itself
        XCTAssertEqual(try ProjectSetup.create(name: "就用它", parent: p, subfolder: false, existing: [:]).path, p.standardizedFileURL.path)
    }
}
