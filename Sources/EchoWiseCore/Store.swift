import Foundation
import Security

public enum AppPaths {
    /// ~/Library/Application Support/EchoWise  (inside the sandbox container in the App Store build)
    /// Data from the app's former name (iNotes) is moved here once, on first launch.
    public static var root: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = base.appendingPathComponent("EchoWise", isDirectory: true)
        let legacy = base.appendingPathComponent("iNotes", isDirectory: true)
        if !fm.fileExists(atPath: u.path), fm.fileExists(atPath: legacy.path) { try? fm.moveItem(at: legacy, to: u) }
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    public static var meetings: URL { dir("meetings") }
    /// Default project for 一键录音 when no folder was picked: ~/Documents/EchoWise/主页.
    /// An existing ~/Documents/iNotes/主页 keeps being used, since meetings point at it by path.
    public static var homeProject: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let legacy = docs.appendingPathComponent("iNotes", isDirectory: true).appendingPathComponent("主页", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        let u = docs.appendingPathComponent("EchoWise", isDirectory: true).appendingPathComponent("主页", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    public static var models: URL { dir("models") }
    public static var glossary: URL { root.appendingPathComponent("glossary.json") }
    public static var decisions: URL { root.appendingPathComponent("decision_log.jsonl") }
    static func dir(_ name: String) -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

public enum PipelineStep: String, CaseIterable, Codable, Sendable {
    case transcribe, correct, notes
    public var title: String {
        switch self { case .transcribe: return String(localized: "转录"); case .correct: return String(localized: "纠错"); case .notes: return String(localized: "生成纪要") }
    }
}

public enum StepState: Sendable { case notDone, done, stale }

public enum MeetingStatus: String, Codable, Sendable {
    case recording, paused, recorded, transcribing, transcribed, reviewing, corrected, done, failed

    /// User-facing lifecycle label: 录音中 / 录音暂停 / 待转录 / 待纠错 / 待总结 / 已总结.
    public var label: String {
        switch self {
        case .recording: return String(localized: "录音中")
        case .paused: return String(localized: "录音暂停")
        case .recorded, .transcribing: return String(localized: "待转录")
        case .transcribed, .reviewing: return String(localized: "待纠错")
        case .corrected: return String(localized: "待总结")
        case .done: return String(localized: "已总结")
        case .failed: return String(localized: "失败")
        }
    }
}

public struct Meeting: Codable, Identifiable, Hashable, Sendable {
    public var id: String                 // yyyyMMdd-HHmmss
    public var title: String
    public var date: Date
    public var audioFile: String          // file name inside the meeting folder
    public var duration: Double
    public var status: MeetingStatus
    public var context: String = ""
    public var model: String = ""
    public var outputs: [String: String] = [:]  // NoteKind.rawValue -> exported file path
    public var error: String?
    /// The error came from the model service (unreachable / model unavailable / HTTP error), so it is
    /// cleared automatically once the service answers again.
    public var serviceError: Bool?
    /// Project folder chosen when the meeting was created. Fixed for the meeting's lifetime:
    /// every user-facing file (transcripts, corrected text, notes) is written under it.
    public var projectPath: String?
    /// Sub-folder name under `<project>/00会议纪要/`, fixed at creation so later title edits don't move files.
    public var outputFolderName: String?
    /// Run 转录 → 纠错 → 生成纪要 automatically when the recording ends (chosen when it starts).
    public var autoRun: Bool?
    /// When each step last completed successfully (key = PipelineStep.rawValue).
    public var stepTimes: [String: Date]?
    /// Archived = hidden from the main list; no file is touched. Can be restored from 已归档.
    public var archived: Bool?
    /// Voice Memos file name this meeting was imported from (marks it "已导入" in the picker).
    public var voiceMemo: String?
    /// Language the notes were written in (the transcript's dominant language); the other one is a translation.
    public var noteLanguage: NoteLanguage?
    /// Spoken language you confirmed before this meeting was last transcribed (whisper's `-l`). Preselected the next
    /// time it is transcribed again, and the language of its prompts and notes. nil = transcribed before 0.03.
    public var transcriptLanguage: NoteLanguage?
    /// 一键录音: after the recording only transcribe (works offline); 纠错 / 纪要 are left for later.
    public var transcribeOnly: Bool?
    /// Started by 自动模式 from a calendar meeting (only records; the three steps are run by hand).
    public var autoRecorded: Bool?
    /// What runs after an automatic recording ends (AutoFollowUp raw value), chosen when it started.
    public var autoFollowUp: String?
    /// English brand of the model service this meeting last used (DeepSeek, OpenAI, Ollama, a custom service…).
    public var llmVendor: String?
    /// The computer's sound (the other side of a Teams call) was recorded next to the microphone.
    /// Mixed into `audioFile` when the recording ends; the separate tracks are kept as audio-mic / audio-system.
    public var hasSystemAudio: Bool?
    /// How many parts were recorded (you left a Teams meeting and rejoined it). nil = one part.
    /// Parts 2…n are joined onto `audioFile` when each ends, so the meeting always has one recording.
    public var parts: Int?
    /// Invitees of the Teams meeting this recording was started for (display names, from the calendar invite).
    /// Used as the authoritative spelling of people's names in transcription, correction and notes.
    public var attendees: [String]?
    /// The meeting's 标签 (one, picked from 设置 → 纪要默认 → 标签列表; formerly 参会部门), for filtering meetings.
    public var department: String?
    /// Tag ids (see `MeetingTag`), in the order they were added.
    public var tags: [String]?
    /// Pinned to 「Pinned Meetings」 at the top of the list, at this time (nil = not pinned).
    public var pinnedAt: Date?
    /// 设置 → 清除历史 removed the recording: the meeting can no longer be transcribed again.
    public var audioCleared: Bool?
    /// 设置 → 清除历史 removed 原始稿 / 纠错稿 too (纪要 kept).
    public var transcriptsCleared: Bool?
    /// 自动纠错 left this many low-confidence terms for a person to confirm (review.json). nil / 0 = none.
    public var pendingReview: Int?
    public var systemAudioURL: URL { folder.appendingPathComponent("audio-system.m4a") }
    public var micAudioURL: URL { folder.appendingPathComponent("audio-mic.m4a") }
    /// Computer sound recorded but not yet mixed in (e.g. EchoWise quit right after the recording).
    public var needsMix: Bool {
        hasSystemAudio == true && FileManager.default.fileExists(atPath: systemAudioURL.path)
            && !FileManager.default.fileExists(atPath: micAudioURL.path)
    }
    public var isArchived: Bool { archived == true }

    /// 会议编号 (`numberPrefix` + id; meetings numbered before 0.04 keep their "IN-"). Given the moment a meeting is created (recording start / import); meetings recorded
    /// before 0.2.15 get one on request (右键「生成会议编号」). The same digits name the app-private folder
    /// `meetings/<id>/`, so an assistant (or a search) can locate it.
    public var meetingNumber: String?
    public var number: String? { meetingNumber }
    /// Prefix of new 会议编号. Numbers given before 0.04 start with "IN-" (iNotes) and are never changed.
    public static let numberPrefix = "EW-"
    public mutating func assignNumber() { if meetingNumber == nil { meetingNumber = Self.numberPrefix + id } }
    /// Accepts "EW-20261116-093000", "IN-20261116-093000", "20261116-093000" or the number pasted with surrounding text.
    public static func id(fromNumber s: String) -> String? {
        guard let r = s.range(of: #"\d{8}-\d{6}(-c\d*|-\d+)*"#, options: .regularExpression) else { return nil }
        return String(s[r])
    }

    public mutating func markDone(_ step: PipelineStep, at date: Date = Date()) {
        var t = stepTimes ?? [:]
        t[step.rawValue] = date
        stepTimes = t
    }

    /// done / stale (an earlier step was re-run after it) / not done.
    public func state(of step: PipelineStep) -> StepState {
        guard let mine = completion(of: step) else { return .notDone }
        for earlier in PipelineStep.allCases.prefix(while: { $0 != step }) {
            if let e = completion(of: earlier), e > mine.addingTimeInterval(1) { return .stale }
        }
        return .done
    }

    /// Recorded time, or (for meetings created before step tracking) the artefact's modification date.
    func completion(of step: PipelineStep) -> Date? {
        if let d = stepTimes?[step.rawValue] { return d }
        let url: URL? = switch step {
        case .transcribe: rawTextURL
        case .correct: correctedURL
        case .notes: outputs.values.first.map { URL(fileURLWithPath: $0) }
        }
        guard let u = url, let a = try? FileManager.default.attributesOfItem(atPath: u.path) else { return nil }
        return a[.modificationDate] as? Date
    }

    /// App-private working folder: audio + internal artefacts (raw.json, working.txt, suspects.json …).
    public var folder: URL { AppPaths.meetings.appendingPathComponent(id, isDirectory: true) }
    public var audioURL: URL { folder.appendingPathComponent(audioFile) }
    public var rawTextURL: URL { folder.appendingPathComponent("raw.txt") }       // never modified
    public var srtURL: URL { folder.appendingPathComponent("raw.srt") }
    public var workingURL: URL { folder.appendingPathComponent("working.txt") }   // glossary applied
    public var correctedURL: URL { folder.appendingPathComponent("corrected.txt") }
    public var suspectsURL: URL { folder.appendingPathComponent("suspects.json") }
    /// After 自动纠错: what was applied and which low-confidence terms still wait for a person.
    public var reviewURL: URL { folder.appendingPathComponent("review.json") }
    public var hintsURL: URL { folder.appendingPathComponent("hints.json") }

    public static let projectNotesDir = "00会议纪要"

    /// `<project>/00会议纪要/<日期-主题>/` -- where everything the user cares about is published.
    public var outputDir: URL? {
        guard let p = projectPath, let n = outputFolderName else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
            .appendingPathComponent(Self.projectNotesDir, isDirectory: true)
            .appendingPathComponent(n, isDirectory: true)
    }

    /// Bind the meeting to a project once. Returns false if it already has one (the binding is immutable).
    @discardableResult
    public mutating func bindProject(_ project: URL) -> Bool {
        guard projectPath == nil else { return false }
        projectPath = project.standardizedFileURL.path
        let base = "\(dateString)-\(Self.safeName(title))"
        var name = base, n = 2
        let parent = URL(fileURLWithPath: projectPath!).appendingPathComponent(Self.projectNotesDir)
        while FileManager.default.fileExists(atPath: parent.appendingPathComponent(name).path) { name = "\(base)-\(n)"; n += 1 }
        outputFolderName = name
        return true
    }

    /// The same meeting re-homed under another project, for an explicit 复制到 / 移动到 (bindProject stays write-once).
    /// Copy gets a new id (its own app-private folder) and is un-archived; both get a free folder name under the
    /// destination's `00会议纪要/`, and exported-file paths in `outputs` are rewritten to the new location.
    public func relocated(to project: URL, copy: Bool) -> Meeting {
        let fm = FileManager.default
        var r = self
        r.projectPath = project.standardizedFileURL.path
        let base = outputFolderName ?? "\(dateString)-\(Self.safeName(title))"
        let parent = project.standardizedFileURL.appendingPathComponent(Self.projectNotesDir)
        var name = base, n = 2
        while fm.fileExists(atPath: parent.appendingPathComponent(name).path) { name = "\(base)-\(n)"; n += 1 }
        r.outputFolderName = name
        if copy {
            var nid = "\(id)-c", k = 2
            while fm.fileExists(atPath: AppPaths.meetings.appendingPathComponent(nid).path) { nid = "\(id)-c\(k)"; k += 1 }
            r.id = nid
            r.archived = nil
            r.pinnedAt = nil   // the copy is not pinned (the pin limit counts the original)
            if r.meetingNumber != nil { r.meetingNumber = Self.numberPrefix + nid }   // a copy is its own meeting
        }
        if let old = outputDir?.path, let new = r.outputDir?.path {
            r.outputs = outputs.mapValues { p in
                guard p == old || p.hasPrefix(old + "/") else { return p }
                return new + p.dropFirst(old.count)
            }
        }
        return r
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        let t = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "会议" : String(t.prefix(60))
    }

    /// Write a user-facing file into the project output folder.
    @discardableResult
    public func publish(_ text: String, as name: String) throws -> URL {
        guard let dir = outputDir else { throw PipelineError.missingConfig(String(localized: "该会议没有绑定项目文件夹")) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name)
        try text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    public var dateString: String { Self.dayFormatter.string(from: date) }
    /// Recording time to the minute, e.g. 2026-10-19 15:32.
    public var minuteString: String { Self.minuteFormatter.string(from: date) }
    static let minuteFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    static let dayFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    static let idFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f }()

    public static func new(title: String, date: Date = Date(), audioExt: String = "m4a") -> Meeting {
        var m = Meeting(id: idFormatter.string(from: date), title: title, date: date, audioFile: "audio.\(audioExt)",
                        duration: 0, status: .recorded)
        m.assignNumber()
        return m
    }
}

/// JSON-file persistence: one folder per meeting, plus a global glossary and decision log.
public final class MeetingStore: @unchecked Sendable {
    public init() {}
    private let enc: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }()
    private let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    public func list() -> [Meeting] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: AppPaths.meetings, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? dec.decode(Meeting.self, from: Data(contentsOf: $0.appendingPathComponent("meeting.json"))) }
            .sorted { $0.date > $1.date }
    }

    public func save(_ m: Meeting) throws {
        try FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true)
        try enc.encode(m).write(to: m.folder.appendingPathComponent("meeting.json"), options: .atomic)
    }

