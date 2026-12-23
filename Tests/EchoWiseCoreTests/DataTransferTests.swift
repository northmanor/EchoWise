import XCTest
@testable import EchoWiseCore

final class DataTransferTests: XCTestCase {
    private var tmp: [URL] = []
    override func tearDown() { for u in tmp { try? FileManager.default.removeItem(at: u) } }
    private func dir(_ n: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-dt-\(n)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); tmp.append(u); return u
    }
    private func suite() -> UserDefaults {
        let n = "echowise-dt-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: n)!; d.removePersistentDomain(forName: n); return d
    }
    private func write(_ s: String, _ u: URL) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
    }

    /// One meeting with app-private files + audio, published notes + an audio file in the project folder.
    private func fixture(root: URL, project: URL) throws -> Meeting {
        var m = Meeting.new(title: "季度复盘", date: Date(timeIntervalSince1970: 1_792_137_600))
        m.bindProject(project)
        m.hasSystemAudio = true
        let f = root.appendingPathComponent("meetings/\(m.id)", isDirectory: true)
        try write("raw", f.appendingPathComponent("raw.txt"))
        try write("{}", f.appendingPathComponent("qa.json"))
        try write("v1", f.appendingPathComponent("versions/会议纪要完整版/1.md"))
        try write("AUDIO", f.appendingPathComponent("audio.m4a"))
        try write("AUDIO", f.appendingPathComponent("audio-mic.m4a"))
        let out = m.outputDir!
        try write("# 纪要", out.appendingPathComponent("会议纪要精要.md"))
        try write("AUDIO", out.appendingPathComponent("录音.wav"))
        m.outputs["会议纪要精要"] = out.appendingPathComponent("会议纪要精要.md").path
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try e.encode(m).write(to: f.appendingPathComponent("meeting.json"))
        return m
    }

    func testExportLeavesOutAudioAndKeysAndKeepsStructure() throws {
        let root = try dir("root"), project = try dir("proj"), out = try dir("out")
        let m = try fixture(root: root, project: project)
        var g = Glossary(); g.terms.append(TermEntry(canonical: "Astra", variants: ["阿斯特拉"], decision: .replace, pack: Glossary.defaultPack))
        try g.exportJSON().write(to: root.appendingPathComponent("glossary.json"))
        let d = suite()
        d.set("rk", forKey: "selfName"); d.set(true, forKey: "autoMode")
        d.set(try JSONEncoder().encode(AutoRecordConfig()), forKey: "autoConfig")
        d.set(try JSONEncoder().encode([CustomProvider(id: "custom-a", name: "网关", baseURL: "https://gw/v1", model: "m1")]), forKey: "customProviders")
        d.set("secret", forKey: "apiKey")   // never a listed key
        let seen = Box()
        let r = try DataTransfer.export(to: out, sections: Set(DataTransfer.Section.allCases), meetings: [m],
                                        projectEntries: [ProjectEntry(path: project.path, name: "复盘项目")],
                                        defaults: d, root: root) { f, _ in seen.add(f) }
        let b = try XCTUnwrap(r.folder)
        let fm = FileManager.default
        XCTAssertEqual(r.meetings, 1); XCTAssertEqual(r.projects, 1); XCTAssertEqual(r.glossaryTerms, 1)
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("meetings/\(m.id)/raw.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("meetings/\(m.id)/versions/会议纪要完整版/1.md").path))
        XCTAssertFalse(fm.fileExists(atPath: b.appendingPathComponent("meetings/\(m.id)/audio.m4a").path))
        XCTAssertFalse(fm.fileExists(atPath: b.appendingPathComponent("meetings/\(m.id)/audio-mic.m4a").path))
        let pub = b.appendingPathComponent("projects/01-复盘项目/00会议纪要/\(m.outputFolderName!)")
        XCTAssertTrue(fm.fileExists(atPath: pub.appendingPathComponent("会议纪要精要.md").path))
        XCTAssertFalse(fm.fileExists(atPath: pub.appendingPathComponent("录音.wav").path))
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("glossary/glossary.json").path))
        let all = try String(contentsOf: b.appendingPathComponent("settings/providers.json"), encoding: .utf8)
            + String(contentsOf: b.appendingPathComponent("settings/noteDefaults.json"), encoding: .utf8)
            + String(contentsOf: b.appendingPathComponent("settings/recording.json"), encoding: .utf8)
        XCTAssertTrue(all.contains("https://gw/v1")); XCTAssertTrue(all.contains("rk"))
        XCTAssertFalse(all.contains("secret"))
        let manifest = try DataTransfer.readManifest(b)
        XCTAssertEqual(manifest.projects.first?.name, "复盘项目")
        XCTAssertEqual(manifest.projects.first?.meetingIDs, [m.id])
        XCTAssertEqual(seen.all.last, 1)
        XCTAssertEqual(seen.all, seen.all.sorted())
    }

    func testRoundTripIntoAFreshInstall() throws {
        let root = try dir("root"), project = try dir("proj"), out = try dir("out")
        let m = try fixture(root: root, project: project)
        var g = Glossary(); g.terms.append(TermEntry(canonical: "Astra", decision: .keep, pack: Glossary.defaultPack))
        try g.exportJSON().write(to: root.appendingPathComponent("glossary.json"))
        try TagStore.save([MeetingTag(id: "t1", name: "重要", color: "#1f6feb")], to: root.appendingPathComponent("tags.json"))
        let d = suite()
        d.set("rk", forKey: "selfName")
        var cfg = AutoRecordConfig(); cfg.maxMinutes = 90
        d.set(try JSONEncoder().encode(cfg), forKey: "autoConfig")
        d.set(Data(#"{"presetID":"custom-a","baseURL":"https://gw/v1","model":"m1"}"#.utf8), forKey: "provider")
        d.set(try JSONEncoder().encode([CustomProvider(id: "custom-a", name: "网关", baseURL: "https://gw/v1", model: "m1")]), forKey: "customProviders")
        let r = try DataTransfer.export(to: out, sections: Set(DataTransfer.Section.allCases), meetings: [m],
                                        projectEntries: [ProjectEntry(path: project.path, name: "复盘项目")], defaults: d, root: root)

        // Reinstall: empty app folder, no project files, empty settings.
        try FileManager.default.removeItem(at: project)
        let root2 = try dir("root2"), d2 = suite()
        d2.set(try JSONEncoder().encode([CustomProvider(id: "custom-b", name: "本地", baseURL: "http://127.0.0.1/v1")]), forKey: "customProviders")
        let fractions = Box()
        let res = try DataTransfer.importBackup(from: r.folder!, sections: Set(DataTransfer.Section.allCases),
                                                defaults: d2, root: root2) { f, _ in fractions.add(f) }
        XCTAssertEqual(res.report.meetings, 1)
        XCTAssertTrue(res.report.failures.isEmpty, "\(res.report.failures)")
        XCTAssertEqual(res.projectEntries.map(\.name), ["复盘项目"])
        let back = try XCTUnwrap(JSONDecoder.iso.decode(Meeting.self, from: Data(contentsOf: root2.appendingPathComponent("meetings/\(m.id)/meeting.json"))))
        XCTAssertEqual(back.audioCleared, true); XCTAssertNil(back.hasSystemAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root2.appendingPathComponent("meetings/\(m.id)/qa.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: m.outputDir!.appendingPathComponent("会议纪要精要.md").path))
        XCTAssertEqual(Glossary.importJSONOrEmpty(root2.appendingPathComponent("glossary.json")).terms.map(\.canonical), ["Astra"])
        XCTAssertEqual(TagStore.load(from: root2.appendingPathComponent("tags.json")).map(\.name), ["重要"])
        XCTAssertEqual(d2.string(forKey: "selfName"), "rk")
        XCTAssertEqual(try JSONDecoder().decode(AutoRecordConfig.self, from: d2.data(forKey: "autoConfig")!).maxMinutes, 90)
        let ps = try JSONDecoder().decode([CustomProvider].self, from: d2.data(forKey: "customProviders")!)
        XCTAssertEqual(Set(ps.map(\.id)), ["custom-a", "custom-b"])   // merged, not replaced
        XCTAssertEqual(fractions.all.last, 1)
        let prov = try JSONSerialization.jsonObject(with: XCTUnwrap(d2.data(forKey: "provider"))) as? [String: String]
        XCTAssertEqual(prov?["model"], "m1")

        // Importing again changes nothing: the meeting is skipped, published files are not overwritten.
        let again = try DataTransfer.importBackup(from: r.folder!, sections: [.meetings, .glossary], defaults: d2, root: root2)
        XCTAssertEqual(again.report.meetings, 0); XCTAssertEqual(again.report.meetingsSkipped, 1)
        XCTAssertEqual(Glossary.importJSONOrEmpty(root2.appendingPathComponent("glossary.json")).terms.count, 1)
    }

    func testOnlyTickedSectionsAreImported() throws {
        let root = try dir("root"), project = try dir("proj"), out = try dir("out")
        let m = try fixture(root: root, project: project)
        let d = suite(); d.set("rk", forKey: "selfName"); d.set(true, forKey: "autoMode")
        let r = try DataTransfer.export(to: out, sections: Set(DataTransfer.Section.allCases), meetings: [m],
                                        projectEntries: [], defaults: d, root: root)
        let root2 = try dir("root2"), d2 = suite()
        _ = try DataTransfer.importBackup(from: r.folder!, sections: [.recording], defaults: d2, root: root2)
        XCTAssertTrue(d2.bool(forKey: "autoMode"))
        XCTAssertNil(d2.string(forKey: "selfName"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root2.appendingPathComponent("meetings/\(m.id)").path))
    }

    func testNotABackupAndHomeRemap() throws {
        XCTAssertThrowsError(try DataTransfer.readManifest(try dir("empty")))
        XCTAssertEqual(DataTransfer.targetPath("/Users/gone-user-xyz/Documents/P", oldHome: "/Users/gone-user-xyz", home: "/Users/me"),
                       "/Users/me/Documents/P")
        XCTAssertEqual(DataTransfer.targetPath("/Volumes/X/P", oldHome: "/Users/gone-user-xyz", home: "/Users/me"), "/Volumes/X/P")
    }

    func testSettingValuesSurviveJSON() throws {
        let data = try JSONEncoder().encode(AfterNotesDeletion(audio: true))
        let enc = DataTransfer.encodeValue(data)
        let json = try JSONSerialization.data(withJSONObject: ["k": enc])
        let back = DataTransfer.decodeValue((try JSONSerialization.jsonObject(with: json) as! [String: Any])["k"]!) as? Data
        XCTAssertEqual(try JSONDecoder().decode(AfterNotesDeletion.self, from: XCTUnwrap(back)), AfterNotesDeletion(audio: true))
        let bin = Data([0xff, 0x00, 0x13])
        XCTAssertEqual(DataTransfer.decodeValue(DataTransfer.encodeValue(bin)) as? Data, bin)
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var v: [Double] = []
    func add(_ x: Double) { lock.lock(); v.append(x); lock.unlock() }
    var all: [Double] { lock.lock(); defer { lock.unlock() }; return v }
}

private extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

private extension Glossary {
    static func importJSONOrEmpty(_ u: URL) -> Glossary { (try? Data(contentsOf: u)).flatMap { try? Glossary.importJSON($0) } ?? Glossary() }
}
