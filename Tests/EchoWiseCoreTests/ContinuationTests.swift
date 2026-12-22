import XCTest
@testable import EchoWiseCore

/// Serves canned chat/completions answers in order and records the requests.
final class StubLLM: URLProtocol {
    nonisolated(unsafe) static var answers: [(String, String)] = []   // (content, finish_reason)
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody
        if data == nil, let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
            s.close(); data = d
        }
        Self.bodies.append((try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any] ?? [:])
        let (content, finish) = Self.answers.removeFirst()
        let json = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content], "finish_reason": finish]],
                                                                "usage": ["prompt_tokens": 10, "completion_tokens": 5]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: json)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ContinuationTests: XCTestCase {
    override func setUp() { URLProtocol.registerClass(StubLLM.self); StubLLM.bodies = [] }
    override func tearDown() { URLProtocol.unregisterClass(StubLLM.self) }
    func provider() -> OpenAICompatibleProvider {
        OpenAICompatibleProvider(displayName: "t", baseURL: URL(string: "https://stub.invalid/v1")!, apiKey: "k", model: "m")
    }

    func testCutOffNoteIsContinued() async throws {
        StubLLM.answers = [("# 纠错还原稿\n第一段", "length"), ("```markdown\n第二段", "length"), ("第三段。", "stop")]
        let out = try await provider().complete([ChatMessage(role: "user", content: "写")])
        XCTAssertEqual(out, "# 纠错还原稿\n第一段第二段第三段。")
        XCTAssertEqual(StubLLM.bodies.count, 3)
        let msgs = StubLLM.bodies[2]["messages"] as? [[String: String]] ?? []
        XCTAssertEqual(msgs.map { $0["role"] ?? "" }, ["user", "assistant", "user"])
        XCTAssertEqual(msgs[1]["content"], "# 纠错还原稿\n第一段第二段")
    }

    func testGivesUpAfterLimit() async {
        StubLLM.answers = Array(repeating: ("长", "length"), count: 3)
        var p = provider(); p.maxContinuations = 2
        do { _ = try await p.complete([ChatMessage(role: "user", content: "写")]); XCTFail("should throw") }
        catch { XCTAssertTrue("\(error)".contains("续写 2 次")) }
    }

    func testCutOffJSONIsNotContinued() async throws {
        StubLLM.answers = [("[{\"term\":\"a\"},{\"te", "length")]
        let out = try await provider().complete([ChatMessage(role: "user", content: "列")])
        XCTAssertTrue(out.hasPrefix("[{"))
        XCTAssertEqual(StubLLM.bodies.count, 1)
    }
}
