import XCTest
@testable import EchoWiseCore

/// Real network download of a model into AppPaths.models (1.5 GB). Skipped unless ECHOWISE_IT_DOWNLOAD=medium|turbo.
///   ECHOWISE_IT_DOWNLOAD=medium ECHOWISE_IT_MIRROR=hfMirror swift test --filter ModelDownloadIntegrationTests
final class ModelDownloadIntegrationTests: XCTestCase {
    func testDownloadVerifyInstall() throws {
        guard let name = ProcessInfo.processInfo.environment["ECHOWISE_IT_DOWNLOAD"] else { throw XCTSkip("ECHOWISE_IT_DOWNLOAD not set") }
        let model: WhisperModel = name == "turbo" ? .turbo : .medium
        let mirror = ModelMirror(rawValue: ProcessInfo.processInfo.environment["ECHOWISE_IT_MIRROR"] ?? "") ?? .huggingFace
        let dest = AppPaths.models.appendingPathComponent(model.rawValue)
        try? FileManager.default.removeItem(at: dest)

        let done = expectation(description: "download")
        let log = LockedBuffer()
        let finishedPath = LockedBuffer()
        let d = ModelDownloader(model: model) { e in
            switch e {
            case .progress(let f, _): if Int(f * 100) % 25 == 0 { log.append("\(Int(f * 100))% ") }
            case .verifying: log.append("verify ")
            case .finished(let u): finishedPath.append(u.path); done.fulfill()
            case .failed(let m): log.append("FAILED \(m)"); done.fulfill()
            case .cancelled: log.append("cancelled"); done.fulfill()
            }
        }
        let t0 = Date()
        d.start(mirror: mirror)
        wait(for: [done], timeout: 1800)
        print("download \(model.rawValue) via \(mirror.rawValue): \(Int(Date().timeIntervalSince(t0)))s events=\(log.last(200))")
        XCTAssertEqual(finishedPath.last(4000), dest.path)
        XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? Int64, model.expectedBytes)
    }
}
