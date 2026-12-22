import AppKit
import XCTest
@testable import EchoWiseCore

/// Records what was sent so the prompt can be checked without a real model.
final class EchoProvider: LLMProvider, @unchecked Sendable {
    var sent: [ChatMessage] = []
    var displayName = "echo"; var destination = "local"; var isRemote = false
    func complete(_ messages: [ChatMessage]) async throws -> String { sent = messages; return "```markdown\n**结论**：有 2 项待办\n```" }
}

final class QATests: XCTestCase {
    var tmp: URL!
    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("qa-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func testPromptCarriesNotesAttachmentsHistoryAndStripsFence() async throws {
        let p = EchoProvider()
        var prev = QAItem(question: "谁负责电池测试？", scope: [.brief]); prev.answer = "张三"
        let pending = QAItem(question: "附件报价和会上一致吗？", scope: [.brief, .full])
        let ans = try await QAService(provider: p).answer(pending, notes: [(.brief, "精要正文"), (.full, "完整版正文")],
                                                           attachmentTexts: [("报价.txt", "单价 12 元")], history: [prev, pending],
                                                           title: "季度复盘", date: "2026-10-19")
        XCTAssertEqual(ans, "**结论**：有 2 项待办\n")
        XCTAssertEqual(p.sent.first?.role, "system")
        let u = p.sent[1].content
        for s in ["【会议纪要精要】", "精要正文", "【会议纪要完整版】", "完整版正文", "【附件《报价.txt》】", "单价 12 元",
                  "问：谁负责电池测试？", "答：张三", "【问题】\n附件报价和会上一致吗？"] {
            XCTAssertTrue(u.contains(s), "missing \(s)")
        }
        XCTAssertFalse(u.contains("问：附件报价"), "the question itself must not appear as history")
    }

    func testExtractTextRtfAndUnsupported() throws {
        let t = tmp.appendingPathComponent("a.md"); try "# 标题\n内容".write(to: t, atomically: true, encoding: .utf8)
        XCTAssertEqual(try AttachmentReader.extract(t).kind, .text)
        let rtf = tmp.appendingPathComponent("b.rtf")
        let data = try NSAttributedString(string: "富文本附件内容").data(from: NSRange(location: 0, length: 7),
                                                                       documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try data.write(to: rtf)
        XCTAssertEqual(try AttachmentReader.extract(rtf).text, "富文本附件内容")
        let bad = tmp.appendingPathComponent("c.zip"); try Data([1, 2]).write(to: bad)
        XCTAssertThrowsError(try AttachmentReader.extract(bad))
        let (capped, cut) = AttachmentReader.capped(String(repeating: "字", count: 20), limit: 5)
        XCTAssertTrue(cut); XCTAssertTrue(capped.hasPrefix("字字字字字\n……"))
    }

    func testImageOCR() throws {
        let img = NSImage(size: NSSize(width: 900, height: 200))
        img.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 200).fill()
        ("Budget 2026 approved" as NSString).draw(at: NSPoint(x: 30, y: 70),
                                                   withAttributes: [.font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black])
        img.unlockFocus()
        let png = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let u = tmp.appendingPathComponent("shot.png"); try png.write(to: u)
        let r = try AttachmentReader.extract(u)
        XCTAssertEqual(r.kind, .image)
        XCTAssertTrue(r.text.contains("2026 approved"), "OCR got: \(r.text)")
    }

    func testFollowUpsStayInTheirThread() {
        var a = QAItem(question: "主问题A", scope: [.brief]); a.answer = "答A"
        var b = QAItem(question: "主问题B", scope: [.brief]); b.answer = "答B"
        var f1 = QAItem(question: "A的追问1", scope: [.brief], parentID: a.id); f1.answer = "答A1"
        let f2 = QAItem(question: "A的追问2", scope: [.brief], parentID: a.id)
        let all = [a, b, f1, f2]
        XCTAssertEqual(QAService.context(for: f2, in: all).map(\.question), ["主问题A", "A的追问1"], "only its own thread, B excluded")
        let newRoot = QAItem(question: "新问题", scope: [.brief])
        XCTAssertEqual(QAService.context(for: newRoot, in: all + [newRoot]).map(\.question), ["主问题A", "主问题B"], "roots only")
        let md = QAStore.markdown(all, title: "t")
        XCTAssertTrue(md.contains("## Q1. 主问题A") && md.contains("### 追问 1：A的追问1") && md.contains("## Q2. 主问题B"))
        XCTAssertLessThan(md.range(of: "追问 1")!.lowerBound, md.range(of: "## Q2")!.lowerBound, "follow-ups are listed under their question")
    }

