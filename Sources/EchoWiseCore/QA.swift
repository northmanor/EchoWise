import AppKit
import Foundation
import ImageIO
import PDFKit
import Vision

// MARK: - Q&A over the generated notes (会议纪要精要 / 会议纪要完整版)

/// A file the user attached to a question. The original is copied into the meeting's private folder;
/// only the extracted text is ever sent to the model (images are OCR'd on this Mac first).
public struct QAAttachment: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, document, pdf, image }
    public var id = UUID()
    public var fileName: String          // as the user named it
    public var storedName: String        // inside <meeting>/qa_attachments/
    public var kind: Kind
    public var charCount: Int            // extracted characters (before the per-file cap)
    public var truncated = false

    public var symbol: String {
        switch kind { case .text: return "doc.plaintext"; case .document: return "doc.richtext"; case .pdf: return "doc.text"; case .image: return "photo" }
    }
}

/// One question → answer pair. `answer == nil && error == nil` means it is still being answered.
public struct QAItem: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var question: String
    public var scope: [NoteKind]
    public var attachments: [QAAttachment] = []
    public var answer: String?
    public var error: String?
    public var askedAt = Date()
    public var answeredAt: Date?
    public var model: String = ""
    /// Set on a follow-up (追问): the id of the first question of the thread it belongs to.
    public var parentID: UUID?
    /// The answer changed the notes (「把 X 改成 Y」): what was changed, and the backups for 撤销.
    public var noteChanges: [QANoteChange]?
    /// Notes of OTHER meetings loaded into this message (聊天 → 加载 → 其他会议的纪要).
    public var otherNotes: [QANoteRef]?
    /// Model service brand that answered (DeepSeek, Ollama …); `model` holds the model name.
    public var vendor: String?
    /// 聊天目标 chosen in the chat box (nil = messages from before 0.2.28: edits applied when the question asks for them).
    public var goal: ChatGoal?
    /// 修改并新增会议纪要: the note versions this message created.
    public var newVersions: [QANoteVersion]?
    /// Seconds from sending the question to the complete answer.
    public var elapsed: Double? { answeredAt.map { $0.timeIntervalSince(askedAt) } }

    public init(question: String, scope: [NoteKind], parentID: UUID? = nil) {
        self.question = question; self.scope = scope; self.parentID = parentID
    }
    public var isPending: Bool { answer == nil && error == nil }
    public var scopeLabel: String {
        let full = String(localized: "完整版"), brief = String(localized: "精要")
        var parts = scope.map { $0 == .full ? full : brief }
        parts += (otherNotes ?? []).map { "《\($0.title)》\($0.kind == .full ? full : brief)" }
        return parts.isEmpty ? String(localized: "未加载纪要") : parts.joined(separator: " + ")
    }
}

