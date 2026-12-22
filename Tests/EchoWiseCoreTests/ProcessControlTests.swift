import XCTest
@testable import EchoWiseCore

final class ProcessControlTests: XCTestCase {
    /// 暂停 then 中断 a running child process: it must end promptly with CancellationError (not an exit-code error).
    func testPauseThenStopEndsProcess() async throws {
        let c = ProcessControl()
        let t0 = Date()
        let run = Task { try await runProcess(URL(fileURLWithPath: "/bin/sleep"), ["30"], control: c) { _ in } }
        try await Task.sleep(nanoseconds: 300_000_000)
        c.pause()
        XCTAssertTrue(c.isPaused)
        try await Task.sleep(nanoseconds: 200_000_000)
        c.resume()
        c.pause()
        c.cancel()
        do { try await run.value; XCTFail("should have been stopped") }
        catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
    }

    /// Cancelling the Swift task stops the child too.
    func testTaskCancellationStopsProcess() async throws {
        let run = Task { try await runProcess(URL(fileURLWithPath: "/bin/sleep"), ["30"], control: ProcessControl()) { _ in } }
        try await Task.sleep(nanoseconds: 300_000_000)
        run.cancel()
        do { try await run.value; XCTFail("should have been stopped") }
        catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    /// 中断 before the process starts (still queued): it never runs.
    func testCancelBeforeStart() async throws {
        let c = ProcessControl(); c.cancel()
        do { try await runProcess(URL(fileURLWithPath: "/bin/sleep"), ["30"], control: c) { _ in }; XCTFail() }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testNormalRunStillSucceeds() async throws {
        try await runProcess(URL(fileURLWithPath: "/usr/bin/true"), [], control: ProcessControl()) { _ in }
    }
}
