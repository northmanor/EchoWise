import Foundation

/// Markdown notes → self-contained HTML with INLINE styles, used for three things that must look the same:
/// the in-app preview (WKWebView), 「复制」 to the clipboard (Outlook / Word keep inline styles but drop
/// <style> blocks and CSS variables), and docx export.
///
/// Beyond plain Markdown it understands the visual vocabulary the note prompts ask for:
/// - callout cards: a quote whose first line is `[!结论]` / `[!决议]` / `[!风险]` / `[!待办]` / `[!提示]` / `[!注意]`
///   (GitHub's `[!NOTE]` `[!TIP]` `[!IMPORTANT]` `[!WARNING]` `[!CAUTION]` too);
/// - status badges: `{{新增}}` `{{保留}}` `{{改设计}}` `{{划掉}}` `{{风险}}` `{{待确认}}` `{{已完成}}` …;
/// - inline `<span style="color/background/font-size">`, `<font>`, `<mark>`, `==高亮==`, `<u>`, `<s>`, `<br>`.
public enum NoteHTML {
    public struct Theme: Sendable {
        var fg, muted, border, subtle, headBG, link, codeBG: String
        var dark: Bool
        public static let light = Theme(fg: "#1f2328", muted: "#6e7781", border: "#d0d7de", subtle: "#f6f8fa",
                                        headBG: "#eef2f7", link: "#0969da", codeBG: "#f3f4f6", dark: false)
        public static let dark = Theme(fg: "#e6edf3", muted: "#8b949e", border: "#3d444d", subtle: "#161b22",
                                       headBG: "#1f2630", link: "#58a6ff", codeBG: "#262c36", dark: true)
    }

    // MARK: badges & callouts

    struct Tone { let accent: String; let lightBG: String; let darkBG: String }
    static let tones: [String: Tone] = [
        "blue": Tone(accent: "#1f6feb", lightBG: "#ddf4ff", darkBG: "#0d2a4a"),
        "green": Tone(accent: "#1a7f37", lightBG: "#dafbe1", darkBG: "#0f3a1e"),
        "orange": Tone(accent: "#bc4c00", lightBG: "#fff1e5", darkBG: "#3d2410"),
        "red": Tone(accent: "#cf222e", lightBG: "#ffebe9", darkBG: "#45161a"),
        "purple": Tone(accent: "#8250df", lightBG: "#fbefff", darkBG: "#2e1f4d"),
        "gray": Tone(accent: "#57606a", lightBG: "#eaeef2", darkBG: "#2a3038"),
        "amber": Tone(accent: "#9a6700", lightBG: "#fff8c5", darkBG: "#3b300a"),
    ]

    /// Badge word → tone. Unknown words get gray.
    static func tone(forBadge w: String) -> String {
        let table: [(String, [String])] = [
            ("green", ["新增", "已完成", "完成", "通过", "已确认", "已决议", "决议", "上线", "New", "Done", "Approved", "Decided"]),
            ("blue", ["保留", "进行中", "跟进", "讨论中", "现状", "Kept", "In progress", "Ongoing"]),
            ("orange", ["改设计", "调整", "变更", "待确认", "待定", "待核对", "进行", "Redesign", "Changed", "TBD", "To confirm"]),
            ("red", ["划掉", "取消", "风险", "阻塞", "高", "紧急", "否决", "Dropped", "Cancelled", "Risk", "Blocked", "High"]),
            ("purple", ["待议", "开口项", "依赖", "中"]),
            ("amber", ["注意", "低"]),
        ]
        for (t, words) in table where words.contains(where: { w == $0 }) { return t }
        for (t, words) in table where words.contains(where: { w.contains($0) }) { return t }
        return "gray"
    }

    static let calloutTones: [String: (tone: String, title: String, icon: String)] = [
        "结论": ("blue", "结论", "💡"), "一句话结论": ("blue", "一句话结论", "💡"), "NOTE": ("blue", "说明", "ℹ️"),
        "决议": ("green", "决议", "✅"), "TIP": ("green", "提示", "✅"), "提示": ("green", "提示", "✅"),
        "待办": ("purple", "待办", "📌"), "IMPORTANT": ("purple", "重要", "📌"), "重要": ("purple", "重要", "📌"),
        "风险": ("red", "风险", "⚠️"), "CAUTION": ("red", "风险", "⚠️"),
        "CONCLUSION": ("blue", "Conclusion", "💡"), "DECISION": ("green", "Decision", "✅"), "RISK": ("red", "Risk", "⚠️"),
        "ACTION": ("purple", "Action items", "📌"), "TBD": ("orange", "To confirm", "❓"),
        "注意": ("orange", "注意", "⚠️"), "WARNING": ("orange", "注意", "⚠️"), "待确认": ("orange", "待确认", "❓"),
    ]