/// Reads text out of an attachment. Supported: plain text / Markdown / CSV / JSON / SRT, Word / RTF / HTML,
/// PDF (text layer, OCR fallback for scanned pages) and images (OCR, Chinese + English).
public enum AttachmentReader {
    public static let textExts: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "srt", "vtt", "log", "xml", "yaml", "yml"]
    public static let docExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "html", "htm", "odt"]
    public static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"]
    public static var supportedExts: Set<String> { textExts.union(docExts).union(imageExts).union(["pdf"]) }
    /// Per-file cap on text sent to the model, so one big attachment cannot crowd out the notes.
    public static let perFileLimit = 12_000
    public static let maxFileBytes = 30 * 1024 * 1024

    public enum ReadError: LocalizedError {
        case unsupported(String), tooLarge(String), empty(String), failed(String, String)
        public var errorDescription: String? {
            switch self {
            case .unsupported(let n): return String(localized: "不支持的附件类型：\(n)。支持文本/Markdown/CSV、Word/RTF/HTML、PDF 和图片。")
            case .tooLarge(let n): return String(localized: "附件太大（超过 30MB）：\(n)")
            case .empty(let n): return String(localized: "没有从附件里读到文字：\(n)（图片请确认文字清晰）")
            case .failed(let n, let m): return String(localized: "读取附件失败：\(n)（\(m)）")
            }
        }
    }

    public static func kind(of url: URL) -> QAAttachment.Kind? {
        let e = url.pathExtension.lowercased()
        if textExts.contains(e) { return .text }
        if docExts.contains(e) { return .document }
        if e == "pdf" { return .pdf }
        if imageExts.contains(e) { return .image }
        return nil
    }

    public static func extract(_ url: URL) throws -> (kind: QAAttachment.Kind, text: String) {
        let name = url.lastPathComponent
        guard let k = kind(of: url) else { throw ReadError.unsupported(name) }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxFileBytes {
            throw ReadError.tooLarge(name)
        }
        let text: String
        switch k {
        case .text:
            guard let t = readTextLossy(url) else { throw ReadError.failed(name, String(localized: "无法按文本读取")) }
            text = t
        case .document:
            do { text = try NSAttributedString(url: url, options: [:], documentAttributes: nil).string }
            catch { throw ReadError.failed(name, error.localizedDescription) }
        case .pdf:
            guard let doc = PDFDocument(url: url) else { throw ReadError.failed(name, String(localized: "PDF 无法打开")) }
            var t = doc.string ?? ""
            if t.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 {   // scanned PDF: OCR the pages
                t = (0..<min(doc.pageCount, 20)).compactMap { i -> String? in
                    guard let page = doc.page(at: i) else { return nil }
                    let img = page.thumbnail(of: CGSize(width: 1600, height: 2200), for: .mediaBox)
                    return img.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { try? ocr($0) }
                }.joined(separator: "\n\n")
            }
            text = t
        case .image:
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ReadError.failed(name, String(localized: "图片无法解码")) }
            text = try ocr(img)
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ReadError.empty(name) }
        return (k, clean)
    }

    /// On-device text recognition (Vision). Nothing leaves the Mac at this step.
    static func ocr(_ image: CGImage) throws -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Cap the text that goes into the prompt; returns (text, wasTruncated).
    public static func capped(_ s: String, limit: Int = perFileLimit) -> (String, Bool) {
        s.count <= limit ? (s, false) : (String(s.prefix(limit)) + "\n……（附件过长，后文已省略）", true)
    }
}

enum QAPrompts {
    static let system = """
    你是会议纪要问答助手。用户会基于一份或两份会议纪要（以及可能附带的附件）提问，也可能要求你修改纪要。
    规则：
    - 优先依据会议纪要回答；用到附件内容时注明「据附件《文件名》」。
    - 会议纪要里没有的信息，明确说「纪要中未提及」，不要编造；可以给出你的一般性建议，但要标明「（建议，非会议内容）」。
    - 用中文、Markdown 回答，先给结论再给依据，简洁清楚；需要时用列表或表格。
    - 如果用户要求修改、更正、补充或删除纪要内容（例如「把张三改成李四」「第二条决议写错了，应该是……」「删掉关于预算的那句」），
      先用一两句话说明改了什么，然后在回答最后输出修改指令（EchoWise 会据此直接更新纪要文件），格式严格如下，不要放进代码块：
      \(QAEdits.open)
      [{"note": "完整版" 或 "精要", "find": "纪要里逐字出现的一段原文（含原有的 Markdown 符号，尽量短但足以定位）", "replace": "替换后的文字"}]
      \(QAEdits.close)
      · 每处修改一项；同一个错误在两份纪要里都出现时，两份都要改；同一错误在一份纪要里多次出现时，find 写那个错误写法本身即可（会全部替换）。
      · 删除时 replace 写空字符串；补充内容时 find 选一句锚点原文，replace 写「锚点原文 + 补充内容」。
      · 只改用户要求的地方，不要顺手改写其他内容，保持原有格式（卡片、徽章、表格）。
      · 用户只是提问、没有要求修改时，不要输出修改指令。
    """

    static let systemEN = """
    You answer questions about meeting notes. The user asks about one or two sets of meeting notes (and possibly attachments), and may ask you to change the notes.
    Rules:
    - Answer from the meeting notes first; when you use an attachment, say "per attachment <file name>".
    - When the notes do not contain the information, say "Not mentioned in the notes" and do not invent it; you may give general advice, marked "(suggestion, not from the meeting)".
    - Answer in English, in Markdown, conclusion first and then the evidence, short and clear; use lists or tables when helpful.
    - When the user asks to change, correct, add to or delete something in the notes (e.g. "change Sam to Ming", "the second decision is wrong, it should be ...", "remove the sentence about the budget"),
      first say in one or two sentences what you changed, then end the answer with edit instructions (EchoWise applies them to the note files directly), exactly in this format and not inside a code block:
      \(QAEdits.open)
      [{"note": "full" or "brief", "find": "a passage that appears verbatim in the notes (with its Markdown symbols; as short as possible but enough to locate it)", "replace": "the replacement text"}]
      \(QAEdits.close)
      · One item per change; when the same mistake is in both notes, change both; when it appears several times in one note, "find" can be just the wrong spelling (every occurrence is replaced).
      · To delete, "replace" is an empty string; to add, pick an anchor sentence as "find" and write "anchor sentence + added text" as "replace".
      · Change only what the user asked for, rewrite nothing else, and keep the existing format (cards, badges, tables).
      · When the user only asks a question and does not ask for a change, output no edit instructions.
    """