    public func delete(_ m: Meeting) throws { try FileManager.default.removeItem(at: m.folder) }

    /// Physical delete, recoverable: moves the app-private folder (audio + internal files) and the meeting's
    /// published folder `<project>/00会议纪要/<name>/` to the Trash. The project folder itself and any other
    /// files in it are never touched; an emptied `00会议纪要` is removed too. Returns what was trashed.
    @discardableResult
    public func trash(_ m: Meeting) throws -> [URL] {
        let fm = FileManager.default
        var trashed: [URL] = []
        if let out = m.outputDir, fm.fileExists(atPath: out.path) {
            try fm.trashItem(at: out, resultingItemURL: nil); trashed.append(out)
            let notes = out.deletingLastPathComponent()
            let left = (try? fm.contentsOfDirectory(atPath: notes.path))?.filter { $0 != ".DS_Store" } ?? []
            if left.isEmpty { try? fm.trashItem(at: notes, resultingItemURL: nil) }
        }
        if fm.fileExists(atPath: m.folder.path) { try fm.trashItem(at: m.folder, resultingItemURL: nil); trashed.append(m.folder) }
        return trashed
    }

    public enum RelocateError: LocalizedError {
        case noProject, sameProject, missingFolder
        public var errorDescription: String? {
            switch self {
            case .noProject: return String(localized: "这场会议还没有所属项目，不能复制或移动")
            case .sameProject: return String(localized: "目标就是这场会议当前所在的项目")
            case .missingFolder: return String(localized: "目标项目文件夹不存在（可能已被移动或删除）")
            }
        }
    }

