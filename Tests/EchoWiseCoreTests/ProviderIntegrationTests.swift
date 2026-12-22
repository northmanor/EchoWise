import XCTest
@testable import EchoWiseCore

/// Live check against a real OpenAI-compatible service. Skipped unless a key is provided via env:
///   ECHOWISE_IT_DEEPSEEK_KEY=sk-... swift test --filter ProviderIntegrationTests
final class ProviderIntegrationTests: XCTestCase {
    func testDeepSeekModelsAndPing() async throws {
        guard let key = ProcessInfo.processInfo.environment["ECHOWISE_IT_DEEPSEEK_KEY"], !key.isEmpty else { throw XCTSkip("no key") }
        let preset = ProviderPreset.all.first { $0.id == "deepseek" }!
        var p = OpenAICompatibleProvider(displayName: "DeepSeek", baseURL: URL(string: preset.baseURL)!, apiKey: key, model: preset.defaultModel)
        p.timeout = 45
        let models = try await p.listModels()
        print("deepseek models: \(models)")
        XCTAssertTrue(models.contains(preset.defaultModel), "preset default \(preset.defaultModel) not in \(models)")
        let t0 = Date()
        let reply = try await p.complete([ChatMessage(role: "user", content: "只回复两个字：收到")])
        print("deepseek ping \(String(format: "%.1f", Date().timeIntervalSince(t0)))s: \(reply)")
        XCTAssertFalse(reply.isEmpty)

        // a wrong key must come back as a diagnosed 401, not hang
        var bad = p; bad.apiKey = "sk-invalid"
        do { _ = try await bad.complete([ChatMessage(role: "user", content: "hi")]); XCTFail("expected 401") }
        catch {
            let d = ConnectionDiagnosis.diagnose(error, presetID: "deepseek", baseURL: preset.baseURL, model: preset.defaultModel)
            XCTAssertEqual(d.title, "认证失败（API Key 无效）")
        }
    }
}
