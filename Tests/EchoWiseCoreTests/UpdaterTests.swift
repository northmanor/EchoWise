import XCTest
@testable import EchoWiseCore

final class UpdaterTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertTrue(Updater.Version("0.1.9")! < Updater.Version("0.1.10")!, "numeric, not alphabetical")
        XCTAssertTrue(Updater.Version("0.2.4")! < Updater.Version("0.2.5")!)
        XCTAssertFalse(Updater.Version("0.2.5")! < Updater.Version("v0.2.5")!)
        XCTAssertNil(Updater.Version("abc"))
    }

    func testFindsNewestPackage() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        for n in ["EchoWise-0.1.9.dmg", "EchoWise-0.1.10.dmg", "EchoWise-0.2.4.dmg", "EchoWise.app", "other-9.9.9.dmg"] {
            FileManager.default.createFile(atPath: d.appendingPathComponent(n).path, contents: Data())
        }
        XCTAssertEqual(Updater.latest(in: d)?.version.description, "0.2.4")
        XCTAssertEqual(Updater.check(current: "0.2.3", folder: d)?.version.description, "0.2.4")
        XCTAssertNil(Updater.check(current: "0.2.4", folder: d), "same version: nothing to offer")
    }

    func testTeamsTextDetection() {
        XCTAssertTrue(AutoRecordRules.isTeamsText("Room 2F; Microsoft Teams Meeting"))
        XCTAssertTrue(AutoRecordRules.isTeamsText("Microsoft Teams 会议"))
    }
}

final class StuckTranscriptTests: XCTestCase {
    /// 2026-11-11 「Design Review」: after 1 minute whisper repeated a fake subtitle credit for 28 minutes.
    func testDetectsStuckTranscript() {
        var cues = ["1\n00:00:00,000 --> 00:00:29,980\n你们这边人到齐了不？我们今天讲点位交货",
                    "2\n00:00:30,000 --> 00:00:56,000\n或者你要不要分享屏幕？没事，我分享。"]
        for i in 3...58 { cues.append("\(i)\n00:\(i / 2):00,000 --> 00:\(i / 2):29,980\n中文字幕志愿者 李宗盛") }
        let srt = cues.joined(separator: "\n\n")
        XCTAssertGreaterThan(RepetitionGuard.stuckShare(srt: srt), 0.9)
        let ok = ["1\n00:00:00,000 --> 00:00:29,980\n第一段讨论", "2\n00:00:30,000 --> 00:00:59,000\n第二段讨论",
                  "3\n00:01:00,000 --> 00:01:29,000\n第三段讨论", "4\n00:01:30,000 --> 00:01:59,000\n第四段讨论"].joined(separator: "\n\n")
        XCTAssertEqual(RepetitionGuard.stuckShare(srt: ok), 0)
        XCTAssertTrue(RepetitionGuard.cleanAll("中文字幕志愿者 李宗盛").text.contains(RepetitionGuard.marker))
    }
}

final class UsageDecodeTests: XCTestCase {
    func testUsageDecodes() throws {
        let body = #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":3,"completion_tokens":5}}"#
        let r = try JSONDecoder().decode(OpenAICompatibleProvider.Response.self, from: Data(body.utf8))
        XCTAssertEqual(r.usage?.completion_tokens, 5)
    }
}

final class JoinSpeedTests: XCTestCase {
    func testJoinSettings() throws {
        let d = AutoRecordConfig()
        XCTAssertEqual(d.joinInterval, 3); XCTAssertEqual(d.joinChecksNeeded, 2)
        var c = d; c.joinCheckSeconds = 1; c.joinConfirmChecks = 1
        XCTAssertEqual(c.joinInterval, 1); XCTAssertEqual(c.joinChecksNeeded, 1)
        c.joinCheckSeconds = 60   // never slower than the normal check interval
        XCTAssertEqual(c.joinInterval, c.interval)
        let old = #"{"maxMinutes":60,"checkIntervalSeconds":15}"#   // saved before these settings existed
        let back = try JSONDecoder().decode(AutoRecordConfig.self, from: Data(old.utf8))
        XCTAssertEqual(back.joinCheckSeconds, 3); XCTAssertEqual(back.joinConfirmChecks, 2)
    }
}

final class RemoteReleaseTests: XCTestCase {
    func testParsesGitHubRelease() throws {
        let json = #"""
        {"tag_name":"v0.2.0","html_url":"https://github.com/northmanor/EchoWise/releases/tag/v0.2.0","draft":false,"prerelease":false,
         "body":"- 新功能\n- 修复","assets":[
           {"name":"notes.txt","browser_download_url":"https://example.com/notes.txt","size":10},
           {"name":"EchoWise-0.2.0.dmg","browser_download_url":"https://example.com/EchoWise-0.2.0.dmg","size":13916168,
            "digest":"sha256:29260548E3A9D67E187E12EF0256E1863CD942DCB23BA5052D8BCDFBB8A27509"}]}
        """#
        let r = try XCTUnwrap(Updater.parseRelease(Data(json.utf8)))
        XCTAssertEqual(r.version.description, "0.2.0")
        XCTAssertEqual(r.dmgName, "EchoWise-0.2.0.dmg")
        XCTAssertEqual(r.sha256, "29260548e3a9d67e187e12ef0256e1863cd942dcb23ba5052d8bcdfbb8a27509")
        XCTAssertTrue(Updater.isNewer(r, than: "0.01"))
        XCTAssertFalse(Updater.isNewer(r, than: "0.2.0"))
    }

    func testChecksumFromNotesAndSkipsDrafts() throws {
        let sha = String(repeating: "ab", count: 32)
        let notes = #"{"tag_name":"v0.01","html_url":"https://x/y","body":"SHA-256：`\#(sha)`","assets":[{"name":"EchoWise-0.01.dmg","browser_download_url":"https://x/EchoWise-0.01.dmg"}]}"#
        XCTAssertEqual(Updater.parseRelease(Data(notes.utf8))?.sha256, sha)
        let draft = #"{"tag_name":"v9.0","html_url":"https://x/y","draft":true,"assets":[{"name":"EchoWise-9.0.dmg","browser_download_url":"https://x/a"}]}"#
        XCTAssertNil(Updater.parseRelease(Data(draft.utf8)))
        let noDmg = #"{"tag_name":"v9.0","html_url":"https://x/y","assets":[]}"#
        XCTAssertNil(Updater.parseRelease(Data(noDmg.utf8)))
    }

    func testTwoPartVersion() {
        XCTAssertTrue(Updater.Version("0.01")! < Updater.Version("0.1.1")!)
        XCTAssertTrue(Updater.Version("0.01")! < Updater.Version("0.2.0")!)
        XCTAssertFalse(Updater.Version("0.01")! < Updater.Version("0.1")!, "0.01 and 0.1 are the same version")
    }
}