    /// `{{新增}}` → a coloured pill as an inline span (also readable by the SwiftUI renderer).
    public static func expandBadges(_ s: String, theme: Theme = .light) -> String {
        guard s.contains("{{") else { return s }
        let re = try! NSRegularExpression(pattern: #"\{\{([^{}\n]{1,12})\}\}"#)
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s), let w = Range(m.range(at: 1), in: s) else { continue }
            let word = String(s[w]).trimmingCharacters(in: .whitespaces)
            let t = tones[tone(forBadge: word)]!
            let span = "<span style=\"background:\(theme.dark ? t.darkBG : t.lightBG);color:\(t.accent);font-weight:600;font-size:12px\">\u{00A0}\(word)\u{00A0}</span>"
            out.replaceSubrange(r, with: span)
        }
        return out
    }

    /// For the SwiftUI renderer (Q&A answers): badges → spans, `> [!结论]` → a bold titled quote.
    public static func prepareForNative(_ md: String, dark: Bool) -> String {
        let lines = expandBadges(md, theme: dark ? .dark : .light).components(separatedBy: "\n").map { l -> String in
            guard let r = l.range(of: #"^\s*>\s*\[!([^\]]{1,10})\]"#, options: .regularExpression) else { return l }
            let name = String(l[r]).components(separatedBy: "[!").last.map { String($0.dropLast()) } ?? ""
            let c = calloutTones[name] ?? calloutTones[name.uppercased()] ?? ("gray", name, "📝")
            let color = tones[c.tone]!.accent
            return "> <span style=\"color:\(color)\">**\(c.icon) \(c.title)**</span> " + l[r.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: document

    public static func document(_ md: String, theme: Theme = .light, bodyFontPx: Int = 14) -> String {
        "<html><head><meta charset=\"utf-8\"></head><body style=\"margin:0;\">" + fragment(md, theme: theme, bodyFontPx: bodyFontPx) + "</body></html>"
    }

    /// The styled body (one wrapper <div>), suitable for the clipboard.
    public static func fragment(_ md: String, theme t: Theme = .light, bodyFontPx: Int = 14) -> String {
        let font = "font-family:-apple-system,'PingFang SC','Microsoft YaHei','Helvetica Neue',Arial,sans-serif;"
        var h = "<div style=\"\(font)font-size:\(bodyFontPx)px;line-height:1.65;color:\(t.fg);\">"
        var lines = md.components(separatedBy: "\n")
        // Provenance line: small and grey.
        if let first = lines.first, let p = Provenance.text(of: first) {
            h += "<p style=\"margin:0 0 10px 0;color:\(t.muted);font-size:12px;\">\(esc(Provenance.display(p)))</p>"
            lines.removeFirst()
        }
        var listStack: [(tag: String, indent: Int)] = []
        func closeLists(to indent: Int = -1) {
            while let top = listStack.last, top.indent > indent { h += "</\(top.tag)>"; listStack.removeLast() }
        }
        func openList(_ tag: String, _ indent: Int) {
            if let top = listStack.last, top.indent == indent, top.tag != tag { h += "</\(top.tag)>"; listStack.removeLast() }
            if listStack.last?.indent != indent {
                h += "<\(tag) style=\"margin:4px 0 4px 0;padding-left:\(indent == 0 ? 22 : 20)px;\">"
                listStack.append((tag, indent))
            }
        }
        for b in MarkdownBlocks.parse(lines.joined(separator: "\n")) {
            switch b {
            case .bullet(let ind, let text, let checked):
                closeLists(to: ind); openList("ul", ind)
                let box = checked.map { $0 ? "☑ " : "☐ " } ?? ""
                h += "<li style=\"margin:2px 0;\">\(box)\(inline(text, t))</li>"
                continue
            case .numbered(let ind, _, let text):
                closeLists(to: ind); openList("ol", ind)
                h += "<li style=\"margin:2px 0;\">\(inline(text, t))</li>"
                continue
            default: closeLists()
            }
            switch b {
            case .heading(let level, let text):
                let (size, mt, extra): (Int, Int, String) = level == 1
                    ? (22, 4, "padding-bottom:6px;border-bottom:2px solid \(t.border);")
                    : level == 2 ? (18, 18, "padding:4px 0 4px 10px;border-left:4px solid \(tones["blue"]!.accent);background:\(t.subtle);")
                    : (15, 12, "")
                h += "<h\(level) style=\"font-size:\(size)px;font-weight:700;margin:\(mt)px 0 8px 0;\(extra)\">\(inline(text, t))</h\(level)>"
            case .paragraph(let text):
                h += "<p style=\"margin:6px 0;\">\(inline(text, t).replacingOccurrences(of: "\n", with: "<br>"))</p>"
            case .quote(let text):
                h += quote(text, t)
            case .code(let code):
                h += "<pre style=\"background:\(t.codeBG);padding:10px 12px;border-radius:6px;font-family:Menlo,Consolas,monospace;font-size:12px;white-space:pre-wrap;margin:8px 0;\">\(esc(code))</pre>"
            case .table(let header, let rows):
                h += table(header, rows, t)
            case .rule:
                h += "<hr style=\"border:none;border-top:1px solid \(t.border);margin:14px 0;\">"
            default: break
            }
        }
        closeLists()
        return h + "</div>"
    }

    static func quote(_ text: String, _ t: Theme) -> String {
        var lines = text.components(separatedBy: "\n")
        if let first = lines.first, let r = first.range(of: #"^\[!([^\]]{1,10})\]\s*"#, options: .regularExpression) {
            let raw = first[r].trimmingCharacters(in: .whitespaces).dropFirst(2).dropLast()
            let name = String(raw)
            let c = calloutTones[name] ?? calloutTones[name.uppercased()] ?? ("gray", name, "📝")
            let tone = tones[c.tone]!
            let rest = String(first[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            lines.removeFirst()
            if !rest.isEmpty { lines.insert(rest, at: 0) }
            let body = fragmentBody(lines.joined(separator: "\n"), t)
            return "<div style=\"margin:10px 0;padding:10px 14px;border-left:4px solid \(tone.accent);border-radius:6px;background:\(t.dark ? tone.darkBG : tone.lightBG);\">"
                + "<div style=\"font-weight:700;color:\(tone.accent);margin-bottom:4px;\">\(c.icon) \(esc(c.title))</div>\(body)</div>"
        }
        return "<blockquote style=\"margin:8px 0;padding:6px 12px;border-left:4px solid \(t.border);color:\(t.muted);\">\(fragmentBody(text, t))</blockquote>"
    }

    /// Nested Markdown inside a card, without the outer font wrapper.
    static func fragmentBody(_ md: String, _ t: Theme) -> String {
        let f = fragment(md, theme: t)
        guard let a = f.firstIndex(of: ">"), f.hasSuffix("</div>") else { return f }
        return String(f[f.index(after: a)..<f.index(f.endIndex, offsetBy: -6)])
            .replacingOccurrences(of: "<p style=\"margin:6px 0;\">", with: "<p style=\"margin:2px 0;\">")
    }

    static func table(_ header: [String], _ rows: [[String]], _ t: Theme) -> String {
        let cell = "border:1px solid \(t.border);padding:6px 10px;vertical-align:top;text-align:left;"
        var h = "<table style=\"border-collapse:collapse;margin:10px 0;font-size:13px;\"><thead><tr>"
        for c in header { h += "<th style=\"\(cell)background:\(t.headBG);font-weight:700;\">\(inline(c, t))</th>" }
        h += "</tr></thead><tbody>"
        for (i, r) in rows.enumerated() {
            h += "<tr\(i % 2 == 1 ? " style=\"background:\(t.subtle);\"" : "")>"
            for c in r { h += "<td style=\"\(cell)\">\(inline(c, t))</td>" }
            h += "</tr>"
        }
        return h + "</tbody></table>"
    }

    // MARK: inline

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func hex(_ c: RGBA) -> String {
        String(format: "#%02x%02x%02x", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    /// Inline Markdown + the allowed inline HTML → HTML. Tags are parsed (never passed through raw), so
    /// a note can only produce styled spans, not scripts or arbitrary markup.
    static func inline(_ src: String, _ t: Theme) -> String {
        // Inline code first, so nothing inside it is interpreted.
        var codes: [String] = []
        var s = src.replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
        if s.contains("`") {
            let re = try! NSRegularExpression(pattern: "`([^`]+)`")
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let r = Range(m.range, in: s), let b = Range(m.range(at: 1), in: s) else { continue }
                codes.append(String(s[b]))
                s.replaceSubrange(r, with: "\u{F8F0}\(codes.count - 1)\u{F8F1}")
            }
        }
        s = expandBadges(s, theme: t)
        let (marked, styles) = InlineHTML.mayContainMarkup(s) ? InlineHTML.mark(s) : (s, [])
        var h = esc(marked)
        // **bold**, *italic*, ~~strike~~, [text](url)
        h = h.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"__(.+?)__"#, with: "<b>$1</b>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"(?<![\*\w])\*(?!\s)(.+?)(?<!\s)\*(?!\*)"#, with: "<i>$1</i>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"~~(.+?)~~"#, with: "<s>$1</s>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)\s]+)\)"#, with: "<a href=\"$2\" style=\"color:\(t.link);\">$1</a>",
                                   options: .regularExpression)
        // Style markers → spans.
        var out = ""
        var stack: [Int] = []
        for c in h {
            if let i = InlineHTML.isOpen(c), i < styles.count {
                out += "<span style=\"\(css(styles[i], t))\">"; stack.append(i)
            } else if c == InlineHTML.close {
                if !stack.isEmpty { out += "</span>"; stack.removeLast() }
            } else { out.append(c) }
        }
        out += String(repeating: "</span>", count: stack.count)
        for (i, code) in codes.enumerated() {
            out = out.replacingOccurrences(of: "\u{F8F0}\(i)\u{F8F1}",
                with: "<code style=\"background:\(t.codeBG);padding:1px 5px;border-radius:4px;font-family:Menlo,Consolas,monospace;font-size:0.9em;\">\(esc(code))</code>")
        }
        return out
    }

    static func css(_ st: InlineStyle, _ t: Theme) -> String {
        var c = ""
        if let bg = st.background {
            c += "background:\(hex(bg));padding:0 2px;border-radius:3px;"
            // Text on a light highlight must stay dark, even in dark mode.
            if st.color == nil && bg.luminance > 0.5 { c += "color:#1f2328;" }
        }
        if var col = st.color {
            if t.dark && st.background == nil && col.luminance < 0.12 { col = RGBA(0.85, 0.87, 0.9) }   // keep it readable
            if !t.dark && col.luminance > 0.85 { col = RGBA(0.3, 0.3, 0.3) }
            c += "color:\(hex(col));"
        }
        if let px = st.size(base: 14) { c += "font-size:\(Int(px.rounded()))px;" }
        if st.bold { c += "font-weight:700;" }
        if st.italic { c += "font-style:italic;" }
        if st.underline && st.strike { c += "text-decoration:underline line-through;" }
        else if st.underline { c += "text-decoration:underline;" }
        else if st.strike { c += "text-decoration:line-through;" }
        return c
    }

    /// Clean plain text for the clipboard's text flavour: no Markdown symbols, no tags.
    public static func plainText(_ md: String) -> String {
        var out: [String] = []
        for raw in md.components(separatedBy: "\n") {
            var l = raw
            if let p = Provenance.text(of: l) { out.append("〔\(Provenance.display(p))〕"); continue }
            l = l.replacingOccurrences(of: #"^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^\s*>\s?\[![^\]]+\]\s*"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^(\s*)>\s?"#, with: "$1", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^(\s*)[-*+]\s+\[ \]\s+"#, with: "$1☐ ", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^(\s*)[-*+]\s+\[[xX]\]\s+"#, with: "$1☑ ", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^(\s*)[-*+]\s+"#, with: "$1• ", options: .regularExpression)
            if l.trimmingCharacters(in: .whitespaces).allSatisfy({ "|-: ".contains($0) }) && l.contains("-") && l.contains("|") { continue }
            l = l.replacingOccurrences(of: #"\{\{([^{}\n]{1,12})\}\}"#, with: "【$1】", options: .regularExpression)
            l = l.replacingOccurrences(of: "<br>", with: " ").replacingOccurrences(of: "&nbsp;", with: " ")
            l = l.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"\*\*|__|~~|=="#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)\s]+)\)"#, with: "$1（$2）", options: .regularExpression)
            if l.contains("|") && l.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                l = l.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).replacingOccurrences(of: " | ", with: "\t")
                    .replacingOccurrences(of: "|", with: "\t")
            }
            out.append(l)
        }
        return out.joined(separator: "\n")
    }
}