    static func system(_ lang: NoteLanguage) -> String { lang == .en ? systemEN : system }

    static let noteOpen = "<<<ECHOWISE_NOTE", noteClose = "ECHOWISE_NOTE>>>"

    /// The 修改并新增 task, appended after the question.
    static func newVersion(_ kind: NoteKind, current: String, language: NoteLanguage = .zh) -> String {
        if language == .en {
            let name = kind == .full ? "Full Meeting Notes" : kind == .brief ? "Brief Meeting Notes" : "Corrected Transcript"
            return """


            [This task: write a new version of the "\(name)"]
            The user chose "Edit and create new meeting notes": following the question / request above and the other loaded content, start from the current version of the "\(name)" below and
            write a complete new version. Keep the existing structure and visual markup (cards, badges, tables); only change, add or delete what was asked; invent nothing the meeting did not say.
            \(Prompts.visualGuideEN)
            Output format (not inside a code block, no edit instructions):
            1. First 1-3 sentences on what this version changed;
            2. Then a line with only \(noteOpen), then the complete Markdown of the new version, then a line with only \(noteClose).

            Current version of the "\(name)":
            <<<
            \(Provenance.strip(current))
            >>>
            """
        }
        return """


        【本次任务：生成「\(kind.rawValue)」的新版本】
        用户选择了「修改并新增会议纪要」：请依据上面的问题 / 要求，以及加载的其他内容，在下面这份「\(kind.rawValue)」当前版本的基础上，
        写出一份完整的新版本。保留原有结构和视觉排版写法（卡片、徽章、表格），只按要求修改、补充或删除；会议里没有的内容不要编造。
        \(Prompts.visualGuide)
        输出格式（不要放进代码块，不要输出修改指令）：
        1. 先用 1-3 句话说明这一版改了什么；
        2. 然后单独一行写 \(noteOpen)，接着是新版本的完整 Markdown，最后单独一行写 \(noteClose)。

        「\(kind.rawValue)」当前版本：
        <<<
        \(Provenance.strip(current))
        >>>
        """
    }