    /// Copy or move the meeting's published folder `<project>/00会议纪要/<name>/` to the destination, same structure.
    /// Move leaves nothing behind (an emptied `00会议纪要` is removed too). No-op when nothing was published yet.
    public func relocatePublished(from old: Meeting, to new: Meeting, copy: Bool) throws {
        let fm = FileManager.default
        guard let src = old.outputDir, let dst = new.outputDir, fm.fileExists(atPath: src.path) else { return }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if copy { try fm.copyItem(at: src, to: dst); return }
        try fm.moveItem(at: src, to: dst)
        let notes = src.deletingLastPathComponent()
        let left = (try? fm.contentsOfDirectory(atPath: notes.path))?.filter { $0 != ".DS_Store" } ?? []
        if left.isEmpty { try? fm.removeItem(at: notes) }
    }

    /// 复制到 / 移动到 another project. Copy duplicates everything (audio + internal files in app data, and the
    /// published folder) as a new, independent meeting; move re-homes the published folder and keeps the meeting.
    /// On failure nothing half-done is left: copies are removed, a move is put back.
    public func relocate(_ m: Meeting, to project: URL, copy: Bool) throws -> Meeting {
        let fm = FileManager.default
        guard m.projectPath != nil else { throw RelocateError.noProject }
        guard m.projectPath != project.standardizedFileURL.path else { throw RelocateError.sameProject }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: project.path, isDirectory: &isDir), isDir.boolValue else { throw RelocateError.missingFolder }
        let r = m.relocated(to: project, copy: copy)
        if copy {
            try fm.copyItem(at: m.folder, to: r.folder)
            do { try relocatePublished(from: m, to: r, copy: true); try save(r) }
            catch {
                try? fm.removeItem(at: r.folder)
                if let d = r.outputDir { try? fm.removeItem(at: d) }   // the name was free before, so it is ours
                throw error
            }
        } else {
            try relocatePublished(from: m, to: r, copy: false)
            do { try save(r) }
            catch {
                if let s = m.outputDir, let d = r.outputDir, fm.fileExists(atPath: d.path) {
                    try? fm.createDirectory(at: s.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.moveItem(at: d, to: s)
                }
                throw error
            }
        }
        return r
    }

