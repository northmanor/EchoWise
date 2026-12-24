import XCTest
@testable import EchoWiseCore

final class NotesEditSearchTests: XCTestCase {
    let sample = """
    <span style="color:#8a8a8a;font-size:12px">由 DeepSeek · deepseek-flash 整理于 2026-11-16 10:00 · 会议编号 IN-20261116-093000</span>

    # 会议纪要完整版｜Nova 销量预测

    - 日期：2026-11-16

    > [!结论] 销量预测先按门店上线

    ## 🎯 讨论内容

    {{新增}} 门店销量预测由 **Alex** 负责，<span style="color:#cf222e">风险</span>是数据不足。

    1. 第一步：收集历史数据
    2. 第二步：校准模型
      - 子项 A

    - [ ] 待办一
    - [x] 已完成项

    | 事项 | 负责人 | 状态 |
    | --- | --- | --- |
    | 预测上线 | Sam | {{待确认}} |

    > [!风险]
    > - 数据可能缺失
    """

    func testHTMLRoundTripKeepsStructure() {
        let body = Provenance.strip(sample)
        let html = NoteHTML.fragment(body, theme: .light)
        let md = NoteHTMLReverse.markdown(fromHTML: html)
        XCTAssertTrue(md.contains("# 会议纪要完整版｜Nova 销量预测"), md)
        XCTAssertTrue(md.contains("> [!结论]"), md)
        XCTAssertTrue(md.contains("> [!风险]"), md)
        XCTAssertTrue(md.contains("## 🎯 讨论内容"), md)
        XCTAssertTrue(md.contains("{{新增}} 门店销量预测由 **Alex** 负责"), md)
        XCTAssertTrue(md.contains("color:#cf222e"), md)
        XCTAssertTrue(md.contains("1. 第一步：收集历史数据"), md)
        XCTAssertTrue(md.contains("  - 子项 A"), md)
        XCTAssertTrue(md.contains("- [ ] 待办一") && md.contains("- [x] 已完成项"), md)
        XCTAssertTrue(md.contains("| 预测上线 | Sam | {{待确认}} |"), md)
        // Stable: a second round trip gives the same Markdown.
        XCTAssertEqual(NoteHTMLReverse.markdown(fromHTML: NoteHTML.fragment(md, theme: .light)), md)
    }

    func testRoundTripOnRealNotesIfPresent() throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EchoWise/meetings")
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var checked = 0, problems: [String] = []
        for id in ids {
            for k in ["会议纪要完整版", "会议纪要精要"] {
                guard let md = try? String(contentsOf: dir.appendingPathComponent("\(id)/\(k).md"), encoding: .utf8) else { continue }
                let body = Provenance.strip(md)
                let once = NoteHTMLReverse.markdown(fromHTML: NoteHTML.fragment(body, theme: .light))
                let twice = NoteHTMLReverse.markdown(fromHTML: NoteHTML.fragment(once, theme: .light))
                if once != twice { problems.append("\(id)/\(k) not stable") }
                // No text lost: the plain text of the original and the round trip match (ignoring spacing).
                // (list numbers excepted: the preview, like any HTML list, numbers items 1, 2, 3 whatever the source said)
                func flat(_ s: String) -> String {
                    NoteHTML.plainText(s).replacingOccurrences(of: #"(?m)^\s*\d+[.)]\s+"#, with: "", options: .regularExpression)
                        .filter { !$0.isWhitespace && $0 != "\u{00A0}" }
                }
                if flat(body) != flat(once) {
                    let a = Array(flat(body)), b = Array(flat(once))
                    let i = (0..<min(a.count, b.count)).first { a[$0] != b[$0] } ?? min(a.count, b.count)
                    problems.append("\(id)/\(k) text changed at \(i): [\(String(a[max(0, i - 20)..<min(a.count, i + 30)]))] vs [\(String(b[max(0, i - 20)..<min(b.count, i + 30)]))]")
                }
                checked += 1
            }
        }
        if checked == 0 { throw XCTSkip("no notes on this Mac") }
        if !problems.isEmpty { print(problems.joined(separator: "\n")); XCTFail("\(problems.count) of \(checked) notes") }
    }

    func testEditorLinesBecomeParagraphs() {
        let md = NoteHTMLReverse.markdown(fromHTML: "<p>第一段</p><div>新的一行</div><div><b>粗</b>体</div>")
        XCTAssertEqual(md, "第一段\n\n新的一行\n\n**粗**体\n")
    }

    func testProvenanceEditMark() {
        let once = Provenance.markEdited(sample, how: "手动编辑", at: Date(timeIntervalSince1970: 0))
        let twice = Provenance.markEdited(once, how: "问答修改")
        let first = twice.components(separatedBy: "\n")[0]
        XCTAssertNotNil(Provenance.text(of: first))
        XCTAssertTrue(first.contains("问答修改于") && !first.contains("手动编辑于"), first)
        XCTAssertTrue(first.contains("会议编号 IN-20261116-093000"))
        XCTAssertEqual(Provenance.strip(twice), Provenance.strip(sample))
    }

