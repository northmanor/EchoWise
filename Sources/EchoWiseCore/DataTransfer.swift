import Foundation

/// 设置 → 导出与导入: everything EchoWise keeps on this Mac, written to ONE parent folder so it can be brought back
/// after reinstalling (or on another Mac). Never included: API keys (Keychain), recordings (audio), 清除历史.
///
/// Layout of the parent folder:
/// ```
/// EchoWise 备份 2026-12-23 153000/
///   manifest.json                       what is inside (sections, projects, counts)
///   meetings/<会议编号>/…                 each meeting's app-private files (transcripts, qa.json, versions…), no audio
///   projects/<n>-<项目名>/00会议纪要/…     the meeting files published under each project folder, no audio
///   glossary/glossary.json, decision_log.jsonl
///   settings/<section>.json              UserDefaults values of that settings section
/// ```
public enum DataTransfer {
    public static let formatVersion = 1
    public static let manifestName = "manifest.json"

    public enum Section: String, Codable, CaseIterable, Identifiable, Sendable {
        case meetings, glossary, noteDefaults, userSettings, providers, recording
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .meetings: return String(localized: "会议数据（项目、会议内容文件、彩色标签，不含录音）")
            case .glossary: return String(localized: "纠错词库")
            case .noteDefaults: return String(localized: "纪要默认")
            case .userSettings: return String(localized: "用户设置（界面语言、会议语言、列表显示等）")
            case .providers: return String(localized: "大模型服务（名称、地址、当前模型，不含 Key）")
            case .recording: return String(localized: "录音与自动模式")
            }
        }
    }

    /// UserDefaults keys per settings section. Keys not listed (API keys, 清除历史, update bookkeeping,
    /// onboarding state, privacy consents) are never exported.
    public static let settingKeys: [Section: [String]] = [
        .noteDefaults: ["lastKinds", "lastFormat", "rememberNoteChoice", "selfName", "selfAliases",
                        "afterNotesDeleteAuto", "afterNotesDeleteManual", "listFontSize", "chatFontSize",
                        "showTranscriptTabs", "departments", "recentMeetingLimit", "recentMeetingDays", "pinLimit"],
        .userSettings: ["AppleLanguages", "meetingLanguage", "modelMirror", "autoCheckUpdates", "updateFolder",
                        "showSource", "collapsedProjects", "pinnedCollapsed", "pastExpanded", "autoRunDefault", "recentProjects"],
        .providers: ["provider", "customProviders", "providerModels", "providerBaseURLs"],
        .recording: ["captureSystemAudio", "autoMode", "autoNotify", "autoCorrect", "autoNotes", "reviewAfterAuto",
                     "learnFromEdits", "autoConfig", "calendarSelf"],
    ]

    /// Recordings are never copied (file extension, case-insensitive).
    public static let audioExtensions: Set<String> = ["m4a", "wav", "mp3", "aac", "caf", "aif", "aiff", "flac", "ogg",
                                                      "opus", "mp4", "mov", "m4v", "webm", "amr", "3gp", "wma"]
    public static func isAudio(_ u: URL) -> Bool { audioExtensions.contains(u.pathExtension.lowercased()) }

    public struct ProjectInfo: Codable, Hashable, Identifiable, Sendable {
        public var path: String
        public var name: String
        /// Folder name under `projects/` in the backup.
        public var folder: String
        public var meetingIDs: [String]
        /// Created with 新建项目 (registered in the sidebar even without meetings).
        public var registered: Bool
        public var created: Date?
        public var id: String { path }
    }

    public struct Manifest: Codable, Sendable {
        public var format: Int
        public var app: String
        public var created: Date
        /// Home folder of the exporting Mac, so project paths under it can follow a different user name.
        public var home: String
        public var sections: [Section]
        public var meetingCount: Int
        public var projects: [ProjectInfo]
        public var glossaryTerms: Int?
    }

    public struct Report: Sendable, Equatable {
        public var folder: URL?
        public var meetings = 0
        public var meetingsSkipped = 0
        public var projects = 0
        public var files = 0
        public var glossaryTerms = 0
        public var settings: [Section] = []
        public var failures: [String] = []
        public init() {}
    }

    public enum TransferError: LocalizedError {
        case notABackup, newerFormat(Int)
        public var errorDescription: String? {
            switch self {
            case .notABackup: return String(localized: "所选文件夹不是 EchoWise 导出的备份（找不到 manifest.json）。请选择导出时生成的那个父文件夹。")
            case .newerFormat(let v): return String(localized: "这个备份来自更新版本的 EchoWise（格式 \(v)），请先升级 EchoWise 再导入。")
            }
        }
    }

    /// (fraction 0...1, what is being done)
    public typealias Progress = @Sendable (Double, String) -> Void

    static let enc: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }()
    static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    public static func defaultFolderName(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        return String(localized: "EchoWise 备份") + " " + f.string(from: date)
    }

    // MARK: - export

    /// Write a backup into a new folder inside `parent`. `meetings` should not contain a meeting still recording.
    public static func export(to parent: URL, sections: Set<Section>, meetings: [Meeting], projectEntries: [ProjectEntry],
                              defaults: UserDefaults = .standard, root: URL = AppPaths.root, appVersion: String = "",
                              now: Date = Date(), progress: Progress = { _, _ in }) throws -> Report {
        let fm = FileManager.default
        var base = parent.appendingPathComponent(defaultFolderName(now), isDirectory: true), n = 2
        while fm.fileExists(atPath: base.path) { base = parent.appendingPathComponent(defaultFolderName(now) + "-\(n)", isDirectory: true); n += 1 }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        var report = Report(); report.folder = base
        progress(0, String(localized: "正在整理要导出的内容…"))

        // Plan: every file copy, so progress can be measured in bytes.
        struct Copy { let from: URL; let to: URL; let size: Int64 }
        var copies: [Copy] = []
        var projects: [ProjectInfo] = []
        let meetingsDir = root.appendingPathComponent("meetings", isDirectory: true)
        let included = sections.contains(.meetings) ? meetings : []
        if sections.contains(.meetings) {
            var paths: [String] = []
            for e in projectEntries where !paths.contains(e.path) { paths.append(e.path) }
            for m in included { if let p = m.projectPath, !paths.contains(p) { paths.append(p) } }
            for (i, p) in paths.enumerated() {
                let e = projectEntries.first { $0.path == p }
                let name = e?.name ?? (p as NSString).lastPathComponent
                projects.append(ProjectInfo(path: p, name: name, folder: String(format: "%02d-", i + 1) + Meeting.safeName(name),
                                            meetingIDs: included.filter { $0.projectPath == p }.map(\.id),
                                            registered: e != nil, created: e?.created))
            }
            for m in included {
                let src = meetingsDir.appendingPathComponent(m.id, isDirectory: true)
                let dst = base.appendingPathComponent("meetings/\(m.id)", isDirectory: true)
                for f in files(in: src) where f.lastPathComponent != "meeting.json" {
                    copies.append(Copy(from: f, to: dst.appendingPathComponent(relative(f, to: src)), size: size(f)))
                }
                if let p = m.projectPath, let name = m.outputFolderName, let info = projects.first(where: { $0.path == p }) {
                    let out = URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent(Meeting.projectNotesDir).appendingPathComponent(name)
                    let pdst = base.appendingPathComponent("projects/\(info.folder)/\(Meeting.projectNotesDir)/\(name)", isDirectory: true)
                    for f in files(in: out) { copies.append(Copy(from: f, to: pdst.appendingPathComponent(relative(f, to: out)), size: size(f))) }
                }
            }
        }
        let total = max(1, copies.reduce(Int64(0)) { $0 + $1.size } + Int64(included.count) * 2048 + 8192)
        var done: Int64 = 0
        var last = -1.0
        func tick(_ s: String) {
            let f = min(0.99, Double(done) / Double(total))
            if f - last >= 0.005 || last < 0 { last = f; progress(f, s) }
        }

        // Meetings: meeting.json is rewritten (the copy has no recording), then the other files.
        for m in included {
            var x = m
            x.audioCleared = true; x.hasSystemAudio = nil; x.parts = nil
            let dst = base.appendingPathComponent("meetings/\(m.id)", isDirectory: true)
            do {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                try enc.encode(x).write(to: dst.appendingPathComponent("meeting.json"), options: .atomic)
                report.meetings += 1
            } catch { report.failures.append("\(m.title)：\(error.localizedDescription)") }
            done += 2048
            tick(String(localized: "会议：\(m.title)"))
        }
        for c in copies {
            do {
                try fm.createDirectory(at: c.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: c.from, to: c.to)
                report.files += 1
            } catch { report.failures.append("\(c.from.lastPathComponent)：\(error.localizedDescription)") }
            done += c.size
            tick(String(localized: "文件：\(c.from.lastPathComponent)"))
        }
        report.projects = projects.count
        if sections.contains(.meetings) {
            let tags = root.appendingPathComponent("tags.json")
            if fm.fileExists(atPath: tags.path) {
                try fm.createDirectory(at: base.appendingPathComponent("meetings"), withIntermediateDirectories: true)
                try? fm.copyItem(at: tags, to: base.appendingPathComponent("meetings/tags.json"))
            }
        }

        var glossaryTerms: Int?
        if sections.contains(.glossary) {
            progress(min(0.99, Double(done) / Double(total)), String(localized: "纠错词库"))
            let g = base.appendingPathComponent("glossary", isDirectory: true)
            try fm.createDirectory(at: g, withIntermediateDirectories: true)
            let gl = root.appendingPathComponent("glossary.json"), dl = root.appendingPathComponent("decision_log.jsonl")
            if fm.fileExists(atPath: gl.path) {
                try fm.copyItem(at: gl, to: g.appendingPathComponent("glossary.json"))
                glossaryTerms = (try? dec.decode(Glossary.self, from: Data(contentsOf: gl)))?.terms.count ?? 0
            } else { glossaryTerms = 0 }
            if fm.fileExists(atPath: dl.path) { try fm.copyItem(at: dl, to: g.appendingPathComponent("decision_log.jsonl")) }
            report.glossaryTerms = glossaryTerms ?? 0
            report.settings.append(.glossary)
        }
        done += 4096

        let settings = base.appendingPathComponent("settings", isDirectory: true)
        for s in Section.allCases where sections.contains(s) {
            guard let keys = settingKeys[s] else { continue }
            progress(min(0.99, Double(done) / Double(total)), s.title)
            try fm.createDirectory(at: settings, withIntermediateDirectories: true)
            var dict: [String: Any] = [:]
            for k in keys { if let v = ownValue(k, defaults) { dict[k] = encodeValue(v) } }
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: settings.appendingPathComponent("\(s.rawValue).json"), options: .atomic)
            report.settings.append(s)
        }

        let manifest = Manifest(format: formatVersion, app: appVersion, created: now, home: NSHomeDirectory(),
                                sections: Section.allCases.filter { sections.contains($0) }, meetingCount: report.meetings,
                                projects: projects, glossaryTerms: glossaryTerms)
        try enc.encode(manifest).write(to: base.appendingPathComponent(manifestName), options: .atomic)
        progress(1, String(localized: "导出完成"))
        return report
    }

    // MARK: - import

    public static func readManifest(_ folder: URL) throws -> Manifest {
        let u = folder.appendingPathComponent(manifestName)
        guard let d = try? Data(contentsOf: u), let m = try? dec.decode(Manifest.self, from: d) else { throw TransferError.notABackup }
        guard m.format <= formatVersion else { throw TransferError.newerFormat(m.format) }
        return m
    }

    /// Where a project of the backup goes on this Mac: the same path, or -- when it was under another user's
    /// home folder that does not exist here -- the same place under this user's home.
    public static func targetPath(_ path: String, oldHome: String, home: String = NSHomeDirectory()) -> String {
        guard !oldHome.isEmpty, oldHome != home, path == oldHome || path.hasPrefix(oldHome + "/"),
              !FileManager.default.fileExists(atPath: oldHome) else { return path }
        return home + path.dropFirst(oldHome.count)
    }

    public struct ImportResult: Sendable {
        public var report = Report()
        /// Projects to show in the sidebar (created with 新建项目 on the old Mac), with their path on this Mac.
        public var projectEntries: [ProjectEntry] = []
        /// The interface language changed: it applies after EchoWise is reopened.
        public var languageChanged = false
    }

    /// Bring a backup back. Meetings already on this Mac (same 会议编号) are kept as they are and skipped;
    /// published files that already exist are not overwritten; 纠错词库 and 彩色标签 are merged; settings replace
    /// the current ones (custom model services are merged by id).
    public static func importBackup(from folder: URL, sections: Set<Section>, projects: Set<String>? = nil,
                                    defaults: UserDefaults = .standard, root: URL = AppPaths.root,
                                    home: String = NSHomeDirectory(), progress: Progress = { _, _ in }) throws -> ImportResult {
        let fm = FileManager.default
        let manifest = try readManifest(folder)
        let chosen = Set(manifest.sections).intersection(sections)
        var result = ImportResult()
        progress(0, String(localized: "正在读取备份…"))

        let meetingsDir = root.appendingPathComponent("meetings", isDirectory: true)
        struct Copy { let from: URL; let to: URL; let size: Int64 }
        var copies: [Copy] = []
        var newMeetings: [(Meeting, URL)] = []
        if chosen.contains(.meetings) {
            let pick = manifest.projects.filter { projects?.contains($0.path) ?? true }
            let wanted = Set(pick.flatMap(\.meetingIDs))
            let src = folder.appendingPathComponent("meetings", isDirectory: true)
            let ids = ((try? fm.contentsOfDirectory(atPath: src.path)) ?? []).filter {
                fm.fileExists(atPath: src.appendingPathComponent("\($0)/meeting.json").path)
            }.sorted()
            // Meetings without a project are imported with the meetings section, unless only some projects were picked.
            let projectless = projects == nil || projects?.contains("") == true
            let known = Set(manifest.projects.flatMap(\.meetingIDs))
            for id in ids where wanted.contains(id) || (!known.contains(id) && projectless) {
                let msrc = src.appendingPathComponent(id, isDirectory: true)
                guard var m = try? dec.decode(Meeting.self, from: Data(contentsOf: msrc.appendingPathComponent("meeting.json"))) else {
                    result.report.failures.append(String(localized: "会议 \(id)：meeting.json 无法读取")); continue
                }
                let mdst = meetingsDir.appendingPathComponent(id, isDirectory: true)
                if fm.fileExists(atPath: mdst.appendingPathComponent("meeting.json").path) { result.report.meetingsSkipped += 1; continue }
                let oldOut = m.outputDir?.path
                if let p = m.projectPath {
                    let np = targetPath(p, oldHome: manifest.home, home: home)
                    m.projectPath = np
                    if let old = oldOut, let new = m.outputDir?.path, old != new {
                        m.outputs = m.outputs.mapValues { $0 == old || $0.hasPrefix(old + "/") ? new + $0.dropFirst(old.count) : $0 }
                    }
                }
                m.audioCleared = true; m.hasSystemAudio = nil; m.parts = nil
                if [.recording, .paused, .transcribing].contains(m.status) { m.status = .recorded }
                for f in files(in: msrc) where f.lastPathComponent != "meeting.json" && !isAudio(f) {
                    copies.append(Copy(from: f, to: mdst.appendingPathComponent(relative(f, to: msrc)), size: size(f)))
                }
                if let info = manifest.projects.first(where: { $0.meetingIDs.contains(id) }), let name = m.outputFolderName, let out = m.outputDir {
                    let psrc = folder.appendingPathComponent("projects/\(info.folder)/\(Meeting.projectNotesDir)/\(name)", isDirectory: true)
                    for f in files(in: psrc) where !isAudio(f) {
                        let to = out.appendingPathComponent(relative(f, to: psrc))
                        if !fm.fileExists(atPath: to.path) { copies.append(Copy(from: f, to: to, size: size(f))) }
                    }
                }
                newMeetings.append((m, mdst))
            }
            for p in pick {
                let np = targetPath(p.path, oldHome: manifest.home, home: home)
                if p.registered { result.projectEntries.append(ProjectEntry(path: np, name: p.name, created: p.created ?? Date())) }
            }
            result.report.projects = pick.count
        }

        let total = max(1, copies.reduce(Int64(0)) { $0 + $1.size } + Int64(newMeetings.count) * 2048 + 8192)
        var done: Int64 = 0
        var last = -1.0
        func tick(_ s: String) {
            let f = min(0.99, Double(done) / Double(total))
            if f - last >= 0.005 || last < 0 { last = f; progress(f, s) }
        }
        for c in copies {
            do {
                try fm.createDirectory(at: c.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: c.to.path) { try fm.removeItem(at: c.to) }
                try fm.copyItem(at: c.from, to: c.to)
                result.report.files += 1
            } catch { result.report.failures.append("\(c.from.lastPathComponent)：\(error.localizedDescription)") }
            done += c.size
            tick(String(localized: "文件：\(c.from.lastPathComponent)"))
        }
        // meeting.json last: a meeting shows in the list only once its files are in place.
        for (m, dst) in newMeetings {
            do {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                try enc.encode(m).write(to: dst.appendingPathComponent("meeting.json"), options: .atomic)
                result.report.meetings += 1
            } catch { result.report.failures.append("\(m.title)：\(error.localizedDescription)") }
            done += 2048
            tick(String(localized: "会议：\(m.title)"))
        }
        if chosen.contains(.meetings) {
            let tags = folder.appendingPathComponent("meetings/tags.json")
            if let imported = try? JSONDecoder().decode([MeetingTag].self, from: Data(contentsOf: tags)) {
                let u = root.appendingPathComponent("tags.json")
                var all = TagStore.load(from: u)
                for t in imported where !all.contains(where: { $0.id == t.id }) { all.append(t) }
                do { try TagStore.save(all, to: u) } catch { result.report.failures.append(String(localized: "彩色标签：\(error.localizedDescription)")) }
            }
        }

        if chosen.contains(.glossary) {
            progress(min(0.99, Double(done) / Double(total)), String(localized: "纠错词库"))
            let gsrc = folder.appendingPathComponent("glossary/glossary.json")
            if let d = try? Data(contentsOf: gsrc), let g = try? Glossary.importJSON(d) {
                let u = root.appendingPathComponent("glossary.json")
                var cur = (try? Data(contentsOf: u)).flatMap { try? Glossary.importJSON($0) } ?? Glossary()
                let before = cur.terms.count
                cur.merge(g)
                for c in g.candidates ?? [] where !(cur.candidates ?? []).contains(c) { cur.candidates = (cur.candidates ?? []) + [c] }
                do { try cur.exportJSON().write(to: u, options: .atomic); result.report.glossaryTerms = cur.terms.count - before }
                catch { result.report.failures.append(String(localized: "纠错词库：\(error.localizedDescription)")) }
            }
            let dsrc = folder.appendingPathComponent("glossary/decision_log.jsonl")
            if let text = try? String(contentsOf: dsrc, encoding: .utf8) {
                let u = root.appendingPathComponent("decision_log.jsonl")
                let existing = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
                let have = Set(existing.split(separator: "\n").map(String.init))
                let add = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty && !have.contains($0) }
                if !add.isEmpty {
                    let sep = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
                    try? (existing + sep + add.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
                }
            }
            result.report.settings.append(.glossary)
        }

        for s in Section.allCases where chosen.contains(s) {
            guard let keys = settingKeys[s] else { continue }
            progress(min(0.99, Double(done) / Double(total)), s.title)
            let u = folder.appendingPathComponent("settings/\(s.rawValue).json")
            guard let d = try? Data(contentsOf: u), let dict = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                result.report.failures.append(String(localized: "\(s.title)：设置文件无法读取")); continue
            }
            for k in keys {
                guard let raw = dict[k], let v = decodeValue(raw) else {
                    // Not set on the old Mac = its default there; merged lists keep what this Mac has.
                    if !["customProviders", "providerModels", "providerBaseURLs"].contains(k) {
                        if k == "AppleLanguages", ownValue(k, defaults) != nil { result.languageChanged = true }
                        defaults.removeObject(forKey: k)
                    }
                    continue
                }
                switch k {
                case "customProviders": defaults.set(mergeProviders(defaults.data(forKey: k), v as? Data), forKey: k)
                case "providerModels", "providerBaseURLs":
                    var cur = defaults.dictionary(forKey: k) ?? [:]
                    for (a, b) in (v as? [String: Any]) ?? [:] { cur[a] = b }
                    defaults.set(cur, forKey: k)
                case "AppleLanguages":
                    if ownValue(k, defaults) as? [String] != v as? [String] { result.languageChanged = true }
                    defaults.set(v, forKey: k)
                case "updateFolder", "recentProjects":
                    if let p = v as? String { defaults.set(targetPath(p, oldHome: manifest.home, home: home), forKey: k) }
                    else if let ps = v as? [String] { defaults.set(ps.map { targetPath($0, oldHome: manifest.home, home: home) }, forKey: k) }
                default: defaults.set(v, forKey: k)
                }
            }
            result.report.settings.append(s)
        }
        progress(1, String(localized: "导入完成"))
        return result
    }

    static func mergeProviders(_ current: Data?, _ imported: Data?) -> Data? {
        let cur = current.flatMap { try? JSONDecoder().decode([CustomProvider].self, from: $0) } ?? []
        guard let new = imported.flatMap({ try? JSONDecoder().decode([CustomProvider].self, from: $0) }) else { return current }
        var all = cur
        for p in new {
            if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        }
        return try? JSONEncoder().encode(all)
    }

    // MARK: - helpers

    /// The app's own value. AppleLanguages also exists system-wide; only the app's override counts.
    static func ownValue(_ k: String, _ defaults: UserDefaults) -> Any? {
        if k == "AppleLanguages", defaults === UserDefaults.standard {
            return defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[k]
        }
        return defaults.object(forKey: k)
    }

    /// Data values that are JSON (most settings structs) stay readable in the backup; other data is base64.
    static func encodeValue(_ v: Any) -> Any {
        if let d = v as? Data {
            if let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) { return ["$json": o] }
            return ["$data": d.base64EncodedString()]
        }
        if let a = v as? [Any] { return a.map(encodeValue) }
        if let m = v as? [String: Any] { return m.mapValues(encodeValue) }
        if let date = v as? Date { return ["$date": date.timeIntervalSince1970] }
        return v
    }

    static func decodeValue(_ v: Any) -> Any? {
        if let m = v as? [String: Any], m.count == 1 {
            if let o = m["$json"] { return try? JSONSerialization.data(withJSONObject: o, options: [.fragmentsAllowed, .sortedKeys]) }
            if let s = m["$data"] as? String { return Data(base64Encoded: s) }
            if let t = m["$date"] as? Double { return Date(timeIntervalSince1970: t) }
        }
        if let a = v as? [Any] { return a.compactMap(decodeValue) }
        if let m = v as? [String: Any] { return m.compactMapValues(decodeValue) }
        if v is NSNull { return nil }
        return v
    }

    /// Regular files under `dir` (recursive), recordings left out.
    static func files(in dir: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, !isAudio(u) else { continue }
            out.append(u)
        }
        return out.sorted { $0.path < $1.path }
    }

    static func relative(_ f: URL, to dir: URL) -> String {
        let base = dir.standardizedFileURL.resolvingSymlinksInPath().path, p = f.standardizedFileURL.resolvingSymlinksInPath().path
        return p.hasPrefix(base + "/") ? String(p.dropFirst(base.count + 1)) : f.lastPathComponent
    }

    static func size(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
}
