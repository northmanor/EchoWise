import Foundation

/// The low-key first line of every generated Markdown note: which engine / model wrote it, and when.
/// Rendered small and grey in EchoWise (inline span), as grey small text in docx, as a plain line in txt.
public enum Provenance {
    static let open = #"<span style="color:#8a8a8a;font-size:12px">"#
    static let close = "</span>"

    /// e.g. 「由 DeepSeek · deepseek-flash 整理于 2026-10-19 13:10 · 转录：whisper.cpp v1.9.5 / large-v3-turbo」
    /// Written in the interface language; a line in the other language is translated when shown (`display`).
    public static func line(service: String, model: String, at date: Date = Date(), transcription: String? = nil,
                            number: String? = nil, english: Bool = UILanguage.isEnglish) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let who = "\(service)\(model.isEmpty ? "" : " · \(model)")"
        var t = english ? "Written by \(who) on \(f.string(from: date))" : "由 \(who) 整理于 \(f.string(from: date))"
        if let tr = transcription, !tr.isEmpty { t += english ? " · Transcription: \(tr)" : " · 转录：\(tr)" }
        if let n = number, !n.isEmpty { t += english ? " · Meeting no. \(n)" : " · 会议编号 \(n)" }
        return open + localize(t, english: english) + close
    }

    /// A generated note's line turned into a translation's: 「翻译于」 and the language of the original.
    public static func translated(_ line: String, from original: NoteLanguage, english: Bool = UILanguage.isEnglish) -> String {
        guard var t = text(of: line) else { return line }
        t = localize(t, english: false)
        t = t.replacingOccurrences(of: " 整理于 ", with: " 翻译于 ") + " · 依据\(original.label)原文"
        return open + localize(t, english: english) + close
    }

    static let stamp = "[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}"
    /// (Chinese, English) pairs; `$n` groups refer to the same captures on both sides.
    static let phrases: [(zh: String, en: String, zhRe: String, enRe: String)] = [
        ("由 $1 整理于 $2", "Written by $1 on $2", "^由 (.+?) 整理于 (\(stamp))", "^Written by (.+?) on (\(stamp))"),
        ("由 $1 翻译于 $2", "Translated by $1 on $2", "^由 (.+?) 翻译于 (\(stamp))", "^Translated by (.+?) on (\(stamp))"),
        ("手动编辑于 $1（整理于 未知）", "Edited by hand on $1 (written: unknown)", "^手动编辑于 (\(stamp))（整理于 未知）", "^Edited by hand on (\(stamp)) \\(written: unknown\\)"),
        ("问答修改于 $1（整理于 未知）", "Edited via chat on $1 (written: unknown)", "^问答修改于 (\(stamp))（整理于 未知）", "^Edited via chat on (\(stamp)) \\(written: unknown\\)"),
        (" · 手动编辑于 $1", " · edited by hand on $1", " · 手动编辑于 (\(stamp))", " · edited by hand on (\(stamp))"),
        (" · 问答修改于 $1", " · edited via chat on $1", " · 问答修改于 (\(stamp))", " · edited via chat on (\(stamp))"),
        (" · 转录：", " · Transcription: ", " · 转录：", " · Transcription: "),
        (" · 会议编号 ", " · Meeting no. ", " · 会议编号 ", " · Meeting no. "),
        (" · 依据中文原文", " · from the Chinese original", " · 依据中文原文", " · from the Chinese original"),
        (" · 依据English原文", " · from the English original", " · 依据English原文", " · from the English original"),
        ("本机离线引擎 ", "on-device offline engine ", "本机离线引擎 ", "on-device offline engine "),
        ("（未联网，录音不出本机）", " (offline, the recording never leaves this Mac)", "（未联网，录音不出本机）", " \\(offline, the recording never leaves this Mac\\)"),
    ]

    /// The text of a provenance line in Chinese or English, whichever language it was written in.
    public static func localize(_ t: String, english: Bool) -> String {
        var s = t
        for p in phrases {
            let (re, tpl) = english ? (p.zhRe, p.en) : (p.enRe, p.zh)
            s = s.replacingOccurrences(of: re, with: tpl, options: .regularExpression)
        }
        return s
    }

    /// For showing / exporting: in the interface language.
    public static func display(_ t: String) -> String { localize(t, english: UILanguage.isEnglish) }

    /// The note was changed after generation (「手动编辑」 / 「问答修改」): keep the original line, add or refresh
    /// 「· <how>于 yyyy-MM-dd HH:mm」. A note without a provenance line gets a minimal one.
    public static func markEdited(_ md: String, how: String, at date: Date = Date(), english: Bool = UILanguage.isEnglish) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let first = md.components(separatedBy: "\n").first ?? ""
        guard var t = text(of: first) else {
            return open + localize("\(how)于 \(f.string(from: date))（整理于 未知）", english: english) + close + "\n\n" + md
        }
        t = localize(t, english: false)
        t = t.replacingOccurrences(of: #" · (手动编辑|问答修改)于 [0-9: -]{16}"#, with: "", options: .regularExpression)
        return open + localize(t + " · \(how)于 \(f.string(from: date))", english: english) + close + "\n\n" + strip(md)
    }

    /// Prepend the line, replacing an older provenance line if the model echoed one.
    public static func stamp(_ md: String, with line: String) -> String {
        line + "\n\n" + strip(md)
    }

    /// The text inside a provenance line, or nil when `line` is not one.
    public static func text(of line: String) -> String? {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard l.hasPrefix(open), l.hasSuffix(close), ["整理于", "翻译于", "Written by ", "Translated by ", "Edited by hand on ", "Edited via chat on "].contains(where: l.contains) else { return nil }
        return String(l.dropFirst(open.count).dropLast(close.count))
    }

    /// Remove a leading provenance line (and the blank line after it).
    public static func strip(_ md: String) -> String {
        var lines = md.components(separatedBy: "\n")
        guard let first = lines.first, text(of: first) != nil else { return md }
        lines.removeFirst()
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }
}
