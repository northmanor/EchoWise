import Foundation

public struct Suggestion: Codable, Hashable, Sendable {
    public var text: String
    public var reason: String
    public init(text: String, reason: String = "") { self.text = text; self.reason = reason }
}

/// One question in the correction popup. `terms` can hold several spellings that refer to the same
/// thing (e.g. Astra / Astro / ASTRO), so the user answers once for all of them.
public struct Suspect: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var terms: [String]
    public var kind: String
    public var occurrences: Int
    public var context: String
    public var suggestions: [Suggestion]
    public var confidence: String   // high | medium | low
    /// Start time (seconds) of the first transcript segment containing the term, for "play this part".
    public var audioStart: Double?

    public var primary: String { terms.first ?? "" }

    public init(terms: [String], kind: String = "", occurrences: Int = 0, context: String = "",
                suggestions: [Suggestion] = [], confidence: String = "medium", audioStart: Double? = nil) {
        self.id = UUID(); self.terms = terms; self.kind = kind; self.occurrences = occurrences
        self.context = context; self.suggestions = suggestions; self.confidence = confidence; self.audioStart = audioStart
    }
}

/// Raw item as returned by the LLM (see Prompts.detect).
struct RawSuspect: Decodable {
    var term: String
    var kind: String?
    var context: String?
    var suggestions: [Suggestion]?
    var confidence: String?
}

public enum SuspectFilter {
    /// Hard rules the app enforces regardless of what the model did:
    /// drop empty / already-decided / not-in-text terms and suggestions that merely echo the term,
    /// then merge spellings that point at each other into one question.
    public static func build(from raw: [RawSuspectLike], text: String, decided: Set<String>,
                             segments: [TranscriptSegment] = []) -> [Suspect] {
        var items: [Suspect] = []
        for r in raw {
            let term = r.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, !decided.contains(term), text.contains(term) else { continue }
            let sugs = r.suggestions.filter {
                let t = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return !t.isEmpty && t != term
            }
            guard !sugs.isEmpty else { continue }
            if items.contains(where: { $0.terms.contains(term) }) { continue }
            items.append(Suspect(terms: [term], kind: r.kind, occurrences: text.components(separatedBy: term).count - 1,
                                 context: r.context, suggestions: sugs, confidence: r.confidence,
                                 audioStart: SuspectFilter.estimateTime(of: term, in: segments)))
        }
        return merge(items)
    }

    /// Where in the audio the term is spoken: its segment's start plus the term's share of the segment's
    /// characters (speech is roughly uniform within one segment). Lets "play this part" start ~at the word
    /// instead of up to 30 s before it.
    public static func estimateTime(of term: String, in segments: [TranscriptSegment]) -> Double? {
        guard let seg = segments.first(where: { $0.text.contains(term) }), let r = seg.text.range(of: term) else { return nil }
        let total = max(seg.text.count, 1)
        let offset = seg.text.distance(from: seg.text.startIndex, to: r.lowerBound)
        return seg.start + (seg.end - seg.start) * Double(offset) / Double(total)
    }