    func testPeopleHints() {
        XCTAssertEqual(PeopleHints.displayName("Chen, Alex"), "Alex Chen")
        XCTAssertEqual(PeopleHints.displayName("Kim, Sam (Acme)"), "Sam Kim")
        XCTAssertEqual(PeopleHints.displayName("amy.wang@example.com"), "Amy Wang")
        XCTAssertEqual(PeopleHints.clean(["Chen, Alex", "Alex Chen", "Li, Ming"]), ["Alex Chen", "Ming Li"])
        let me = SelfName(name: "Alex", aliases: ["Alec", "Alix"])
        let p = PeopleHints.prompt(attendees: ["Sam Kim", "Ming Li"], me: me)
        XCTAssertTrue(p.contains("Sam Kim、Ming Li") && p.contains("Alec") && p.contains("统一写成 Alex"), p)
        XCTAssertFalse(p.contains("注意："))
        let clash = PeopleHints.prompt(attendees: ["Alec Zhang"], me: me)
        XCTAssertTrue(clash.contains("注意：参会名单里确实有 Alec Zhang"), clash)
        XCTAssertEqual(PeopleHints.whisperNames(["Sam Kim", "Alex Chen"], me: me), ["Alex", "Sam"])
    }

    func testMeetingNumber() {
        let m = Meeting.new(title: "x", date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(m.number, "EW-" + m.id)
        var old = m; old.meetingNumber = nil           // recorded before 0.2.15
        XCTAssertNil(old.number)
        old.assignNumber(); XCTAssertEqual(old.number, "EW-" + m.id)
        var legacy = m; legacy.meetingNumber = "IN-" + m.id   // numbered before 0.04: keeps its IN- number
        legacy.assignNumber(); XCTAssertEqual(legacy.number, "IN-" + m.id)
        let copy = m.relocated(to: URL(fileURLWithPath: NSTemporaryDirectory()), copy: true)
        XCTAssertEqual(copy.number, "EW-" + copy.id)
        XCTAssertEqual(Meeting.id(fromNumber: "请读取 EchoWise 会议 EW-20261116-093000 的纪要"), "20261116-093000")
        XCTAssertEqual(Meeting.id(fromNumber: "请读取 EchoWise 会议 IN-20261116-093000 的纪要"), "20261116-093000")
        XCTAssertEqual(Meeting.id(fromNumber: "IN-20261116-093000-c2"), "20261116-093000-c2")
    }

    func testSearchRanksAndToleratesTypos() {
        let docs = [
            NoteSearch.Document(id: "a", title: "Nova 销量预测", texts: [sample]),
            NoteSearch.Document(id: "b", title: "Checkout grooming", texts: ["# 纪要\n\n讨论了 Checkout 的下单流程和优惠券使用。"]),
            NoteSearch.Document(id: "c", title: "午餐", texts: ["# 纪要\n\n无关内容"]),
        ]
        XCTAssertEqual(NoteSearch.search("销量预测", in: docs).first?.id, "a")
        XCTAssertEqual(NoteSearch.search("销量的预测", in: docs).first?.id, "a")      // Chinese fuzzy
        XCTAssertEqual(NoteSearch.search("chekout", in: docs).first?.id, "b")         // English typo
        XCTAssertEqual(NoteSearch.search("checkout 下单", in: docs).first?.id, "b")
        XCTAssertTrue(NoteSearch.search("区块链", in: docs).isEmpty)
        let hit = NoteSearch.search("数据不足", in: docs).first
        XCTAssertTrue(hit?.snippet.contains("数据不足") == true, hit?.snippet ?? "")
    }

    func testQAEditsParseAndApply() {
        let answer = """
        已把「Alec」改成「Alex」。
        <<<ECHOWISE_EDITS
        [{"note": "完整版", "find": "Alec", "replace": "Alex"}, {"note": "精要", "find": "不存在的句子", "replace": "x"}]
        ECHOWISE_EDITS>>>
        """
        let (text, edits) = QAEdits.parse(answer)
        XCTAssertEqual(text, "已把「Alec」改成「Alex」。\n")
        XCTAssertEqual(edits.count, 2)
        XCTAssertEqual(edits[0].kind, .full)
        XCTAssertEqual(edits[1].kind, .brief)
        let r = QAEdits.apply([edits[0]], to: "Alec 负责；Alec 跟进")
        XCTAssertEqual(r.text, "Alex 负责；Alex 跟进")
        XCTAssertEqual(r.applied, 2)
        XCTAssertEqual(QAEdits.apply([edits[1]], to: "abc").failed, ["不存在的句子"])
        XCTAssertTrue(QAEdits.looksLikeEdit("把纪要里的张三改成李四"))
        XCTAssertFalse(QAEdits.looksLikeEdit("这次会议有哪些待办？"))
        XCTAssertEqual(QAEdits.parse("普通回答").edits.count, 0)
    }
}
