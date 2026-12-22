import Foundation

/// The other direction of `NoteHTML`: the HTML of a note edited in place (所见即所得) → the Markdown EchoWise keeps.
/// Understands what `NoteHTML.fragment` produces (cards, badges, tables, styled spans) plus what WebKit's editor
/// adds while typing (`<div>` lines, `<font>`, `<b>`, nested lists inside `<li>`).
public enum NoteHTMLReverse {
    public static func markdown(fromHTML html: String) -> String {
        let doc = "<html><head><meta charset=\"utf-8\"></head><body><div>\(html)</div></body></html>"
        guard let x = try? XMLDocument(xmlString: doc, options: [.documentTidyHTML]),
              let body = (try? x.nodes(forXPath: "//body"))?.first else { return plain(html) }
        var root: XMLNode = body
        // Unwrap single wrapper <div>s (our own wrapper and NoteHTML's font wrapper).
        while let kids = root.children?.filter({ !isBlankText($0) }), kids.count == 1, name(kids[0]) == "div", !isCard(kids[0]) {
            root = kids[0]
        }
        let out = blocks(root.children ?? []).joined(separator: "\n\n")
        return out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: blocks

    static let blockNames: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "table", "blockquote", "pre", "hr"]

    static func blocks(_ nodes: [XMLNode]) -> [String] {
        var out: [String] = []
        var inlineRun: [XMLNode] = []
        func flushInline() {
            let t = inline(inlineRun, inCell: false).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(t) }
            inlineRun = []
        }
        for n in nodes {
            let tag = name(n)
            guard n.kind == .element, blockNames.contains(tag) else {
                if tag == "br" { flushInline() } else { inlineRun.append(n) }
                continue
            }
            flushInline()
            if let b = block(n), !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(b) }
        }
        flushInline()
        return out
    }

    static func block(_ n: XMLNode) -> String? {
        let tag = name(n)
        let kids = n.children ?? []
        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let t = inline(kids, inCell: true).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : String(repeating: "#", count: Int(String(tag.last!))!) + " " + t
        case "p":
            return inline(kids, inCell: false).trimmingCharacters(in: .whitespacesAndNewlines)
        case "div":
            if isCard(n) { return card(n) }
            if kids.contains(where: { blockNames.contains(name($0)) }) { return blocks(kids).joined(separator: "\n\n") }
            return inline(kids, inCell: false).trimmingCharacters(in: .whitespacesAndNewlines)
        case "ul", "ol":
            return list(n, depth: 0).joined(separator: "\n")
        case "table":
            return table(n)
        case "blockquote":
            return prefixed(blocks(kids).joined(separator: "\n\n"), first: nil)
        case "pre":
            return "```\n" + (n.stringValue ?? "").trimmingCharacters(in: .newlines) + "\n```"
        case "hr":
            return "---"
        default:
            return nil
        }
    }

    /// Callout card: `<div style="…border-left:4px solid…;border-radius:6px…"><div style="font-weight:700…">💡 结论</div>…</div>`
    static func isCard(_ n: XMLNode) -> Bool {
        guard name(n) == "div" else { return false }
        let st = style(n)
        guard st.contains("border-left:4pxsolid"), st.contains("border-radius:6px"),
              let first = n.children?.first(where: { !isBlankText($0) }), name(first) == "div" else { return false }
        return style(first).contains("font-weight:700")
    }

    /// "💡 结论" → "结论", "ℹ️ 说明" → "NOTE" (whatever NoteHTML renders back to the same card).
    static let calloutNames: [String: String] = {
        var m: [String: String] = [:]
        for (key, v) in NoteHTML.calloutTones {
            let label = "\(v.icon) \(v.title)"
            if m[label] == nil || key == v.title { m[label] = key }
        }
        return m
    }()

    static func card(_ n: XMLNode) -> String {
        var kids = (n.children ?? []).filter { !isBlankText($0) }
        let title = (kids.removeFirst().stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = calloutNames[title] ?? (title.split(separator: " ", maxSplits: 1).last.map(String.init) ?? title)
        return prefixed(blocks(kids).joined(separator: "\n\n"), first: "[!\(key)]")
    }

    static func prefixed(_ body: String, first: String?) -> String {
        var lines = body.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
        if let f = first { lines.insert("> " + f, at: 0) }
        return lines.joined(separator: "\n")
    }

    static func list(_ n: XMLNode, depth: Int) -> [String] {
        let ordered = name(n) == "ol"
        var out: [String] = []
        var i = 0
        let pad = String(repeating: "  ", count: depth)
        for c in n.children ?? [] {
            switch name(c) {
            case "li":
                let kids = c.children ?? []
                let own = kids.filter { !["ul", "ol"].contains(name($0)) }
                var text = inline(own, inCell: true).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {   // a wrapper item holding only a nested list (HTML tidy adds these)
                    for sub in kids where ["ul", "ol"].contains(name(sub)) { out += list(sub, depth: depth + 1) }
                    continue
                }
                i += 1
                if text.hasPrefix("☐") { text = "[ ] " + text.dropFirst().trimmingCharacters(in: .whitespaces) }
                else if text.hasPrefix("☑") { text = "[x] " + text.dropFirst().trimmingCharacters(in: .whitespaces) }
                out.append(pad + (ordered ? "\(i). " : "- ") + text)
                for sub in kids where ["ul", "ol"].contains(name(sub)) { out += list(sub, depth: depth + 1) }
            case "ul", "ol":
                out += list(c, depth: depth + 1)
            default:
                let t = inline([c], inCell: true).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { i += 1; out.append(pad + (ordered ? "\(i). " : "- ") + t) }
            }
        }
        return out
    }

    static func table(_ n: XMLNode) -> String? {
        let rows = ((try? n.nodes(forXPath: ".//tr")) ?? []).map { tr in
            (tr.children ?? []).filter { ["td", "th"].contains(name($0)) }
                .map { inline($0.children ?? [], inCell: true).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "|", with: "｜") }
        }.filter { !$0.isEmpty }
        guard let header = rows.first else { return nil }
        let w = rows.map(\.count).max() ?? header.count
        func line(_ r: [String]) -> String { "| " + (r + Array(repeating: "", count: max(0, w - r.count))).joined(separator: " | ") + " |" }
        return ([line(header), "| " + Array(repeating: "---", count: w).joined(separator: " | ") + " |"] + rows.dropFirst().map(line))
            .joined(separator: "\n")
    }

    // MARK: inline

    static func inline(_ nodes: [XMLNode], inCell: Bool) -> String {
        nodes.map { inline($0, inCell: inCell) }.joined()
    }

    static func wrap(_ s: String, _ mark: String, _ close: String? = nil) -> String {
        let core = s.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return s }
        let lead = s.prefix { $0 == " " }, trail = String(s.reversed().prefix { $0 == " " })
        return lead + mark + core + (close ?? mark) + trail
    }

    static func inline(_ n: XMLNode, inCell: Bool) -> String {
        if n.kind == .text {
            return (n.stringValue ?? "").replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        guard n.kind == .element else { return "" }
        let kids = n.children ?? []
        let inner = { inline(kids, inCell: inCell) }
        switch name(n) {
        case "br": return inCell ? "<br>" : "\n"
        case "b", "strong": return wrap(inner(), "**")
        case "i", "em": return wrap(inner(), "*")
        case "s", "strike", "del": return wrap(inner(), "~~")
        case "u": return wrap(inner(), "<u>", "</u>")
        case "mark": return wrap(inner(), "==")
        case "code": return "`" + (n.stringValue ?? "") + "`"
        case "a":
            let href = (n as? XMLElement)?.attribute(forName: "href")?.stringValue ?? ""
            let t = inner()
            return href.hasPrefix("http") ? "[\(t)](\(href))" : t
        case "span", "font":
            let st = style(n)
            if st.contains("font-size:12px"), st.contains("background"), st.contains("font-weight:600") || st.contains("font-weight:700") {
                let w = (n.stringValue ?? "").replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespaces)
                return w.isEmpty ? "" : "{{\(w)}}"
            }
            var css = keptCSS(rawStyle(n))
            if name(n) == "font", let c = (n as? XMLElement)?.attribute(forName: "color")?.stringValue { css += "color:\(c);" }
            let t = inner()
            return css.isEmpty || t.trimmingCharacters(in: .whitespaces).isEmpty ? t : "<span style=\"\(css)\">\(t)</span>"
        case "div", "p":   // a line the editor created inside a list item or cell
            let t = inner()
            return inCell ? t + "<br>" : t + "\n"
        case "img", "script", "style": return ""
        default: return inner()
        }
    }

    /// Only what InlineHTML understands survives; layout properties (padding, radius…) are dropped.
    static func keptCSS(_ st: String) -> String {
        let keep: Set<String> = ["color", "background", "background-color", "font-size", "font-weight", "font-style", "text-decoration"]
        return st.split(separator: ";").compactMap { decl -> String? in
            let p = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard p.count == 2, keep.contains(p[0]), !p[1].isEmpty else { return nil }
            if p[0] == "font-weight", !["bold", "700", "800", "900"].contains(p[1]) { return nil }
            if p[0] == "font-style", p[1] != "italic" { return nil }
            return "\(p[0] == "background-color" ? "background" : p[0]):\(p[1]);"
        }.joined()
    }

    // MARK: helpers

    static func name(_ n: XMLNode) -> String { n.kind == .element ? (n.name ?? "").lowercased() : "" }
    static func style(_ n: XMLNode) -> String {
        ((n as? XMLElement)?.attribute(forName: "style")?.stringValue ?? "").lowercased().replacingOccurrences(of: " ", with: "")
    }
    static func rawStyle(_ n: XMLNode) -> String { ((n as? XMLElement)?.attribute(forName: "style")?.stringValue ?? "").lowercased() }
    static func isBlankText(_ n: XMLNode) -> Bool { n.kind == .text && (n.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: #"<br\s*/?>|</p>|</div>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }
}
