import XCTest
@testable import EchoWiseCore

final class BilingualTests: XCTestCase {
    func testDominantLanguage() {
        XCTAssertEqual(NoteLanguage.dominant(in: "我们今天讨论 Q4 的 roadmap 和 KPI，电池方案按 B 推进。"), .zh)
        XCTAssertEqual(NoteLanguage.dominant(in: "Let's review the Q4 roadmap. 电池 is fine, the KPI target stays the same."), .en)
    }

    func testEnglishMeetingGetsEnglishPrompts() async throws {
        let p = EchoProvider()
        let pipe = NotesPipeline(provider: p)
        _ = try await pipe.generate(.brief, corrected: "x", title: "T", date: "d", glossary: Glossary(), language: .en)
        let brief = p.sent[0].content
        XCTAssertTrue(brief.contains("# Brief Meeting Notes | T") && brief.contains("[!Conclusion]"))
        XCTAssertNil(brief.range(of: "\\p{Han}", options: .regularExpression), "an English prompt has no Chinese")
        _ = try await pipe.generate(.restored, corrected: "x", title: "T", date: "d", glossary: Glossary(), language: .en)
        XCTAssertTrue(p.sent[0].content.contains("Keep the speakers' own language"))
        _ = try await pipe.generate(.full, corrected: "x", title: "T", date: "d", glossary: Glossary(), language: .zh)
        XCTAssertTrue(p.sent[0].content.contains("# 会议纪要完整版｜T"))
    }

    func testDetectAndQAPromptsFollowLanguage() {
        let en = Prompts.detect(text: "t", decided: [], hints: [], context: "", language: .en)
        XCTAssertTrue(en.hasPrefix("You help correct meeting transcripts") && en.contains("人名|系统/产品"))
        XCTAssertTrue(Prompts.detect(text: "t", decided: [], hints: [], context: "").hasPrefix("你是会议录音转写稿的纠错助手"))
        XCTAssertTrue(QAPrompts.system(.en).contains("Answer in English"))
        XCTAssertTrue(QAPrompts.user(question: "q", notes: [(.brief, "n")], attachments: [], history: [], title: "T", date: "d",
                                     language: .en).contains("[Brief notes]"))
        XCTAssertTrue(PeopleHints.prompt(attendees: ["Ming Li"], me: SelfName(name: "Elvin", aliases: []), language: .en)
            .contains("[People reference]"))
    }

    func testMeetingLanguage() {
        XCTAssertEqual(MeetingLanguage.en.noteLanguage(for: "全是中文的会议内容"), .en)
        XCTAssertEqual(MeetingLanguage.zh.noteLanguage(for: "All English here"), .zh)
        XCTAssertEqual(MeetingLanguage.auto.noteLanguage(for: "All English here, nothing else"), .en)
        XCTAssertEqual(MeetingLanguage.auto.whisperCode, "auto")
    }

    func testProvenanceInBothLanguages() {
        let at = Date(timeIntervalSince1970: 0)
        let en = Provenance.line(service: "DeepSeek", model: "m", at: at, transcription: "本机离线引擎 whisper.cpp", number: "IN-1", english: true)
        let t = Provenance.text(of: en)!
        XCTAssertTrue(t.hasPrefix("Written by DeepSeek · m on ") && t.contains("Transcription: on-device offline engine whisper.cpp")
                      && t.contains("Meeting no. IN-1"), t)
        let zh = Provenance.localize(t, english: false)
        XCTAssertEqual(zh, Provenance.text(of: Provenance.line(service: "DeepSeek", model: "m", at: at,
                                                                transcription: "本机离线引擎 whisper.cpp", number: "IN-1", english: false)))
        let edited = Provenance.markEdited(en + "\n\n# X", how: "手动编辑", at: at, english: true)
        XCTAssertTrue(Provenance.text(of: edited.components(separatedBy: "\n")[0])!.contains(" · edited by hand on "))
        let tr = Provenance.translated(en, from: .zh, english: true)
        XCTAssertTrue(Provenance.text(of: tr)!.hasPrefix("Translated by ") && tr.contains("from the Chinese original"), tr)
    }

    func testTranslationKeepsVisualsAndDropsProvenance() async throws {
        let p = EchoProvider()
        let md = Provenance.line(service: "DeepSeek", model: "deepseek-flash") + "\n\n# 会议纪要精要｜T\n> [!结论] 好"
        _ = try await NotesPipeline(provider: p).translate(md, to: .en)
        let u = p.sent[0].content
        XCTAssertTrue(u.contains("[!Conclusion]") && u.contains("> [!结论] 好"))
        XCTAssertFalse(u.contains("整理于"), "the grey provenance line is not translated")
        let translatedLine = Provenance.line(service: "DeepSeek", model: "").replacingOccurrences(of: " 整理于 ", with: " 翻译于 ")
        XCTAssertNotNil(Provenance.text(of: translatedLine), "a translation's line is still recognised (and left out of copies)")
    }

    func testCopyLeavesOutProvenance() {
        let md = Provenance.line(service: "Ollama", model: "qwen2.5:7b", transcription: "本机离线引擎 whisper.cpp（未联网，录音不出本机）") + "\n\n# 标题"
        XCTAssertTrue(md.contains("Ollama") && md.contains("未联网"))
        XCTAssertEqual(Provenance.strip(md), "# 标题")
        XCTAssertFalse(NoteHTML.plainText(Provenance.strip(md)).contains("整理于"))
    }
}

final class TranslateLiveTests: XCTestCase {
    func testTranslateLive() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["ECHOWISE_IT_QA_URL"].flatMap(URL.init(string:)), let path = env["ECHOWISE_IT_TEXT"],
              let md = try? String(contentsOfFile: path, encoding: .utf8) else { throw XCTSkip("not configured") }
        let p = OpenAICompatibleProvider(displayName: "live", baseURL: url, apiKey: env["ECHOWISE_IT_QA_KEY"] ?? "",
                                         model: env["ECHOWISE_IT_QA_MODEL"] ?? "auto", timeout: 300)
        let out = try await NotesPipeline(provider: p).translate(md, to: .en)
        print("translated:\n\(out)")
        XCTAssertTrue(out.contains("[!Conclusion]") || out.contains("[!CONCLUSION]"))
        XCTAssertTrue(out.contains("{{New}}"))
    }
}
