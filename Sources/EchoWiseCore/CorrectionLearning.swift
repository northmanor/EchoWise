import Foundation

// MARK: - 自动纠错后的复核

/// One item of the post-auto-correction review: what the model flagged and what the automatic pass did with it.
public struct ReviewItem: Codable, Hashable, Sendable {
    public var suspect: Suspect
    /// The suggestion the automatic pass already applied (high confidence); nil = left as transcribed.
    public var autoChosen: String?
    public init(suspect: Suspect, autoChosen: String? = nil) { self.suspect = suspect; self.autoChosen = autoChosen }
}

/// Saved as review.json next to suspects.json: the person reviews it later, without blocking the chain.
public struct ReviewQueue: Codable, Sendable {
    public var created: Date
    public var items: [ReviewItem]
    public init(items: [ReviewItem], created: Date = Date()) { self.items = items; self.created = created }
    /// Items the automatic pass did not dare to change (medium / low confidence): these need a person.
    public var lowConfidenceCount: Int { items.filter { $0.autoChosen == nil }.count }
    public var autoAppliedCount: Int { items.filter { $0.autoChosen != nil }.count }
    /// suspect id -> applied suggestion, for the review sheet.
    public var autoApplied: [UUID: String] {
        Dictionary(items.compactMap { i in i.autoChosen.map { (i.suspect.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }
}

public enum AutoCorrection {
    /// High confidence with a suggestion = applied automatically; everything else waits for a person.
    public static func isAutoApplicable(_ s: Suspect) -> Bool { s.confidence == "high" && s.suggestions.first != nil }

    /// Decision records of the automatic pass. They are applied to the text but never learned
    /// (`remember == false`): only a person's answers grow the glossary.
    public static func autoRecords(_ items: [Suspect], meetingID: String) -> [DecisionRecord] {
        items.filter(isAutoApplicable).flatMap { s in
            Corrections.records(for: s, option: .suggestion, chosen: s.suggestions.first?.text, remember: false,
                                pack: Glossary.defaultPack, meetingID: meetingID)
        }
    }

    /// Low-confidence items first (they are what the person must look at), auto-applied ones after them.
    public static func queue(_ items: [Suspect], now: Date = Date()) -> ReviewQueue {
        let low = items.filter { !isAutoApplicable($0) }.map { ReviewItem(suspect: $0) }
        let auto = items.filter(isAutoApplicable).map { ReviewItem(suspect: $0, autoChosen: $0.suggestions.first?.text) }
        return ReviewQueue(items: low + auto, created: now)
    }
}

/// Per-meeting numbers of the correction step, so 纠错词库 can show whether manual work is going down.
public struct CorrectionStats: Codable, Hashable, Sendable {
    /// Replacements made by the glossary before the model was asked (learned corrections at work).
    public var glossaryFixes: Int = 0
    /// Suspicious terms the model still flagged.
    public var found: Int = 0
    public var autoApplied: Int = 0
    /// Low-confidence items left for a person.
    public var needReview: Int = 0
    /// Items a person answered (popup or review), and how many of them differ from what the machine did.
    public var reviewed: Int?
    public var changedByUser: Int?
    public var time: Date = Date()
    public init(glossaryFixes: Int = 0, found: Int = 0, autoApplied: Int = 0, needReview: Int = 0, time: Date = Date()) {
        self.glossaryFixes = glossaryFixes; self.found = found; self.autoApplied = autoApplied
        self.needReview = needReview; self.time = time
    }
}

// MARK: - 从手动编辑中学习

/// A spelling fix found in a person's own edit of the notes, waiting for one click to enter the glossary.
public struct LearnCandidate: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var original: String
    public var corrected: String
    public var meetingID: String
    public var context: String
    public var time: Date
    public init(original: String, corrected: String, meetingID: String, context: String = "", time: Date = Date()) {
        self.id = UUID(); self.original = original; self.corrected = corrected
        self.meetingID = meetingID; self.context = context; self.time = time
    }
    public var key: String { original + "→" + corrected }
}

public enum EditLearner {
    public struct Change: Equatable, Sendable { public var original: String; public var corrected: String; public var context: String }

    /// Term-sized replacements between two versions of a text. Only spans that also occur in the transcript
    /// (so they came from speech recognition, not from the notes' own wording) are returned.
    public static func changes(old: String, new: String, transcript: String, maxLength: Int = 24) -> [Change] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        var out: [Change] = []
        for (ol, nl) in pairedChangedLines(a, b) {
            for (o, n) in replacements(tokens(ol), tokens(nl)) {
                let o2 = o.trimmingCharacters(in: .whitespaces), n2 = n.trimmingCharacters(in: .whitespaces)
                guard o2 != n2, isTermLike(o2), isTermLike(n2), o2.count <= maxLength, n2.count <= maxLength,
                      transcript.contains(o2) else { continue }
                if out.contains(where: { $0.original == o2 && $0.corrected == n2 }) { continue }
                let ctx = nl.trimmingCharacters(in: .whitespaces)
                out.append(Change(original: o2, corrected: n2, context: ctx.count > 40 ? String(ctx.prefix(40)) + "…" : ctx))
            }
        }
        return out
    }

    /// At least two characters and at least one letter / digit / CJK character (a single-character swap
    /// like 的→地 is grammar, not a recognition error, and would be dangerous to replace everywhere).
    static func isTermLike(_ s: String) -> Bool {
        s.count >= 2 && s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// Latin words and numbers stay whole; every other character is its own token.
    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var word = ""
        for ch in s {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { word.append(ch); continue }
            if !word.isEmpty { out.append(word); word = "" }
            out.append(String(ch))
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    /// Indices pairs of the longest common subsequence.
    static func lcs<T: Equatable>(_ a: [T], _ b: [T]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0, n * m <= 4_000_000 else { return [] }
        var dp = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var i = 0, j = 0, pairs: [(Int, Int)] = []
        while i < n && j < m {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }

    /// Gaps between matched items: (removed, added) runs.
    static func gaps<T: Equatable>(_ a: [T], _ b: [T]) -> [(ArraySlice<T>, ArraySlice<T>)] {
        var out: [(ArraySlice<T>, ArraySlice<T>)] = []
        var pi = 0, pj = 0
        for (i, j) in lcs(a, b) + [(a.count, b.count)] {
            if i > pi || j > pj { out.append((a[pi..<i], b[pj..<j])) }
            pi = i + 1; pj = j + 1
        }
        return out
    }

    /// Changed lines paired in order with a similar added line (a line rewritten in place, at least half of
    /// its characters kept); wholly new or deleted lines are ignored.
    static func pairedChangedLines(_ a: [String], _ b: [String]) -> [(String, String)] {
        gaps(a, b).flatMap { r, ad -> [(String, String)] in
            var out: [(String, String)] = []
            var next = ad.startIndex
            for ol in r {
                let o = Array(ol)
                guard !o.isEmpty else { continue }
                var j = next
                while j < ad.endIndex {
                    let n = Array(ad[j])
                    if Double(lcs(o, n).count) >= 0.5 * Double(max(o.count, n.count)) { break }
                    j += 1
                }
                if j < ad.endIndex { out.append((ol, ad[j])); next = j + 1 }
            }
            return out
        }
    }

    static func replacements(_ a: [String], _ b: [String]) -> [(String, String)] {
        gaps(a, b).compactMap { r, ad in r.isEmpty || ad.isEmpty ? nil : (r.joined(), ad.joined()) }
    }
}

// MARK: - glossary hooks

extension Glossary {
    /// Learned "misheard → correct" pairs, most used first: shown to the model as examples so it recognises
    /// new variants of the same mistakes.
    public func promptExamples(limit: Int = 60) -> [String] {
        terms.filter { $0.decision == .replace && isEnabled($0.pack) && !$0.variants.isEmpty }
            .sorted { $0.hits != $1.hits ? $0.hits > $1.hits : $0.updated > $1.updated }
            .prefix(limit)
            .map { "\($0.variants.joined(separator: "/")) → \($0.canonical)" }
    }

    /// Add candidates from an edit; pairs already in the glossary or dismissed before are dropped.
    @discardableResult
    public mutating func addCandidates(_ cs: [LearnCandidate]) -> Int {
        var list = candidates ?? []
        let dismissed = Set(dismissedCandidates ?? [])
        var added = 0
        for c in cs {
            if dismissed.contains(c.key) || list.contains(where: { $0.key == c.key }) { continue }
            if terms.contains(where: { $0.decision == .replace && $0.canonical == c.corrected && $0.variants.contains(c.original) }) { continue }
            list.append(c); added += 1
        }
        candidates = list
        return added
    }

    public mutating func acceptCandidate(_ id: UUID, pack: String = Glossary.defaultPack, now: Date = Date()) {
        guard let c = candidates?.first(where: { $0.id == id }) else { return }
        record(DecisionRecord(meetingID: c.meetingID, original: c.original, chosen: c.corrected, option: .custom,
                              pack: pack, context: c.context, time: now, source: TermSource.edit), now: now)
        candidates?.removeAll { $0.id == id }
    }

    public mutating func dismissCandidate(_ id: UUID) {
        guard let c = candidates?.first(where: { $0.id == id }) else { return }
        candidates?.removeAll { $0.id == id }
        dismissedCandidates = (dismissedCandidates ?? []) + [c.key]
    }
}

/// Where a glossary entry was learned from (shown in 纠错词库).
/// Stored Chinese values (suspect kinds, glossary sources / packs) shown in the interface language.
public enum StoredLabel {
    public static func display(_ s: String) -> String {
        switch s {
        case "人名": return String(localized: "人名")
        case "系统/产品": return String(localized: "系统/产品")
        case "英文缩写": return String(localized: "英文缩写")
        case "术语": return String(localized: "术语")
        case "数字": return String(localized: "数字")
        case "其他": return String(localized: "其他")
        case "纠错确认": return String(localized: "纠错确认")
        case "自动纠错复核": return String(localized: "自动纠错复核")
        case "手动编辑": return String(localized: "手动编辑")
        case "默认": return String(localized: "默认")
        default: return s
        }
    }
}

public enum TermSource {
    public static let popup = "纠错确认"
    public static let review = "自动纠错复核"
    public static let edit = "手动编辑"
}
