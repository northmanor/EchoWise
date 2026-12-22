import XCTest
@testable import EchoWiseCore

final class ConnectionDiagnosisTests: XCTestCase {
    func d(_ e: Error, _ preset: String = "deepseek", url: String = "https://api.deepseek.com/v1", model: String = "deepseek-flash") -> ConnectionDiagnosis {
        ConnectionDiagnosis.diagnose(e, presetID: preset, baseURL: url, model: model)
    }

    func testLocalServiceNotRunning() {
        let r = d(PipelineError.network(code: URLError.cannotConnectToHost.rawValue, host: "127.0.0.1", message: "x"),
                  "custom-abc12345", url: "http://127.0.0.1:8765/v1", model: "m")
        XCTAssertEqual(r.title, "连不上服务")
        XCTAssertTrue(r.suggestions[0].contains("本机服务"))
        XCTAssertNil(r.command)
    }

    func testOllamaModelMissing() {
        let r = d(PipelineError.http(404, #"{"error":"model \"qwen2.5:7b\" not found, try pulling it first"}"#),
                  "ollama", url: "http://127.0.0.1:11434/v1", model: "qwen2.5:7b")
        XCTAssertEqual(r.title, "找不到模型")
        XCTAssertTrue(r.suggestions[0].contains("ollama pull qwen2.5:7b"))
    }

    func testWrongPath404() {
        XCTAssertEqual(d(PipelineError.http(404, "<html>Not Found</html>")).title, "接口地址不对（404）")
    }

    func testAuthBalanceRateDNS() {
        XCTAssertEqual(d(PipelineError.http(401, "{}")).title, "认证失败（API Key 无效）")
        XCTAssertEqual(d(PipelineError.http(402, "Insufficient Balance")).title, "余额不足")
        XCTAssertEqual(d(PipelineError.http(429, "")).title, "请求过多 / 额度不足")
        XCTAssertEqual(d(PipelineError.network(code: URLError.cannotFindHost.rawValue, host: "h", message: "")).title, "找不到这个服务器地址")
        XCTAssertEqual(d(PipelineError.network(code: URLError.timedOut.rawValue, host: "h", message: "")).title, "连接超时")
        XCTAssertEqual(d(PipelineError.http(502, "upstream"), "custom-abc12345").title, "服务暂时不可用（502）")
        XCTAssertEqual(d(PipelineError.badModelOutput("x")).title, "服务返回的内容无法识别")
    }

    func testEveryDiagnosisHasSuggestionsAndDetail() {
        let errors: [Error] = [PipelineError.http(500, ""), PipelineError.http(418, ""), PipelineError.missingConfig("x"),
                               PipelineError.network(code: URLError.notConnectedToInternet.rawValue, host: "h", message: "offline")]
        for e in errors {
            let r = d(e)
            XCTAssertFalse(r.suggestions.isEmpty, r.title)
            XCTAssertFalse(r.detail.isEmpty, r.title)
        }
    }
}
