import XCTest
@testable import EchoWiseCore

final class InlineHTMLTests: XCTestCase {
    /// Replace markers with readable tokens to assert structure.
    func show(_ s: String) -> String {
        var out = ""
        for c in s {
            if let k = InlineHTML.isOpen(c) { out += "{\(k)" } else if c == InlineHTML.close { out += "}" } else { out.append(c) }
        }
        return out
    }

    func testSpanColorAndSize() {
        let (t, st) = InlineHTML.mark(#"**重点 <span style="color:#d32f2f; font-size:18px">风险</span>**"#)
        XCTAssertEqual(show(t), "**重点 {0风险}**")   // markdown around the tag survives
        XCTAssertEqual(st[0].color, RGBA(0xD3 / 255.0, 0x2F / 255.0, 0x2F / 255.0))
        XCTAssertEqual(st[0].points, 18)
        XCTAssertEqual(st[0].size(base: 14), 18)
    }

    func testFontTagMarkHighlightAndBreak() {
        let (t, st) = InlineHTML.mark(#"<font color="green" size="5">大</font><br>第二行 ==高亮== <mark>标记</mark>"#)
        XCTAssertEqual(show(t), "{0大}\n第二行 {1高亮} {2标记}")
        XCTAssertEqual(st[0].color, InlineHTML.named["green"])
        XCTAssertEqual(st[0].scale, 1.5)
        XCTAssertNotNil(st[1].background)
        XCTAssertNotNil(st[2].background)
    }

    func testCodeSpanCommentsAndPlainLessThan() {
        let (t, st) = InlineHTML.mark("a < b 且 `<span>不解析</span>` <!-- 注释 -->结束")
        XCTAssertEqual(t, "a < b 且 `<span>不解析</span>` 结束")
        XCTAssertTrue(st.isEmpty)
        XCTAssertEqual(InlineHTML.mark("x == y").text, "x == y")   // not a highlight
    }

    func testColorParsing() {
        XCTAssertEqual(InlineHTML.parseColor("#f00"), RGBA(1, 0, 0))
        XCTAssertEqual(InlineHTML.parseColor("rgb(0, 128, 255)")?.g ?? 0, 128 / 255, accuracy: 0.001)
        XCTAssertEqual(InlineHTML.parseColor("RED"), InlineHTML.named["red"])
        XCTAssertNil(InlineHTML.parseColor("notacolor"))
    }

    func testCSSAndNesting() {
        var s = InlineStyle()
        InlineHTML.apply(css: "font-weight:700; text-decoration: underline line-through; font-size: 1.5em; background-color: yellow", to: &s)
        XCTAssertTrue(s.bold && s.underline && s.strike)
        XCTAssertEqual(s.scale, 1.5)
        var inner = InlineStyle(); inner.color = RGBA(0, 0, 1); inner.scale = 2
        let m = inner.merged(over: s)
        XCTAssertEqual(m.scale, 3); XCTAssertTrue(m.bold); XCTAssertEqual(m.color, RGBA(0, 0, 1)); XCTAssertNotNil(m.background)
        var huge = InlineStyle(); huge.points = 200
        XCTAssertEqual(huge.size(base: 14), 48)   // clamped to stay readable
    }
}

final class UXFixTests: XCTestCase {
    func testSnippetTimeIsAtTheWordNotSegmentStart() {
        let segs = [TranscriptSegment(start: 10, end: 30, text: "前面说了很多话然后提到了Tripo这个工具")]
        let t = SuspectFilter.estimateTime(of: "Tripo", in: segs)!
        XCTAssertGreaterThan(t, 20); XCTAssertLessThan(t, 30)
        XCTAssertNil(SuspectFilter.estimateTime(of: "不存在", in: segs))
    }

    func testTransientErrorsAreRetried() {
        let lost = PipelineError.network(code: URLError.networkConnectionLost.rawValue, host: "h", message: "")
        let refused = PipelineError.network(code: URLError.cannotConnectToHost.rawValue, host: "h", message: "")
        XCTAssertTrue(OpenAICompatibleProvider.isTransient(lost, local: false))
        XCTAssertTrue(OpenAICompatibleProvider.isTransient(refused, local: true))     // local bridge restarting
        XCTAssertFalse(OpenAICompatibleProvider.isTransient(refused, local: false))
        XCTAssertTrue(OpenAICompatibleProvider.isTransient(PipelineError.http(502, ""), local: true))
        XCTAssertFalse(OpenAICompatibleProvider.isTransient(PipelineError.http(401, ""), local: true))
    }

    func testTrashRemovesMeetingFilesButKeepsProject() throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent("echowise-trash-\(UUID().uuidString)")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        try "keep".write(to: project.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        var m = Meeting.new(title: "删除测试", date: Date(timeIntervalSince1970: 1_000_000_000 + Double.random(in: 0...1e6)))
        m.bindProject(project)
        let store = MeetingStore()
        try store.save(m)
        try m.publish("稿", as: "原始稿.txt")
        try store.trash(m)
        XCTAssertFalse(fm.fileExists(atPath: m.folder.path))
        XCTAssertFalse(fm.fileExists(atPath: m.outputDir!.path))
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent(Meeting.projectNotesDir).path))   // emptied -> removed
        XCTAssertTrue(fm.fileExists(atPath: project.appendingPathComponent("other.txt").path))               // project untouched
    }

    func testArchivedFlagRoundTrips() throws {
        var m = Meeting.new(title: "归档")
        m.archived = true
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        XCTAssertTrue(try d.decode(Meeting.self, from: e.encode(m)).isArchived)
        // Old meeting.json without the key still decodes, as not archived.
        let old = #"{"id":"x","title":"t","date":"2026-10-16T00:00:00Z","audioFile":"audio.m4a","duration":0,"status":"done","context":"","model":"","outputs":{}}"#
        XCTAssertFalse(try d.decode(Meeting.self, from: Data(old.utf8)).isArchived)
    }
}
