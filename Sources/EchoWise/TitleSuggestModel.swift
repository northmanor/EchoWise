import Foundation
import EchoWiseCore

/// AI 总结会议标题: suggest a short title from the meeting's notes (精要 first, else 完整版 / 纠错还原稿).
extension AppModel {
    /// The notes text a title can be drawn from, nil when no notes were generated yet.
    func notesForTitle(_ m: Meeting) -> String? {
        for k in [NoteKind.brief, .full, .restored] {
            let u = m.folder.appendingPathComponent("\(k.rawValue).md")
            if let s = readTextLossy(u), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        }
        return nil
    }

    func hasNotesForTitle(_ m: Meeting) -> Bool {
        [NoteKind.brief, .full, .restored].contains { FileManager.default.fileExists(atPath: m.folder.appendingPathComponent("\($0.rawValue).md").path) }
    }

    /// Returns a suggested title (not applied: the caller puts it in the title field for you to confirm).
    func suggestTitle(_ m: Meeting) async -> String? {
        guard let notes = notesForTitle(m) else { errorMessage = String(localized: "这场会议还没有生成纪要，无法总结标题。"); return nil }
        do {
            let p = try makeProvider(for: m.id)
            guard await ensureConsent(p) else { return nil }
            let body = String(Provenance.strip(notes).prefix(6000))
            let lang = meetingLanguage.noteLanguage(for: body)
            let rule = lang == .en
                ? "Write ONE concise meeting title in English, at most 12 words, naming the project/topic and the main purpose. No quotes, no date, no trailing punctuation. Reply with the title only."
                : "请为这场会议起一个简洁的中文标题，不超过 20 个字，点明所属项目或主题和会议主要目的；专有名词、英文缩写保持原样。不要加引号、日期或句末标点。只回复标题本身。"
            let reply = try await p.complete([
                ChatMessage(role: "system", content: rule),
                ChatMessage(role: "user", content: lang == .en ? "Current title: \(m.title)\n\nMeeting notes:\n\(body)"
                                                               : "原标题：\(m.title)\n\n会议纪要：\n\(body)"),
            ])
            serviceRecovered()
            let t = Self.cleanTitle(reply)
            if t.isEmpty { errorMessage = String(localized: "模型没有给出可用的标题，请重试。"); return nil }
            return t
        } catch {
            errorMessage = friendly(error)
            return nil
        }
    }

    /// First non-empty line, without quotes / markdown / a "标题：" prefix.
    static func cleanTitle(_ s: String) -> String {
        var t = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        for p in ["标题：", "标题:", "Title:", "title:"] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " #*`\"'“”‘’「」《》。.!！"))
        return String(t.prefix(60))
    }
}
