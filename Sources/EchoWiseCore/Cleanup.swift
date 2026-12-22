import Foundation

/// Disk use of one meeting: its recording(s) and the text files made from them.
public struct MeetingUsage: Sendable, Equatable {
    public var audio: Int64 = 0
    public var text: Int64 = 0
    public var total: Int64 { audio + text }
    public init(audio: Int64 = 0, text: Int64 = 0) { self.audio = audio; self.text = text }
    public static func + (a: Self, b: Self) -> Self { .init(audio: a.audio + b.audio, text: a.text + b.text) }
}

/// What 设置 → 清除历史 removes from the selected meetings. Everything goes to the Trash (recoverable there).
public enum CleanupMode: String, CaseIterable, Identifiable, Sendable {
    case audio, audioAndTranscripts, all
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .audio: return String(localized: "删除语音文件")
        case .audioAndTranscripts: return String(localized: "删除语音文件和转译文件")
        case .all: return String(localized: "删除所选会议的所有数据")
        }
    }
    public var detail: String {
        switch self {
        case .audio:
            return String(localized: "只删除录音（含麦克风 / 电脑声音分轨和分段录音）。原始稿、纠错稿、纪要都保留，会议仍在列表里，但不能再重新转录。")
        case .audioAndTranscripts:
            return String(localized: "删除录音，以及原始稿、纠错稿和转录中间文件（项目文件夹里的「原始稿」「纠错稿」也一并删除）。纪要、译文、问答记录保留，会议仍在列表里。")
        case .all:
            return String(localized: "删除这场会议的全部内容：录音、所有文字文件（含纪要）以及项目文件夹里这场会议的子文件夹，会议从列表中移除。项目文件夹本身和其中其他文件不受影响。")
        }
    }
}

public enum Cleanup {
    static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aac", "caf", "aif", "aiff", "flac", "mp4", "m4b", "ogg", "opus", "amr", "mov", "webm"]
    /// Transcription files inside the app's meeting folder (纪要 *.md, 译文 and qa.json are not among them).
    static let transcriptNames: Set<String> = ["raw.txt", "raw.srt", "raw.json", "working.txt", "corrected.txt", "suspects.json", "hints.json"]
    /// Transcription files published to `<project>/00会议纪要/<会议>/`.
    static let publishedTranscripts = ["原始稿.txt", "原始稿.srt", "纠错稿.txt"]

    static func isAudio(_ url: URL, _ m: Meeting) -> Bool {
        url.lastPathComponent == m.audioFile || audioExtensions.contains(url.pathExtension.lowercased())
    }

