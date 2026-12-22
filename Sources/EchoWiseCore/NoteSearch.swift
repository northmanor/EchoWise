import Foundation

/// 搜索会议：fuzzy keyword search over the notes (会议纪要完整版, plus its translation so an English keyword finds a
/// Chinese meeting and vice versa). Chinese and English, typos tolerated, ranked by relevance.
public enum NoteSearch {
    public struct Document: Sendable {
        public var id: String
        public var title: String
        public var texts: [String]          // original note, translation …
        public init(id: String, title: String, texts: [String]) { self.id = id; self.title = title; self.texts = texts }
    }

    public struct Hit: Sendable, Identifiable {
        public var id: String
        public var score: Double
        public var snippet: String
        /// Words to highlight in the snippet (what actually matched, so a fuzzy match is visible too).
        public var matched: [String]
    }

    /// Lower-case, half-width; Markdown symbols and tags dropped (plain text, line structure kept).
    static func normalize(_ s: String) -> String {
        (s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s).lowercased()
    }

    static func isCJK(_ c: Character) -> Bool { c.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } }

    /// "Apollo 热食预测, order ahead" → ["apollo", "热食预测", "order", "ahead"]
    public static func terms(_ q: String) -> [String] {
        normalize(q).components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、;；。.!?！？\"'“”‘’()（）")))
            .filter { !$0.isEmpty }
    }

    static func count(_ needle: String, in hay: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var n = 0, r = hay.startIndex..<hay.endIndex
        while let f = hay.range(of: needle, range: r) { n += 1; r = f.upperBound..<hay.endIndex; if n >= 50 { break } }
        return n
    }

    static func bigrams(_ s: String) -> [String] {
        let a = Array(s)
        return a.count < 2 ? [s] : (0..<(a.count - 1)).map { String(a[$0...$0 + 1]) }
    }

    static func distance(_ a: [Character], _ b: [Character], max k: Int) -> Int {
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        if abs(a.count - b.count) > k { return k + 1 }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1)
            cur[0] = i
            var rowMin = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > k { return k + 1 }
            prev = cur
        }
        return prev[b.count]
    }

    /// How well one term matches a text: (score, the surface strings that matched).
    static func match(_ term: String, in text: String, words: [String]) -> (Double, [String]) {
        let exact = count(term, in: text)
        if exact > 0 { return (3 * (1 + log(Double(exact))), [term]) }
        if term.contains(where: isCJK) {
            // Chinese: share of the term's character pairs found in the text (热食预测 ~ 热食的预测).
            let bs = bigrams(term)
            let found = bs.filter { text.contains($0) }
            let ratio = Double(found.count) / Double(bs.count)
            return ratio >= 0.5 ? (2 * ratio, found) : (0, [])
        }
        // English / numbers: a word within 1 (≥ 4 letters) or 2 (≥ 8 letters) edits, or a word starting with it.
        guard term.count >= 3 else { return (0, []) }
        let k = term.count >= 8 ? 2 : (term.count >= 4 ? 1 : 0)
        let t = Array(term)
        var hits: [String] = []
        for w in words where w.count >= 3 {
            if w.hasPrefix(term) || (k > 0 && distance(Array(w), t, max: k) <= k) { hits.append(w); if hits.count >= 20 { break } }
        }
        guard !hits.isEmpty else { return (0, []) }
        return (1.6 * (1 + log(Double(hits.count))), Array(Set(hits)))
    }

    public static func search(_ query: String, in docs: [Document], limit: Int = 50) -> [Hit] {
        let ts = terms(query)
        guard !ts.isEmpty else { return [] }
        let phrase = normalize(query).trimmingCharacters(in: .whitespacesAndNewlines)
        var hits: [Hit] = []
        for d in docs {
            let title = normalize(d.title)
            var best: (score: Double, text: String, matched: [String])? = nil
            for raw in d.texts where !raw.isEmpty {
                let text = normalize(NoteHTML.plainText(Provenance.strip(raw)))
                let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
                var score = 0.0, matched: [String] = [], termsHit = 0
                for t in ts {
                    let (s, m) = match(t, in: text, words: words)
                    let titleBonus = title.contains(t) ? 2.5 : 0
                    if s > 0 || titleBonus > 0 { termsHit += 1 }
                    score += s + titleBonus
                    matched += m
                }
                guard termsHit > 0 else { continue }
                if ts.count > 1, phrase.count >= 3, text.contains(phrase) { score += 5 }
                score *= Double(termsHit) / Double(ts.count)   // every keyword found ranks above some of them
                if score > (best?.score ?? 0) { best = (score, raw, matched) }
            }
            if let b = best, b.score >= 1 {
                hits.append(Hit(id: d.id, score: b.score, snippet: snippet(b.text, matched: b.matched), matched: b.matched))
            }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// The line (or 2) with the most matches, cut to about 160 characters around the first match.
    public static func snippet(_ raw: String, matched: [String], width: Int = 160) -> String {
        let lines = NoteHTML.plainText(Provenance.strip(raw)).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("〔") }
        guard !lines.isEmpty else { return "" }
        let keys = matched.map(normalize)
        func hits(_ l: String) -> Int { let n = normalize(l); return keys.reduce(0) { $0 + count($1, in: n) } }
        // Prefer content lines over headings that merely repeat the keyword.
        let scored = lines.enumerated().map { ($0.offset, hits($0.element) * 10 + min($0.element.count, 120) / 20) }
        let bestIdx = scored.max { $0.1 < $1.1 }?.0 ?? 0
        var text = lines[bestIdx]
        if text.count < 60, bestIdx + 1 < lines.count { text += "　" + lines[bestIdx + 1] }
        let n = normalize(text)
        if text.count > width, let first = keys.compactMap({ n.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            let pos = n.distance(from: n.startIndex, to: first.lowerBound)
            let start = max(0, pos - width / 3)
            let a = text.index(text.startIndex, offsetBy: start)
            let b = text.index(a, offsetBy: min(width, text.distance(from: a, to: text.endIndex)))
            return (start > 0 ? "…" : "") + text[a..<b] + (b < text.endIndex ? "…" : "")
        }
        return text.count > width ? String(text.prefix(width)) + "…" : text
    }
}