    /// (change summary, new note). Without the markers the whole answer is taken as the note.
    static func parseNewVersion(_ s: String) -> (String, String) {
        guard let a = s.range(of: noteOpen) else { return ("", NotesPipeline.stripFence(s)) }
        let after = s[a.upperBound...]
        let body = after.range(of: noteClose).map { String(after[..<$0.lowerBound]) } ?? String(after)
        let summary = String(s[..<a.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (summary, NotesPipeline.stripFence(body))
    }

    static func user(question: String, notes: [(NoteKind, String)], attachments: [(String, String)],
                     history: [QAItem], title: String, date: String, language: NoteLanguage = .zh) -> String {
        if language == .en {
            var s = "Meeting: \(title) (\(date))\n\n"
            for (k, t) in notes { s += "[\(k == .full ? "Full notes" : k == .brief ? "Brief notes" : "Corrected transcript")]\n<<<\n\(t)\n>>>\n\n" }
            if !history.isEmpty {
                s += "[Earlier questions and answers (context for follow-ups)]\n"
                for h in history { s += "Q: \(h.question)\nA: \(String((h.answer ?? "").prefix(1500)))\n\n" }
            }
            for (name, t) in attachments { s += "[Attachment <\(name)>]\n<<<\n\(t)\n>>>\n\n" }
            s += "[Question]\n\(question)"
            return s
        }
        var s = "会议：\(title)（\(date)）\n\n"
        for (k, t) in notes { s += "【\(k.rawValue)】\n<<<\n\(t)\n>>>\n\n" }
        if !history.isEmpty {
            s += "【之前的问答（供理解追问的上下文）】\n"
            for h in history { s += "问：\(h.question)\n答：\(String((h.answer ?? "").prefix(1500)))\n\n" }
        }
        for (name, t) in attachments { s += "【附件《\(name)》】\n<<<\n\(t)\n>>>\n\n" }
        s += "【问题】\n\(question)"
        return s
    }
}

/// Persistence + the model call. One `qa.json` per meeting, in the app-private folder.
public struct QAService: Sendable {
    public var provider: any LLMProvider
    public init(provider: any LLMProvider) { self.provider = provider }
    /// How many earlier answered pairs ride along so follow-up questions ("那第二点呢？") make sense.
    public static let historyDepth = 3
    /// A follow-up carries its whole thread (up to this many earlier turns).
    public static let threadDepth = 8

    /// Context for `item`: its own thread's earlier turns for a follow-up, else the latest answered threads.
    public static func context(for item: QAItem, in all: [QAItem]) -> [QAItem] {
        // Order in the list (not timestamps: a retry re-stamps askedAt) decides what came before.
        let idx = all.firstIndex { $0.id == item.id } ?? all.count
        let answered = all.prefix(idx).filter { $0.answer != nil }
        if let root = item.parentID {
            return Array(answered.filter { $0.id == root || $0.parentID == root }.suffix(threadDepth))
        }
        return Array(answered.filter { $0.parentID == nil }.suffix(historyDepth))
    }

    public func answer(_ item: QAItem, notes: [(NoteKind, String)], attachmentTexts: [(String, String)],
                       history: [QAItem], title: String, date: String, addendum: String = "",
                       language: NoteLanguage = .zh) async throws -> String {
        let prior = Self.context(for: item, in: history)
        let msgs = [ChatMessage(role: "system", content: QAPrompts.system(language)),
                    ChatMessage(role: "user", content: QAPrompts.user(question: item.question, notes: notes,
                                attachments: attachmentTexts, history: prior, title: title, date: date, language: language) + addendum)]
        return NotesPipeline.stripFence(try await provider.complete(msgs))
    }

    /// 修改并新增会议纪要: rewrite `kind` (its current text is `current`) as a complete new version following the
    /// user's request. Returns (short change summary, the full new note).
    public func newVersion(_ item: QAItem, kind: NoteKind, current: String, notes: [(NoteKind, String)],
                           attachmentTexts: [(String, String)], history: [QAItem], title: String, date: String,
                           language: NoteLanguage = .zh) async throws -> (String, String) {
        let prior = Self.context(for: item, in: history)
        let user = QAPrompts.user(question: item.question, notes: notes.filter { $0.0 != kind }, attachments: attachmentTexts,
                                  history: prior, title: title, date: date, language: language)
            + QAPrompts.newVersion(kind, current: current, language: language)
        let out = try await provider.complete([ChatMessage(role: "system", content: QAPrompts.system(language)), ChatMessage(role: "user", content: user)])
        return QAPrompts.parseNewVersion(out)
    }
}

/// A note of another meeting loaded into a chat message.
public struct QANoteRef: Codable, Hashable, Sendable {
    public var meetingID: String
    public var title: String
    public var kind: NoteKind
    /// An older version of the note (v1, v2 …); nil = the current version.
    public var version: Int?
    public init(meetingID: String, title: String, kind: NoteKind, version: Int? = nil) {
        self.meetingID = meetingID; self.title = title; self.kind = kind; self.version = version
    }
}

/// What a chat message is for.
public enum ChatGoal: String, Codable, CaseIterable, Sendable, Identifiable {
    case chat, edit, newVersion
    public var id: String { rawValue }
    public var title: String {
        switch self { case .chat: return String(localized: "简单聊聊"); case .edit: return String(localized: "修改已有的会议纪要"); case .newVersion: return String(localized: "修改并新增会议纪要") }
    }
    public var hint: String {
        switch self {
        case .chat: return String(localized: "只回答问题，不改动纪要")
        case .edit: return String(localized: "按你的要求直接修改当前纪要，改完可以撤销")
        case .newVersion: return String(localized: "按你的要求重新生成一份新版本纪要（v2、v3…），旧版本保留")
        }
    }
}

/// A note version created from the chat.
public struct QANoteVersion: Codable, Hashable, Sendable {
    public var kind: NoteKind
    public var version: Int
    public init(kind: NoteKind, version: Int) { self.kind = kind; self.version = version }
}

/// 会议纪要的多个版本. The note file (`<kind>.md`) is always the CURRENT version; older versions are snapshots in
/// `<meeting>/versions/<kind>.v<n>.md` (v1 = the first generated note). No snapshot = only one version (v1).
public enum NoteVersions {
    public static func dir(_ m: Meeting) -> URL { m.folder.appendingPathComponent("versions", isDirectory: true) }
    public static func snapshotURL(_ m: Meeting, _ k: NoteKind, _ n: Int) -> URL { dir(m).appendingPathComponent("\(k.rawValue).v\(n).md") }
    /// Number of older versions kept (contiguous from v1).
    public static func snapshotCount(_ m: Meeting, _ k: NoteKind) -> Int {
        var n = 0
        while FileManager.default.fileExists(atPath: snapshotURL(m, k, n + 1).path) { n += 1 }
        return n
    }
    /// Version number of the current note file.
    public static func current(_ m: Meeting, _ k: NoteKind) -> Int { snapshotCount(m, k) + 1 }
    /// Where version `n` lives (the note file itself for the current one).
    public static func url(_ m: Meeting, _ k: NoteKind, _ n: Int) -> URL {
        n >= current(m, k) ? m.folder.appendingPathComponent("\(k.rawValue).md") : snapshotURL(m, k, n)
    }
    /// Published copy of an older version next to the note in the project folder: `<file name>-v<n>.md`.
    public static func publishedURL(_ published: URL, _ n: Int) -> URL {
        published.deletingLastPathComponent().appendingPathComponent(published.deletingPathExtension().lastPathComponent + "-v\(n).md")
    }
    /// Keep the current note as v<n> before it is replaced by a new version. Returns the version number kept.
    @discardableResult
    public static func snapshotCurrent(_ m: Meeting, _ k: NoteKind) throws -> Int {
        let n = current(m, k)
        try FileManager.default.createDirectory(at: dir(m), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: m.folder.appendingPathComponent("\(k.rawValue).md"), to: snapshotURL(m, k, n))
        return n
    }
}

/// One change the model asked for, as find → replace inside a note.
public struct NoteEdit: Codable, Hashable, Sendable {
    public var note: String
    public var find: String
    public var replace: String
    public init(note: String, find: String, replace: String) { self.note = note; self.find = find; self.replace = replace }
    public var kind: NoteKind? {
        if note.contains("完整") || note.lowercased().contains("full") { return .full }
        if note.contains("精要") || note.lowercased().contains("brief") { return .brief }
        return nil
    }
}

/// What a Q&A answer changed in one note.
public struct QANoteChange: Codable, Hashable, Sendable {
    public var kind: NoteKind
    public var applied: Int           // places replaced
    public var failed: [String]       // `find` texts that were not in the note
    public var backup: String         // file in the meeting folder holding the note as it was before
    public var undone: Bool?
    public init(kind: NoteKind, applied: Int, failed: [String], backup: String) {
        self.kind = kind; self.applied = applied; self.failed = failed; self.backup = backup
    }
}

/// 问答修改纪要: the edit block in an answer, and applying it.
public enum QAEdits {
    public static let open = "<<<ECHOWISE_EDITS"
    public static let close = "ECHOWISE_EDITS>>>"

    /// The question asks to change the notes (then both notes ride along, so the fix can land in both).
    public static func looksLikeEdit(_ q: String) -> Bool {
        let words = ["改成", "改为", "修改", "更正", "纠正", "更新纪要", "改一下", "改掉", "删掉", "删除", "去掉", "补充", "加上", "加一条",
                     "替换", "写错", "不对", "应该是", "换成", "改下", "改纪要", "fix", "change", "replace", "correct", "update the note"]
        let l = q.lowercased()
        return words.contains { l.contains($0) }
    }

    /// Split the answer into the text shown to the user and the edits (nil block = no edits).
    public static func parse(_ answer: String) -> (text: String, edits: [NoteEdit]) {
        guard let a = answer.range(of: open) else { return (answer, []) }
        let after = answer[a.upperBound...]
        let b = after.range(of: close)
        var json = String(b.map { after[..<$0.lowerBound] } ?? after).trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```") { json = String(json.drop { $0 != "\n" }.dropFirst()) }
        if json.hasSuffix("```") { json = String(json.dropLast(3)) }
        var text = String(answer[..<a.lowerBound])
        if let b { text += after[b.upperBound...] }
        text = text.replacingOccurrences(of: #"```\s*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let edits = (try? JSONDecoder().decode([NoteEdit].self, from: Data(json.utf8))) ?? []
        return (text, edits.filter { !$0.find.isEmpty && $0.find != $0.replace })
    }

    /// Apply the edits for one note. Each `find` is replaced everywhere it occurs; a `find` that is not in the note
    /// is retried with whitespace / bold markers ignored, then reported as failed.
    public static func apply(_ edits: [NoteEdit], to md: String) -> (text: String, applied: Int, failed: [String]) {
        var out = md, applied = 0, failed: [String] = []
        for e in edits {
            let n = out.components(separatedBy: e.find).count - 1
            if n > 0 { out = out.replacingOccurrences(of: e.find, with: e.replace); applied += n; continue }
            let loose = e.find.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let m = loose.isEmpty ? 0 : out.components(separatedBy: loose).count - 1
            if m > 0 { out = out.replacingOccurrences(of: loose, with: e.replace.replacingOccurrences(of: "**", with: "")); applied += m }
            else { failed.append(e.find) }
        }
        return (out, applied, failed)
    }
}

public enum QAStore {
    static func url(_ m: Meeting) -> URL { m.folder.appendingPathComponent("qa.json") }
    public static func attachmentsDir(_ m: Meeting) -> URL { m.folder.appendingPathComponent("qa_attachments", isDirectory: true) }
    public static func attachmentURL(_ a: QAAttachment, in m: Meeting) -> URL { attachmentsDir(m).appendingPathComponent(a.storedName) }
    /// Extracted text cache next to the original, so a retry does not OCR again.
    static func textURL(_ a: QAAttachment, in m: Meeting) -> URL { attachmentsDir(m).appendingPathComponent(a.storedName + ".txt") }

    static let enc: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }()
    static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    /// Items left pending by a quit / crash are marked interrupted so they can be retried.
    public static func load(_ m: Meeting) -> [QAItem] {
        guard let d = try? Data(contentsOf: url(m)), var items = try? dec.decode([QAItem].self, from: d) else { return [] }
        for i in items.indices where items[i].isPending { items[i].error = String(localized: "回答被中断（App 已退出），请点「重新回答」。") }
        return items
    }

    public static func save(_ items: [QAItem], for m: Meeting) throws {
        try FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true)
        try enc.encode(items).write(to: url(m), options: .atomic)
    }

    /// Copy the file in and extract its text (OCR for images). Runs off the main thread.
    public static func ingest(_ src: URL, into m: Meeting) throws -> QAAttachment {
        let (kind, text) = try AttachmentReader.extract(src)
        let dir = attachmentsDir(m)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = QAAttachment(fileName: src.lastPathComponent, storedName: "\(UUID().uuidString.prefix(8))-\(src.lastPathComponent)",
                             kind: kind, charCount: text.count, truncated: text.count > AttachmentReader.perFileLimit)
        try FileManager.default.copyItem(at: src, to: attachmentURL(a, in: m))
        try text.write(to: textURL(a, in: m), atomically: true, encoding: .utf8)
        return a
    }

    public static func text(of a: QAAttachment, in m: Meeting) -> String {
        if let t = readTextLossy(textURL(a, in: m)) { return AttachmentReader.capped(t).0 }
        return (try? AttachmentReader.extract(attachmentURL(a, in: m)).text).map { AttachmentReader.capped($0).0 } ?? ""
    }

    public static func removeFiles(of item: QAItem, in m: Meeting) {
        for a in item.attachments {
            try? FileManager.default.removeItem(at: attachmentURL(a, in: m))
            try? FileManager.default.removeItem(at: textURL(a, in: m))
        }
    }

    /// The readable record published to the project folder as 「问答记录.md」.
    public static func markdown(_ items: [QAItem], title: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let sep = String(localized: "、")
        var s = String(localized: "# 问答记录｜\(title)") + "\n\n"
        for (i, q) in items.filter({ $0.answer != nil && $0.parentID == nil }).enumerated() {
            s += "## Q\(i + 1). \(q.question.replacingOccurrences(of: "\n", with: " "))\n\n"
            let when = f.string(from: q.askedAt)
            s += "- " + String(localized: "依据：\(q.scopeLabel)　时间：\(when)")
                + (q.model.isEmpty ? "" : String(localized: "　模型：\(q.model)")) + "\n"
            if !q.attachments.isEmpty { s += "- " + String(localized: "附件：\(q.attachments.map(\.fileName).joined(separator: sep))") + "\n" }
            s += "\n\(q.answer ?? "")\n\n"
            for (j, f2) in items.filter({ $0.parentID == q.id && $0.answer != nil }).enumerated() {
                s += "### " + String(localized: "追问 \(j + 1)：\(f2.question.replacingOccurrences(of: "\n", with: " "))") + "\n\n"
                if !f2.attachments.isEmpty { s += "- " + String(localized: "附件：\(f2.attachments.map(\.fileName).joined(separator: sep))") + "\n\n" }
                s += "\(f2.answer ?? "")\n\n"
            }
            s += "---\n\n"
        }
        return s
    }
}