    /// Size of a file, or of a folder and everything in it.
    public static func size(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return fileSize(url) }
        var total: Int64 = 0
        let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let u = e?.nextObject() as? URL { total += fileSize(u) }
        return total
    }

    static func fileSize(_ u: URL) -> Int64 {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return v?.isRegularFile == true ? Int64(v?.fileSize ?? 0) : 0
    }

    static func files(in dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    public static func audioFiles(_ m: Meeting) -> [URL] { files(in: m.folder).filter { isAudio($0, m) } }

    public static func transcriptFiles(_ m: Meeting) -> [URL] {
        var out = files(in: m.folder).filter { transcriptNames.contains($0.lastPathComponent) }
        if let d = m.outputDir {
            out += publishedTranscripts.map { d.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        return out
    }

    /// Recording bytes vs everything else (internal text files, meeting.json, and the published folder).
    /// `includeOutput: false` measures only EchoWise's own data folder: project folders can live anywhere
    /// (OneDrive, Dropbox, an external disk), and touching them at launch makes macOS ask for access to each.
    public static func usage(_ m: Meeting, includeOutput: Bool = true) -> MeetingUsage {
        var u = MeetingUsage()
        for f in files(in: m.folder) {
            if isAudio(f, m) { u.audio += size(f) } else { u.text += size(f) }
        }
        if includeOutput, let d = m.outputDir { u.text += size(d) }
        return u
    }

    /// Remove the files of `mode` (not `.all`: removing the whole meeting is `MeetingStore.trash`) and update the
    /// meeting record so the app knows what is gone. Returns the bytes moved to the Trash.
    public static func apply(_ mode: CleanupMode, to m: inout Meeting, trash: Bool = true) throws -> Int64 {
        precondition(mode != .all, "use MeetingStore.trash for .all")
        var victims = audioFiles(m)
        if mode == .audioAndTranscripts { victims += transcriptFiles(m) }
        let fm = FileManager.default
        var freed: Int64 = 0
        for f in victims {
            let s = size(f)
            if trash { try fm.trashItem(at: f, resultingItemURL: nil) } else { try fm.removeItem(at: f) }
            freed += s
        }
        m.hasSystemAudio = nil
        m.parts = nil
        m.audioCleared = true
        if mode == .audioAndTranscripts {
            m.transcriptsCleared = true
            var t = m.stepTimes ?? [:]
            t[PipelineStep.transcribe.rawValue] = nil
            t[PipelineStep.correct.rawValue] = nil
            m.stepTimes = t.isEmpty ? nil : t
            if m.outputs.isEmpty { m.status = .recorded }
        }
        return freed
    }

    /// Meetings whose date (yyyy-MM-dd, local day) falls in [from, to], both days included.
    public static func filter(_ ms: [Meeting], from: Date, to: Date, calendar: Calendar = .current) -> [Meeting] {
        let a = calendar.startOfDay(for: min(from, to))
        let b = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) ?? max(from, to)
        return ms.filter { $0.date >= a && $0.date < b }
    }

    /// 生成纪要后自动删除: remove the chosen intermediate files of a meeting whose notes exist. Everything goes to the
    /// Trash (recoverable). The notes (完整版 / 精要), translations and chat history are never touched.
    /// Returns the bytes moved to the Trash.
    public static func deleteAfterNotes(_ o: AfterNotesDeletion, from m: inout Meeting, trash: Bool = true) throws -> Int64 {
        guard o.any else { return 0 }
        let fm = FileManager.default
        var victims: [URL] = []
        func inFolder(_ names: [String]) -> [URL] { names.map { m.folder.appendingPathComponent($0) } }
        func published(_ names: [String]) -> [URL] { m.outputDir.map { d in names.map { d.appendingPathComponent($0) } } ?? [] }
        if o.audio { victims += audioFiles(m) }
        if o.raw { victims += inFolder(["raw.txt", "raw.srt", "raw.json", "hints.json", "working.txt"]) + published(["原始稿.txt", "原始稿.srt"]) }
        if o.corrected { victims += inFolder(["corrected.txt", "suspects.json"]) + published(["纠错稿.txt"]) }
        if o.restored {
            let k = NoteKind.restored.rawValue
            victims += inFolder(["\(k).md"] + NoteLanguage.allCases.map { "\(k).\($0.rawValue).md" })
            if let p = m.outputs[k] { victims.append(URL(fileURLWithPath: p)) }
        }
        var freed: Int64 = 0
        for f in victims where fm.fileExists(atPath: f.path) {
            let sz = size(f)
            if trash { try fm.trashItem(at: f, resultingItemURL: nil) } else { try fm.removeItem(at: f) }
            freed += sz
        }
        if o.audio { m.audioCleared = true; m.hasSystemAudio = nil; m.parts = nil }
        if o.raw || o.corrected { m.transcriptsCleared = true }
        if o.restored { m.outputs[NoteKind.restored.rawValue] = nil }
        return freed
    }
}

/// Which files 生成纪要后自动删除 removes (自动模式 and 手动模式 are configured separately). All off by default.
public struct AfterNotesDeletion: Codable, Equatable, Sendable {
    public var audio = false
    public var raw = false          // 原始稿
    public var corrected = false    // 纠错稿
    public var restored = false     // 纠错还原稿
    public init(audio: Bool = false, raw: Bool = false, corrected: Bool = false, restored: Bool = false) {
        self.audio = audio; self.raw = raw; self.corrected = corrected; self.restored = restored
    }
    public var any: Bool { audio || raw || corrected || restored }
    public var labels: [String] {
        [(audio, String(localized: "录音文件")), (raw, String(localized: "原始稿")), (corrected, String(localized: "纠错稿")), (restored, String(localized: "纠错还原稿"))].filter(\.0).map(\.1)
    }
}
