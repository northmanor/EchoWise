import XCTest
@testable import EchoWiseCore

final class VoiceMemosTests: XCTestCase {
    /// A fake Voice Memos library: two local recordings (one titled in the DB), one iCloud-only entry.
    func makeLibrary() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in ["20261016 155354.m4a", "20261015 102922.m4a"] { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data()) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("20261016 155354-track0.waveform").path, contents: Data())
        let sql = """
        CREATE TABLE ZCLOUDRECORDING (Z_PK INTEGER PRIMARY KEY, ZDATE TIMESTAMP, ZDURATION FLOAT, ZCUSTOMLABEL VARCHAR, ZENCRYPTEDTITLE VARCHAR, ZPATH VARCHAR);
        INSERT INTO ZCLOUDRECORDING VALUES (1, 813830034.6, 296.7, NULL, '10-16 AI 3D小王子', '20261016 155354.m4a');
        INSERT INTO ZCLOUDRECORDING VALUES (2, 813900000.0, 60, '', '只在云端', '20261017 090000.m4a');
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [dir.appendingPathComponent("CloudRecordings.db").path, sql]
        try p.run(); p.waitUntilExit()
        return dir
    }

    func testListsTitlesDurationsAndCloudOnly() throws {
        let dir = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ms = try VoiceMemos.list(in: dir)
        XCTAssertEqual(ms.count, 3)                                       // waveform sidecar ignored
        XCTAssertEqual(ms.first?.title, "只在云端")                        // newest first
        XCTAssertFalse(ms.first!.isLocal)
        let titled = ms.first { $0.fileName == "20261016 155354.m4a" }!
        XCTAssertEqual(titled.title, "10-16 AI 3D小王子")
        XCTAssertEqual(titled.duration, 296.7, accuracy: 0.01)
        XCTAssertTrue(titled.isLocal)
        let untitled = ms.first { $0.fileName == "20261015 102922.m4a" }!   // not in DB -> date from file name
        XCTAssertEqual(untitled.title, "录音 2026-10-15 10:29")
    }

    func testMissingLibraryIsNotFound() {
        XCTAssertThrowsError(try VoiceMemos.list(in: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))) {
            XCTAssertEqual($0 as? VoiceMemos.AccessError, .notFound)
        }
    }

    /// Read-only check against this Mac's real library, when the test runner is allowed to read it.
    func testRealLibraryIfReadable() throws {
        guard let ms = try? VoiceMemos.list(), !ms.isEmpty else { throw XCTSkip("Voice Memos not readable here") }
        XCTAssertTrue(ms.contains { !$0.title.hasPrefix("录音 ") }, "expected at least one real title from CloudRecordings.db")
    }
}