    /// Union spellings when one item's suggestion is another item's term (case-insensitive),
    /// e.g. "Astra -> Astro" and "Astro -> Astra" become one question with both spellings.
    static func merge(_ items: [Suspect]) -> [Suspect] {
        var parent = Array(items.indices)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        let norm: (String) -> String = { $0.lowercased().replacingOccurrences(of: " ", with: "") }
        for i in items.indices {
            for j in items.indices where i != j {
                let ti = norm(items[i].primary), tj = norm(items[j].primary)
                if ti == tj || items[i].suggestions.contains(where: { norm($0.text) == tj }) {
                    parent[find(i)] = find(j)
                }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in items.indices { groups[find(i), default: []].append(i) }
        return groups.values.sorted { $0.min()! < $1.min()! }.map { idx in
            var base = items[idx[0]]
            for k in idx.dropFirst() {
                let o = items[k]
                base.terms += o.terms.filter { !base.terms.contains($0) }
                base.occurrences += o.occurrences
                for s in o.suggestions where !base.suggestions.contains(where: { $0.text == s.text }) { base.suggestions.append(s) }
            }
            // A merged spelling can appear as a suggestion too; keep it (the user may pick it as the canonical one).
            return base
        }
    }
}

/// Decoupled input type so tests and other providers can feed suspects without JSON.
public struct RawSuspectLike: Sendable {
    public var term: String
    public var kind: String
    public var context: String
    public var suggestions: [Suggestion]
    public var confidence: String
    public init(term: String, kind: String = "", context: String = "", suggestions: [Suggestion], confidence: String = "medium") {
        self.term = term; self.kind = kind; self.context = context; self.suggestions = suggestions; self.confidence = confidence
    }
}

public enum JSONExtract {
    /// Models sometimes wrap JSON in ``` fences or add prose; return the outermost JSON array/object.
    public static func body(_ text: String) -> String? {
        var t = text
        if let r = t.range(of: "```"), let end = t.range(of: "```", range: r.upperBound..<t.endIndex) {
            t = String(t[r.upperBound..<end.lowerBound])
            if t.hasPrefix("json") { t.removeFirst(4) }
        }
        guard let start = t.firstIndex(where: { $0 == "[" || $0 == "{" }) else { return nil }
        let close: Character = t[start] == "[" ? "]" : "}"
        guard let end = t.lastIndex(of: close), end > start else { return nil }
        return String(t[start...end])
    }

    /// Tolerant on purpose: models differ in how they shape the list (some gateways leave out `reason`,
    /// which made the strict decoder fail with 「未能读取数据，因为它的格式不正确」). Accepts a bare array or an
    /// object wrapping one ({"items": [...]}, {"suspects": [...]}), suggestions as objects or plain strings,
    /// missing optional fields, and numbers where text was asked for. Items without a term are skipped.
    /// Every complete top-level object of a (possibly truncated) JSON array, string- and escape-aware.
    static func completeObjects(in text: String) -> [Any] {
        guard let open = text.firstIndex(of: "[") else { return [] }
        var out: [Any] = [], depth = 0, inStr = false, esc = false, start: String.Index?
        var i = open
        while i < text.endIndex {
            let c = text[i]
            if inStr {
                if esc { esc = false } else if c == "\\" { esc = true } else if c == "\"" { inStr = false }
            } else if c == "\"" { inStr = true }
            else if c == "{" { if depth == 0 { start = i }; depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0, let s0 = start,
                   let o = try? JSONSerialization.jsonObject(with: Data(text[s0...i].utf8)) { out.append(o); start = nil }
            }
            i = text.index(after: i)
        }
        return out
    }

    public static func suspects(from text: String) throws -> [RawSuspectLike] {
        guard let body = body(text), let data = body.data(using: .utf8) else {
            throw PipelineError.badModelOutput(String(localized: "没有找到 JSON：\(text.prefix(160))"))
        }
        let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        // Cut off mid-list (the service's output limit): keep every complete {...} item before the cut.
        let salvaged = parsed == nil ? completeObjects(in: text) : []
        guard let json = parsed ?? (salvaged.isEmpty ? nil : salvaged) else {
            throw PipelineError.badModelOutput(String(localized: "模型返回的 JSON 不完整或有语法错误：\(body.prefix(160))"))
        }
        var list: [Any]
        if let a = json as? [Any] { list = a }
        else if let o = json as? [String: Any] {
            list = (o.values.first { $0 is [Any] } as? [Any]) ?? (o["term"] != nil ? [o] : [])
        } else { list = [] }
        if list.count == 1, let inner = list.first as? [Any] { list = inner }
        func str(_ v: Any?) -> String? {
            switch v {
            case let s as String: return s.trimmingCharacters(in: .whitespacesAndNewlines)
            case let n as NSNumber: return n.stringValue
            default: return nil
            }
        }
        return list.compactMap { item -> RawSuspectLike? in
            guard let d = item as? [String: Any], let term = str(d["term"] ?? d["word"] ?? d["original"]), !term.isEmpty else { return nil }
            var sugs: [Suggestion] = []
            let rawSugs = (d["suggestions"] as? [Any]) ?? (d["suggestion"].map { [$0] } ?? [])
            for x in rawSugs {
                if let t = str(x), !t.isEmpty { sugs.append(Suggestion(text: t)) }
                else if let o = x as? [String: Any], let t = str(o["text"] ?? o["value"] ?? o["suggestion"]), !t.isEmpty {
                    sugs.append(Suggestion(text: t, reason: str(o["reason"]) ?? ""))
                }
            }
            return RawSuspectLike(term: term, kind: str(d["kind"]) ?? "", context: str(d["context"]) ?? "",
                                  suggestions: sugs, confidence: (str(d["confidence"]) ?? "medium").lowercased())
        }
    }
}
