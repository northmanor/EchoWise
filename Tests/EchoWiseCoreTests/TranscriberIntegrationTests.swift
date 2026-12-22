import XCTest
@testable import EchoWiseCore

/// Real-audio integration test. Skipped unless ECHOWISE_IT_AUDIO points at an audio file.
///   ECHOWISE_IT_AUDIO="/path/to/memo.m4a" swift test --filter TranscriberIntegrationTests
final class TranscriberIntegrationTests: XCTestCase {
    func testTranscribeRealAudio() async throws {
        guard let path = ProcessInfo.processInfo.environment["ECHOWISE_IT_AUDIO"] else { throw XCTSkip("ECHOWISE_IT_AUDIO not set") }
        let t = WhisperCLITranscriber()
        try XCTSkipUnless(t.isInstalled && t.pickModel() != nil, "whisper-cli or model missing")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-it-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let seen = LockedBuffer()
        let r = try await t.transcribe(audio: URL(fileURLWithPath: path), outDir: out, prompt: "以下是会议录音，涉及术语：Tripo、生图。") { p in
            seen.append("\(Int(p * 100)) ")
        }
        print("IT model=\(r.modelName) seconds=\(r.seconds) chars=\(r.text.count) segments=\(r.segments.count) hints=\(r.lowConfidenceHints.count) loops=\(r.repetitionLoops) progress=\(seen.last(80)) text=\(r.text.prefix(60).replacingOccurrences(of: "\n", with: "⏎"))")
        XCTAssertGreaterThan(r.text.count, 5)
        XCTAssertEqual(r.repetitionLoops, 0)
        XCTAssertFalse(r.segments.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("raw.srt").path))
    }
}