    /// Import an existing audio file (e.g. exported from Voice Memos) as a new meeting.
    public func importAudio(_ src: URL, title: String, project: URL) throws -> Meeting {
        let attrs = try? FileManager.default.attributesOfItem(atPath: src.path)
        let date = Self.voiceMemoDate(src.lastPathComponent) ?? (attrs?[.creationDate] as? Date) ?? Date()
        var m = Meeting.new(title: title, date: date, audioExt: src.pathExtension.isEmpty ? "m4a" : src.pathExtension)
        while FileManager.default.fileExists(atPath: m.folder.path) { m.id += "-1" }
        m.meetingNumber = Meeting.numberPrefix + m.id
        m.bindProject(project)
        try FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: src, to: m.audioURL)
        m.duration = AudioConverter.duration(of: m.audioURL)
        try save(m)
        return m
    }

    /// Import a Voice Memos recording with its own title and recording time.
    public func importVoiceMemo(_ memo: VoiceMemos.Memo, project: URL) throws -> Meeting {
        var m = try importAudio(memo.url, title: memo.title, project: project)
        m.date = memo.date
        m.voiceMemo = memo.fileName
        if m.duration <= 0 { m.duration = memo.duration }
        try save(m)
        return m
    }

    /// Voice Memos files are named "YYYYMMDD HHMMSS.m4a".
    static func voiceMemoDate(_ name: String) -> Date? {
        guard let r = name.range(of: #"^\d{8} \d{6}"#, options: .regularExpression) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd HHmmss"
        return f.date(from: String(name[r]))
    }

    // MARK: glossary + decision history
    public func loadGlossary() -> Glossary {
        (try? dec.decode(Glossary.self, from: Data(contentsOf: AppPaths.glossary))) ?? Glossary()
    }

    public func saveGlossary(_ g: Glossary) throws { try enc.encode(g).write(to: AppPaths.glossary, options: .atomic) }

    public func appendDecisions(_ rs: [DecisionRecord]) throws {
        let line = JSONEncoder(); line.dateEncodingStrategy = .iso8601
        var data = Data()
        for r in rs { data.append(try line.encode(r)); data.append(0x0A) }
        if let h = try? FileHandle(forWritingTo: AppPaths.decisions) {
            defer { try? h.close() }
            try h.seekToEnd(); try h.write(contentsOf: data)
        } else { try data.write(to: AppPaths.decisions) }
    }

    public func decisions(meetingID: String? = nil) -> [DecisionRecord] {
        guard let s = try? String(contentsOf: AppPaths.decisions, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { try? dec.decode(DecisionRecord.self, from: Data($0.utf8)) }
            .filter { meetingID == nil || $0.meetingID == meetingID }
            .sorted { $0.time > $1.time }
    }

    public func saveJSON<T: Encodable>(_ v: T, to url: URL) throws { try enc.encode(v).write(to: url, options: .atomic) }
    public func loadJSON<T: Decodable>(_ t: T.Type, from url: URL) -> T? { try? dec.decode(t, from: Data(contentsOf: url)) }
}

/// API keys live in the Keychain, never in files or the repo.
public enum Keychain {
    static let service = "app.echowise.provider"
    static let legacyService = "app.inotes.provider"   // the app's former name; read once and moved over

    public static func set(_ value: String, for account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    /// The Key for `account`. The former app's item (`app.inotes.provider`) is consulted only when EchoWise has no
    /// item of its own at all (not when reading ours failed or was denied), and only ONCE per account ever: an
    /// unsigned app gets a login-password prompt for each such read, and retrying it on every launch / every
    /// denied prompt is what made the 「app.inotes.provider」 dialog come back again and again.
    public static func get(_ account: String) -> String {
        let (v, status) = read(account, service: service)
        if status == errSecSuccess { return v }
        guard status == errSecItemNotFound else { return "" }
        let flag = "legacyKeyTried." + account
        guard !UserDefaults.standard.bool(forKey: flag) else { return "" }
        UserDefaults.standard.set(true, forKey: flag)
        let (old, oldStatus) = read(account, service: legacyService)
        if oldStatus == errSecSuccess, !old.isEmpty { set(old, for: account) }
        return oldStatus == errSecSuccess ? old : ""
    }

    static func read(_ account: String, service: String) -> (String, OSStatus) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let d = out as? Data else { return ("", status) }
        return (String(decoding: d, as: UTF8.self), status)
    }
}
