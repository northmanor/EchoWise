import Foundation
import EchoWiseCore

/// 中文 / English: the notes are written in the meeting's language; the other one is translated on demand
/// by the configured model, cached next to the original and published to the project folder.
extension AppModel {
    func originalLanguage(_ m: Meeting) -> NoteLanguage {
        if let l = m.noteLanguage { return l }
        return readTextLossy(m.correctedURL).map { NoteLanguage.dominant(in: $0) } ?? .zh
    }

    func translationURL(_ m: Meeting, _ k: NoteKind, _ lang: NoteLanguage) -> URL {
        m.folder.appendingPathComponent("\(k.rawValue).\(lang.rawValue).md")
    }

    func translationKey(_ m: Meeting, _ k: NoteKind, _ lang: NoteLanguage) -> String { "\(m.id)|\(k.rawValue)|\(lang.rawValue)" }

    func publishedTranslationURL(_ m: Meeting, _ k: NoteKind, _ lang: NoteLanguage) -> URL? {
        let name = Exporter.fileName(meeting: m, kind: k, format: .md)
        return m.outputDir?.appendingPathComponent((name as NSString).deletingPathExtension + "-\(lang.label).md")
    }

    func removeTranslations(_ m: Meeting, _ k: NoteKind) {
        for l in NoteLanguage.allCases {
            try? FileManager.default.removeItem(at: translationURL(m, k, l))
            if let u = publishedTranslationURL(m, k, l) { try? FileManager.default.removeItem(at: u) }
        }
    }

    func translate(_ m: Meeting, _ k: NoteKind, to lang: NoteLanguage) {
        let key = translationKey(m, k, lang)
        guard translating[key] == nil, let original = readTextLossy(noteURL(m, k)) else { return }
        translating[key] = Date(); translationErrors[key] = nil
        Task {
            do {
                let p = try economyProvider(for: m.id)   // translation: the service's low-cost model
                guard await ensureConsent(p) else { translating[key] = nil; translationErrors[key] = String(localized: "你取消了发送到外部服务。"); return }
                let cur = meetings.first { $0.id == m.id } ?? m
                let body = try await NotesPipeline(provider: p).translate(original, to: lang)
                let line = provenanceLine(for: cur, modelOverride: p.model)
                    .replacingOccurrences(of: " 整理于 ", with: " 翻译于 ")
                    .replacingOccurrences(of: "</span>", with: " · 依据\(originalLanguage(cur).label)原文</span>")
                let md = Provenance.stamp(body, with: line)
                let internalURL = translationURL(cur, k, lang), publishedURL = publishedTranslationURL(cur, k, lang)
                try await offMain {
                    try md.write(to: internalURL, atomically: true, encoding: .utf8)
                    if let u = publishedURL {
                        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? md.write(to: u, atomically: true, encoding: .utf8)
                    }
                }
            } catch { translationErrors[key] = friendly(error); scheduleRecheck() }
            translating[key] = nil
            objectWillChange.send()
        }
    }
}
