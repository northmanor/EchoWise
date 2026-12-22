import XCTest
@testable import EchoWiseCore

final class SuspectParseTests: XCTestCase {
    func testTolerantShapes() throws {
        // no reason, string suggestions, wrapped object, number confidence
        let a = try JSONExtract.suspects(from: #"```json\n{"items":[{"term":"Dominquadis","suggestions":[{"text":"Domain Quality"}]},{"term":"D&D","suggestions":["T&D"],"confidence":1}]}\n```"#)
        XCTAssertEqual(a.map(\.term), ["Dominquadis", "D&D"])
        XCTAssertEqual(a[0].suggestions.first?.text, "Domain Quality")
        XCTAssertEqual(a[1].suggestions.first?.text, "T&D")
        let b = try JSONExtract.suspects(from: #"[{"term":"x","kind":"人名","context":"c","suggestions":[{"text":"y","reason":"r"}],"confidence":"HIGH"}, {"kind":"no term"}]"#)
        XCTAssertEqual(b.count, 1); XCTAssertEqual(b[0].confidence, "high"); XCTAssertEqual(b[0].suggestions[0].reason, "r")
        XCTAssertEqual(try JSONExtract.suspects(from: "[]").count, 0)
        XCTAssertThrowsError(try JSONExtract.suspects(from: "no json here"))
        // truncated by the output limit: the complete items survive
        let c = try JSONExtract.suspects(from: #"[{"term":"Dominquadis Cloud 2.0","kind":"系统/产品","suggestions":[{"text":"Domain Quality Score 2.0","reason":"会议名 {x}"}]},{"term":"D&D","suggestions":[{"text":"T&D","r"#)
        XCTAssertEqual(c.map(\.term), ["Dominquadis Cloud 2.0"])
    }
}
