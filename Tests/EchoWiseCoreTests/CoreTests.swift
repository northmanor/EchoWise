import XCTest
@testable import EchoWiseCore

final class GlossaryTests: XCTestCase {
    func testRecordReplaceKeepSkip() {
        var g = Glossary()
        g.record(DecisionRecord(meetingID: "m1", original: "Triple", chosen: "Tripo", option: .suggestion))
        g.record(DecisionRecord(meetingID: "m1", original: "Opus 5.5", chosen: "Opus 5.5", option: .keep))
        g.record(DecisionRecord(meetingID: "m1", original: "卡比", chosen: nil, option: .skip))
        g.record(DecisionRecord(meetingID: "m1", original: "Emit 2.5", chosen: "Image 2.5", option: .custom, remember: false))
        XCTAssertEqual(g.terms.count, 2)
        XCTAssertEqual(g.decidedSurfaces, ["Tripo", "Triple", "Opus 5.5"])
        XCTAssertEqual(g.terms.first { $0.canonical == "Opus 5.5" }?.decision, .keep)
    }

    func testApplyLongestFirstAndRawUntouched() {
        var g = Glossary()
        g.record(DecisionRecord(meetingID: "m", original: "废墟", chosen: "Apollo", option: .suggestion))
        g.record(DecisionRecord(meetingID: "m", original: "废墟系统", chosen: "Apollo系统", option: .suggestion))
        let raw = "把数据推到废墟系统，废墟里没有"
        let r = g.apply(to: raw)
        XCTAssertEqual(r.text, "把数据推到Apollo系统，Apollo里没有")
        XCTAssertEqual(raw, "把数据推到废墟系统，废墟里没有")
    }

    func testDisabledPackIsIgnored() {
        var g = Glossary()
        g.record(DecisionRecord(meetingID: "m", original: "ICT", chosen: "ICC", option: .suggestion, pack: "项目 A"))
        g.packs[g.packs.firstIndex { $0.name == "项目 A" }!].enabled = false
        XCTAssertEqual(g.apply(to: "ICT").text, "ICT")
        XCTAssertTrue(g.decidedSurfaces.isEmpty)
    }

    func testKeepThenLaterReplaceRemovesStaleKeep() {
        var g = Glossary()
        g.record(DecisionRecord(meetingID: "m", original: "Astro", chosen: "Astro", option: .keep))
        g.record(DecisionRecord(meetingID: "m", original: "Astro", chosen: "Astra", option: .suggestion))
        XCTAssertEqual(g.terms.count, 1)
        XCTAssertEqual(g.terms[0].canonical, "Astra")
        XCTAssertEqual(g.terms[0].variants, ["Astro"])
    }

    func testExportImportMerge() throws {
        var a = Glossary()
        a.record(DecisionRecord(meetingID: "m", original: "SQ", chosen: "SKU", option: .suggestion, pack: "项目 A"))
        var b = try Glossary.importJSON(a.exportJSON())
        b.record(DecisionRecord(meetingID: "m", original: "sql", chosen: "SKU", option: .suggestion, pack: "项目 A"))
        a.merge(b)
        XCTAssertEqual(a.terms.count, 1)
        XCTAssertEqual(Set(a.terms[0].variants), ["SQ", "sql"])
    }
}

final class SuspectTests: XCTestCase {
    let text = "也用到了Astra去做校验，然后让Astro这个模型校对，ASTRO很好。16天完成。Opus 5.5编程"

    func testFilterRules() {
        let raw = [
            RawSuspectLike(term: "16天", suggestions: [Suggestion(text: "16天")]),           // echo -> drop
            RawSuspectLike(term: "Opus 5.5", suggestions: [Suggestion(text: "Opus 4.5")]),   // decided -> drop
            RawSuspectLike(term: "不存在", suggestions: [Suggestion(text: "x")]),              // not in text -> drop
            RawSuspectLike(term: "Astra", suggestions: [Suggestion(text: "Astro")]),
        ]
        let s = SuspectFilter.build(from: raw, text: text, decided: ["Opus 5.5"])
        XCTAssertEqual(s.map(\.primary), ["Astra"])
    }

    func testMergeVariantsIntoOneQuestion() {
        let raw = [
            RawSuspectLike(term: "Astra", suggestions: [Suggestion(text: "Astro")]),
            RawSuspectLike(term: "Astro", suggestions: [Suggestion(text: "Astra")]),
            RawSuspectLike(term: "ASTRO", suggestions: [Suggestion(text: "Astra")]),
        ]
        let s = SuspectFilter.build(from: raw, text: text, decided: [])
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(Set(s[0].terms), ["Astra", "Astro", "ASTRO"])
        XCTAssertEqual(s[0].occurrences, 3)
    }

    func testCorrectionsForMergedSuspect() {
        let sus = Suspect(terms: ["Astra", "Astro", "ASTRO"], suggestions: [Suggestion(text: "Astra")])
        let recs = Corrections.records(for: sus, option: .suggestion, chosen: "Astra", remember: true, pack: "默认", meetingID: "m")
        XCTAssertEqual(Corrections.apply(recs, to: text), "也用到了Astra去做校验，然后让Astra这个模型校对，Astra很好。16天完成。Opus 5.5编程")
        var g = Glossary(); recs.forEach { g.record($0) }
        XCTAssertEqual(g.terms.count, 1)
        XCTAssertEqual(Set(g.terms[0].variants), ["Astro", "ASTRO"])
    }

    func testJSONExtractFromFencedOutput() throws {
        let out = "好的，结果如下：\n```json\n[{\"term\":\"Astra\",\"suggestions\":[{\"text\":\"Astro\",\"reason\":\"r\"}],\"confidence\":\"low\"}]\n```"
        let r = try JSONExtract.suspects(from: out)
        XCTAssertEqual(r.first?.term, "Astra")
        XCTAssertEqual(r.first?.confidence, "low")
    }
}

final class MiscTests: XCTestCase {
    func testSRTParse() {
        let srt = "1\n00:00:00,000 --> 00:00:02,500\n要聊AI对游戏的影响\n\n2\n00:01:02,000 --> 00:01:04,000\n像Triple是3D建模\n"
        let s = SRT.parse(srt)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[1].start, 62, accuracy: 0.001)
    }

    func testVoiceMemoDate() {
        let d = MeetingStore.voiceMemoDate("20261016 155354.m4a")
        XCTAssertEqual(d.map { Meeting.idFormatter.string(from: $0) }, "20261016-155354")
    }

    func testMarkdownToHTML() {
        let h = Exporter.htmlDocument("# 标题\n- **要点**一\n- 二\n正文")
        XCTAssertTrue(h.contains("<h1>标题</h1>"))
        XCTAssertTrue(h.contains("<ul><li><b>要点</b>一</li><li>二</li></ul><p>正文</p>"))
    }

    func testRemoteDetection() {
        let local = OpenAICompatibleProvider(displayName: "k", baseURL: URL(string: "http://127.0.0.1:8765/v1")!, apiKey: "", model: "m")
        let cloud = OpenAICompatibleProvider(displayName: "d", baseURL: URL(string: "https://api.deepseek.com/v1")!, apiKey: "", model: "m")
        XCTAssertFalse(local.isRemote)
        XCTAssertTrue(cloud.isRemote)
    }
}
