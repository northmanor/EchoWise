import XCTest
@testable import EchoWiseCore

final class TranscriptRobustnessTests: XCTestCase {
    func testRepetitionLoopCollapsed() {
        let r = RepetitionGuard.clean("你说你是" + String(repeating: "哒", count: 80) + "这个玩具很好玩")
        XCTAssertEqual(r.text, "你说你是\(RepetitionGuard.marker)这个玩具很好玩")
        XCTAssertEqual(r.loops, 1)
    }

    func testNormalTextUntouched() {
        let s = "哈哈哈，好的好的。\n1\n00:00:00,000 --> 00:00:12,520\n这个玩具很好玩"
        XCTAssertEqual(RepetitionGuard.clean(s).loops, 0)
    }

    func testMultiCharLoop() {
        XCTAssertEqual(RepetitionGuard.clean(String(repeating: "谢谢", count: 30)).loops, 1)
    }

    func testStreamingSHA256() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-sha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: u) }
        try Data("abc".utf8).write(to: u)
        XCTAssertEqual(try ModelDownloader.sha256(of: u), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testDownloadableModelsArePinned() {
        for m in WhisperModel.downloadable {
            XCTAssertNotNil(m.sha256, "\(m)"); XCTAssertNotNil(m.expectedBytes, "\(m)")
            XCTAssertTrue(m.downloadURL(mirror: .hfMirror).absoluteString.hasPrefix("https://hf-mirror.com/"))
        }
    }

    /// The bundled engine must be found before Homebrew's. ECHOWISE_APP=<path to EchoWise.app> to check a built bundle.
    func testBundledEngineLayout() throws {
        guard let app = ProcessInfo.processInfo.environment["ECHOWISE_APP"] else { throw XCTSkip("ECHOWISE_APP not set") }
        let bin = URL(fileURLWithPath: app).appendingPathComponent("Contents/MacOS/whisper-cli")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path))
    }

    /// ECHOWISE_REAL_RAW=<raw.txt> : run the guards on a real transcript and print what they did.
    func testRealTranscriptGuard() throws {
        guard let p = ProcessInfo.processInfo.environment["ECHOWISE_REAL_RAW"] else { throw XCTSkip("ECHOWISE_REAL_RAW not set") }
        let s = String(decoding: try Data(contentsOf: URL(fileURLWithPath: p)), as: UTF8.self)
        let r = RepetitionGuard.cleanAll(s)
        print("REAL lines \(s.components(separatedBy: "\n").count) -> \(r.text.components(separatedBy: "\n").count), markers \(r.loops)")
        print("REAL tail:", r.text.components(separatedBy: "\n").suffix(6))
    }

    func testSentenceLoopCollapsed() {
        let loop = Array(repeating: "我們是把他們拖延,對吧?", count: 600)
        let txt = (["那个Magic你帮我回忆一下", "就是我最后比如算出来一个数"] + loop + ["好，今天先到这"]).joined(separator: "\n")
        let r = RepetitionGuard.cleanAll(txt)
        XCTAssertEqual(r.text.components(separatedBy: "\n"),
                       ["那个Magic你帮我回忆一下", "就是我最后比如算出来一个数", "我們是把他們拖延,對吧?", RepetitionGuard.marker, "好，今天先到这"])
        XCTAssertEqual(r.loops, 1)
        // Hallucinated outro with a dropped character, 57 times -> one marker.
        let h = RepetitionGuard.cleanAll(Array(repeating: "打赏支持明镜与点栏目", count: 57).joined(separator: "\n") + "\n正文开始")
        XCTAssertEqual(h.text, RepetitionGuard.marker + "\n正文开始")
        // A few genuine 「对」 stay; a real sentence said twice stays.
        XCTAssertEqual(RepetitionGuard.cleanAll("对\n对\n对\n对\n好的").loops, 0)
        XCTAssertEqual(RepetitionGuard.cleanAll("这个方案下周再看\n这个方案下周再看\n好").loops, 0)
        // srt keeps its cue structure.
        var srt = ""
        for i in 1...10 { srt += "\(i)\n00:00:0\(i % 10),000 --> 00:00:0\(i % 10),900\n我們是把他們拖延,對吧?\n\n" }
        let s = RepetitionGuard.cleanAll(srt)
        XCTAssertEqual(SRT.parse(s.text).count, 10)
        XCTAssertEqual(s.text.components(separatedBy: "我們是把他們拖延").count - 1, 1)
    }

    func testHallucinationLinesDropped() {
        let srt = "1\n00:00:00,000 --> 00:00:06,000\n中文字幕 李宗盛\n\n2\n00:00:09,000 --> 00:00:11,000\n这次买来用多久\n\n3\n00:00:14,000 --> 00:00:19,140\n请不吝点赞 订阅 转发 打赏支持明镜与点点栏目\n"
        let r = RepetitionGuard.cleanAll(srt)
        XCTAssertEqual(r.loops, 2)
        XCTAssertTrue(r.text.contains("这次买来用多久"))
        XCTAssertFalse(r.text.contains("明镜"))
        XCTAssertEqual(SRT.parse(r.text).count, 3, "srt structure must survive")
        XCTAssertEqual(RepetitionGuard.cleanAll("我们订阅了这个服务，下周转发给财务").loops, 0)
    }

    /// Quiet real recording must be boosted. ECHOWISE_CONV_IN=<quiet m4a> swift test --filter TranscriptRobustnessTests
    func testQuietRecordingIsNormalized() throws {
        guard let p = ProcessInfo.processInfo.environment["ECHOWISE_CONV_IN"] else { throw XCTSkip("ECHOWISE_CONV_IN not set") }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-norm-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: out) }
        let gain = try AudioConverter.toWhisperWAV(input: URL(fileURLWithPath: p), output: out)
        print("normalize gain=\(gain)")
        XCTAssertGreaterThan(gain, 1.5)
        XCTAssertEqual(AudioConverter.duration(of: out), AudioConverter.duration(of: URL(fileURLWithPath: p)), accuracy: 0.2)
    }
}
