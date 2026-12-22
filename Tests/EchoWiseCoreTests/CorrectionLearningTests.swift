import XCTest
@testable import EchoWiseCore

final class CorrectionLearningTests: XCTestCase {
    private func s(_ term: String, _ sug: String, _ c: String) -> Suspect {
        Suspect(terms: [term], kind: "术语", occurrences: 1, suggestions: [Suggestion(text: sug)], confidence: c)
    }

    func testQueueSplitsLowConfidenceFirst() {
        let items = [s("阿斯特拉", "Astra", "high"), s("多米", "Domi", "low"), s("Apolo", "Apollo", "medium")]
        let q = AutoCorrection.queue(items)
        XCTAssertEqual(q.items.map(\.suspect.primary), ["多米", "Apolo", "阿斯特拉"])
        XCTAssertEqual(q.lowConfidenceCount, 2)
        XCTAssertEqual(q.autoAppliedCount, 1)
        XCTAssertEqual(q.autoApplied[items[0].id], "Astra")
        let recs = AutoCorrection.autoRecords(items, meetingID: "m")
        XCTAssertEqual(recs.map(\.original), ["阿斯特拉"])
        XCTAssertFalse(recs[0].remember)   // the machine's own picks never grow the glossary
        // Round trip through review.json
        let data = try! JSONEncoder().encode(q)
        XCTAssertEqual(try! JSONDecoder().decode(ReviewQueue.self, from: data).items.count, 3)
    }

    func testReviewAnswersAreLearnedWithSource() {
        var g = Glossary()
        g.record(DecisionRecord(meetingID: "m1", original: "多米", chosen: "Domi", option: .custom, source: TermSource.review))
        XCTAssertEqual(g.terms.first?.source, TermSource.review)
        XCTAssertEqual(g.terms.first?.lastMeetingID, "m1")
        XCTAssertEqual(g.apply(to: "多米很好").text, "Domi很好")
        XCTAssertEqual(g.promptExamples(), ["多米 → Domi"])
        // keep decisions are not examples
        g.record(DecisionRecord(meetingID: "m1", original: "Orion", chosen: "Orion", option: .keep))
        XCTAssertEqual(g.promptExamples().count, 1)
    }

    func testLearnedExamplesReachThePrompt() {
        let p = Prompts.detect(text: "x", decided: [], hints: [], context: "", learned: ["多米 → Domi"])
        XCTAssertTrue(p.contains("多米 → Domi"))
        XCTAssertFalse(Prompts.detect(text: "x", decided: [], hints: [], context: "").contains("人工确认过的纠错"))
    }

    func testEditLearnerFindsTermFixes() {
        let transcript = "今天讨论阿斯特拉项目，还有多米的进度。的确如此。"
        let old = "# 纪要\n- 阿斯特拉项目进入测试\n- 多米的进度正常\n- 的确如此"
        let new = "# 纪要\n- Astra 项目进入测试\n- Domi的进度正常\n- 地确如此\n- 新加的一行"
        let cs = EditLearner.changes(old: old, new: new, transcript: transcript)
        XCTAssertEqual(cs.map(\.original), ["阿斯特拉", "多米"])
        XCTAssertEqual(cs.map(\.corrected), ["Astra", "Domi"])   // trimmed; single-char 的→地 ignored
        // Wording that is not in the transcript (the notes' own phrasing) is not learned
        XCTAssertTrue(EditLearner.changes(old: "- 进入测试阶段", new: "- 开始测试阶段", transcript: transcript).isEmpty)
        // Latin words are compared whole
        let en = EditLearner.changes(old: "Owner: Alec", new: "Owner: Alex", transcript: "Alec will do it")
        XCTAssertEqual(en.first?.original, "Alec"); XCTAssertEqual(en.first?.corrected, "Alex")
    }

    func testCandidatesAcceptDismiss() {
        var g = Glossary()
        let c1 = LearnCandidate(original: "多米", corrected: "Domi", meetingID: "m")
        let c2 = LearnCandidate(original: "阿斯特拉", corrected: "Astra", meetingID: "m")
        XCTAssertEqual(g.addCandidates([c1, c2]), 2)
        XCTAssertEqual(g.addCandidates([LearnCandidate(original: "多米", corrected: "Domi", meetingID: "m2")]), 0)  // duplicate
        g.acceptCandidate(c1.id)
        XCTAssertEqual(g.terms.first?.source, TermSource.edit)
        XCTAssertEqual(g.candidates?.count, 1)
        XCTAssertEqual(g.addCandidates([LearnCandidate(original: "多米", corrected: "Domi", meetingID: "m3")]), 0)  // already learned
        g.dismissCandidate(c2.id)
        XCTAssertEqual(g.candidates?.count, 0)
        XCTAssertEqual(g.addCandidates([LearnCandidate(original: "阿斯特拉", corrected: "Astra", meetingID: "m4")]), 0)  // declined before
    }

    func testOldGlossaryStillDecodesAndStatsCap() throws {
        let old = #"{"version":1,"packs":[{"name":"默认","enabled":true}],"terms":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","canonical":"Astra","variants":["阿斯特拉"],"decision":"replace","pack":"默认","kind":"","hits":2,"created":0,"updated":0}]}"#
        var g = try JSONDecoder().decode(Glossary.self, from: Data(old.utf8))
        XCTAssertNil(g.terms[0].source); XCTAssertNil(g.candidates)
        for i in 0..<210 { g.recordStats("m\(i)") { $0.found = i; $0.time = Date(timeIntervalSince1970: Double(i)) } }
        XCTAssertEqual(g.stats?.count, 200)
        XCTAssertNil(g.stats?["m0"]); XCTAssertNotNil(g.stats?["m209"])
    }
}