    func testStoreRoundTripInterruptedAndMarkdown() throws {
        var m = Meeting.new(title: "QA测试")
        m.id = "qa-test-\(UUID().uuidString.prefix(6))"
        defer { try? FileManager.default.removeItem(at: m.folder) }
        var done = QAItem(question: "结论是什么？", scope: [.brief]); done.answer = "通过"; done.answeredAt = Date()
        let pending = QAItem(question: "还在问", scope: [.full])
        try QAStore.save([done, pending], for: m)
        let loaded = QAStore.load(m)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertNil(loaded[0].error)
        XCTAssertFalse(loaded[1].isPending, "a pair left pending by a quit is marked interrupted")
        XCTAssertNotNil(loaded[1].error)
        let md = QAStore.markdown(loaded, title: m.title)
        XCTAssertTrue(md.contains("## Q1. 结论是什么？") && md.contains("通过"))
        XCTAssertFalse(md.contains("还在问"), "unanswered pairs are not published")

        let src = tmp.appendingPathComponent("说明.txt"); try "附件正文".write(to: src, atomically: true, encoding: .utf8)
        let a = try QAStore.ingest(src, into: m)
        XCTAssertEqual(QAStore.text(of: a, in: m), "附件正文")
        XCTAssertTrue(FileManager.default.fileExists(atPath: QAStore.attachmentURL(a, in: m).path))
    }
}

/// Live Q&A through a running provider (e.g. a local OpenAI-compatible service). Skipped unless configured:
///   ECHOWISE_IT_QA_URL=http://127.0.0.1:8765/v1 ECHOWISE_IT_QA_KEY=<token> ECHOWISE_IT_QA_NOTE=/path/会议纪要精要.md swift test --filter QALiveTests
final class QALiveTests: XCTestCase {
    func testAnswerFromRealNote() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["ECHOWISE_IT_QA_URL"], let note = env["ECHOWISE_IT_QA_NOTE"],
              let text = try? String(contentsOfFile: note, encoding: .utf8) else { throw XCTSkip("not configured") }
        let p = OpenAICompatibleProvider(displayName: "live", baseURL: URL(string: url)!, apiKey: env["ECHOWISE_IT_QA_KEY"] ?? "",
                                         model: env["ECHOWISE_IT_QA_MODEL"] ?? "qwen2.5:7b", timeout: 180)
        let q = QAItem(question: "用一句话说这次会议的结论；附件里的预算数字是多少？", scope: [.brief])
        let t0 = Date()
        let a = try await QAService(provider: p).answer(q, notes: [(.brief, text)], attachmentTexts: [("预算.txt", "项目预算：38 万元")],
                                                         history: [], title: "live", date: "2026-10-19")
        print("QA live \(String(format: "%.1f", Date().timeIntervalSince(t0)))s:\n\(a)")
        XCTAssertTrue(a.contains("38"), "answer should use the attachment")
    }
}

final class ProvenanceTests: XCTestCase {
    func testStampRenderExportAndStrip() {
        let line = Provenance.line(service: "DeepSeek", model: "deepseek-flash", at: Date(timeIntervalSince1970: 0), transcription: "whisper.cpp v1.9.5 / large-v3-turbo")
        XCTAssertTrue(line.contains("由 DeepSeek · deepseek-flash 整理于 ") && line.contains("转录：whisper.cpp v1.9.5 / large-v3-turbo"))
        let md = Provenance.stamp("# 会议纪要精要｜X\n正文", with: line)
        XCTAssertTrue(md.hasPrefix(line + "\n\n# 会议纪要精要"))
        XCTAssertEqual(Provenance.stamp(md, with: line), md, "re-stamping replaces, never stacks")
        XCTAssertEqual(Provenance.strip(md), "# 会议纪要精要｜X\n正文")
        XCTAssertTrue(Exporter.plain(md).hasPrefix("〔由 DeepSeek"), "txt gets a plain bracketed line, no tags")
        XCTAssertTrue(Exporter.htmlDocument(md).contains("<p style='color:#8a8a8a;font-size:9pt'>由 DeepSeek"), "docx gets small grey text")
        let (_, styles) = InlineHTML.mark(line)
        XCTAssertNotNil(styles.first?.color, "the app renders it grey via the inline span")
    }
}
