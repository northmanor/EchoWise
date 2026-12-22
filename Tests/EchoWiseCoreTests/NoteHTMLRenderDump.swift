import XCTest
@testable import EchoWiseCore

/// ECHOWISE_DUMP_MD=<md file> ECHOWISE_DUMP_OUT=<html file> writes the light-theme document for a visual check.
final class NoteHTMLRenderDump: XCTestCase {
    func testDump() throws {
        let env = ProcessInfo.processInfo.environment
        guard let i = env["ECHOWISE_DUMP_MD"], let o = env["ECHOWISE_DUMP_OUT"] else { throw XCTSkip("dump only") }
        let md = try String(contentsOfFile: i, encoding: .utf8)
        try NoteHTML.document(md, theme: env["ECHOWISE_DUMP_DARK"] == "1" ? .dark : .light).write(toFile: o, atomically: true, encoding: .utf8)
    }
}
