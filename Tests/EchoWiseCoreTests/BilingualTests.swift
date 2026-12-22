import XCTest
@testable import EchoWiseCore

final class BilingualTests: XCTestCase {
    func testDominantLanguage() {
        XCTAssertEqual(NoteLanguage.dominant(in: "我们今天讨论 Q4 的 roadmap 和 KPI，电池方案按 B 推进。"), .zh)
        XCTAssertEqual(NoteLanguage.dominant(in: "Let's review the Q4 roadmap. 电池 is fine, the KPI target stays the same."), .en)
    }

    func testEnglishMeetingIsWrittenInEnglishButRestorationIsNot() async throws {
        let p = EchoProvider()
        let pipe = NotesPipeline(provider: p)
        _ = try await pipe.generate(.brief, corrected: "x", title: "T", date: "d", glossary: Glossary(), language: .en)
        XCTAssertTrue(p.sent[0].content.contains("都用英文撰写"))
        _ = try await pipe.generate(.restored, corrected: "x", title: "T", date: "d", glossary: Glossary(), language: .en)
        XCTAssertFalse(p.sent[0].content.contains("都用英文撰写"))
    }

    func testTranslationKeepsVisualsAndDropsProvenance() async throws {
        let p = EchoProvider()
        let md = Provenance.line(service: "DeepSeek（个人账号）", model: "deepseek-flash") + "\n\n# 会议纪要精要｜T\n> [!结论] 好"
        _ = try await NotesPipeline(provider: p).translate(md, to: .en)
        let u = p.sent[0].content
        XCTAssertTrue(u.contains("[!Conclusion]") && u.contains("> [!结论] 好"))
        XCTAssertFalse(u.contains("整理于"), "the grey provenance line is not translated")
        let translatedLine = Provenance.line(service: "DeepSeek", model: "").replacingOccurrences(of: " 整理于 ", with: " 翻译于 ")
        XCTAssertNotNil(Provenance.text(of: translatedLine), "a translation's line is still recognised (and left out of copies)")
    }

    func testCopyLeavesOutProvenance() {
        let md = Provenance.line(service: "Ollama（个人账号）", model: "qwen2.5:7b", transcription: "本机离线引擎 whisper.cpp（未联网，录音不出本机）") + "\n\n# 标题"
        XCTAssertTrue(md.contains("Ollama（个人账号）") && md.contains("未联网"))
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
