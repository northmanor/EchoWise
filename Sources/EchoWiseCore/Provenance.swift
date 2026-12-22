import Foundation

/// The low-key first line of every generated Markdown note: which engine / model wrote it, and when.
/// Rendered small and grey in EchoWise (inline span), as grey small text in docx, as a plain line in txt.
public enum Provenance {
    static let open = #"<span style="color:#8a8a8a;font-size:12px">"#
    static let close = "</span>"

    /// e.g. 「由 DeepSeek · deepseek-flash 整理于 2026-10-19 13:10 · 转录：whisper.cpp v1.9.5 / large-v3-turbo」
    public static func line(service: String, model: String, at date: Date = Date(), transcription: String? = nil,
                            number: String? = nil) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        var t = "由 \(service)\(model.isEmpty ? "" : " · \(model)") 整理于 \(f.string(from: date))"
        if let tr = transcription, !tr.isEmpty { t += " · 转录：\(tr)" }
        if let n = number, !n.isEmpty { t += " · 会议编号 \(n)" }
        return open + t + close
    }

    /// The note was changed after generation (「手动编辑」 / 「问答修改」): keep the original line, add or refresh
    /// 「· <how>于 yyyy-MM-dd HH:mm」. A note without a provenance line gets a minimal one.
    public static func markEdited(_ md: String, how: String, at date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let first = md.components(separatedBy: "\n").first ?? ""
        guard var t = text(of: first) else { return open + "\(how)于 \(f.string(from: date))（整理于 未知）" + close + "\n\n" + md }
        t = t.replacingOccurrences(of: #" · (手动编辑|问答修改)于 [0-9: -]{16}"#, with: "", options: .regularExpression)
        return open + t + " · \(how)于 \(f.string(from: date))" + close + "\n\n" + strip(md)
    }

    /// Prepend the line, replacing an older provenance line if the model echoed one.
    public static func stamp(_ md: String, with line: String) -> String {
        line + "\n\n" + strip(md)
    }

    /// The text inside a provenance line, or nil when `line` is not one.
    public static func text(of line: String) -> String? {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard l.hasPrefix(open), l.hasSuffix(close), l.contains("整理于") || l.contains("翻译于") else { return nil }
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
