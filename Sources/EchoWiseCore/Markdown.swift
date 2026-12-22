import Foundation

/// Block-level Markdown model for in-app rendering of notes (headings, lists, quotes, code, tables, rules).
/// Inline styling (bold, italic, code, links) is left as Markdown text for AttributedString to render.
public enum MDBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(indent: Int, text: String, checked: Bool?)   // checked: nil = plain bullet, true/false = task item
    case numbered(indent: Int, number: String, text: String)
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule
}

public enum MarkdownBlocks {
    public static func parse(_ md: String) -> [MDBlock] {
        var out: [MDBlock] = []
        var para: [String] = []
        var quote: [String] = []
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0

        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        func indentOf(_ s: String) -> Int {
            let spaces = s.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            return spaces / 2
        }
        func cells(_ s: String) -> [String] {
            var t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func isTableSeparator(_ s: String) -> Bool {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            // fenced code
            if line.hasPrefix("```") {
                flush()
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { body.append(lines[i]); i += 1 }
                out.append(.code(body.joined(separator: "\n")))
                i += 1; continue
            }
            if line.isEmpty { flush(); i += 1; continue }

            // table: header row followed by a |---| separator
            if line.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flush()
                let header = cells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    var r = cells(lines[i])
                    if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
                    rows.append(Array(r.prefix(header.count)))
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }

            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = line[r].filter { $0 == "#" }.count
                out.append(.heading(level: level, text: String(line[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " #"))))
            } else if line.range(of: #"^(\*\s*\*\s*\*|-\s*-\s*-|_\s*_\s*_)[\s*\-_]*$"#, options: .regularExpression) != nil {
                flush(); out.append(.rule)
            } else if line.hasPrefix(">") {
                if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else if let r = line.range(of: #"^[-*+]\s+"#, options: .regularExpression) {
                flush()
                var text = String(line[r.upperBound...])
                var checked: Bool?
                if text.hasPrefix("[ ] ") { checked = false; text.removeFirst(4) }
                else if text.lowercased().hasPrefix("[x] ") { checked = true; text.removeFirst(4) }
                out.append(.bullet(indent: indentOf(raw), text: text, checked: checked))
            } else if let r = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                flush()
                let num = String(line[r]).trimmingCharacters(in: .whitespaces)
                out.append(.numbered(indent: indentOf(raw), number: String(num.dropLast()) + ".", text: String(line[r.upperBound...])))
            } else {
                if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
                para.append(line)
            }
            i += 1
        }
        flush()
        return out
    }
}
