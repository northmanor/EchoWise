import Foundation

/// What the user decided about a spelling.
public enum TermDecision: String, Codable, Sendable {
    case replace   // variants -> canonical
    case keep      // the spelling is correct as transcribed; never ask again
}

/// A group of terms (e.g. "全局", "项目 A"). Each meeting can enable/disable packs.
public struct GlossaryPack: Codable, Hashable, Sendable {
    public var name: String
    public var enabled: Bool
    public init(name: String, enabled: Bool = true) { self.name = name; self.enabled = enabled }
}

public struct TermEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var canonical: String
    public var variants: [String]
    public var decision: TermDecision
    public var pack: String
    public var kind: String
    public var hits: Int
    public var created: Date
    public var updated: Date
    /// Where it was learned (TermSource: 纠错确认 / 自动纠错复核 / 手动编辑); nil = before 0.2.41.
    public var source: String?
    /// Meeting it was last confirmed in.
    public var lastMeetingID: String?

    public init(canonical: String, variants: [String] = [], decision: TermDecision, pack: String,
                kind: String = "", hits: Int = 0, now: Date = Date(), source: String? = nil, meetingID: String? = nil) {
        self.id = UUID(); self.canonical = canonical; self.variants = variants; self.decision = decision
        self.pack = pack; self.kind = kind; self.hits = hits; self.created = now; self.updated = now
        self.source = source; self.lastMeetingID = meetingID
    }
}

/// One row of the per-meeting decision history (also used to undo).
public struct DecisionRecord: Codable, Identifiable, Hashable, Sendable {
    public enum Option: String, Codable, Sendable { case suggestion, keep, custom, skip }
    public var id: UUID
    public var meetingID: String
    public var original: String
    public var chosen: String?
    public var option: Option
    public var remember: Bool
    public var pack: String
    public var kind: String
    public var context: String
    public var time: Date
    /// TermSource of the answer (nil = 纠错确认).
    public var source: String?

    public init(meetingID: String, original: String, chosen: String?, option: Option, remember: Bool = true,
                pack: String = Glossary.defaultPack, kind: String = "", context: String = "", time: Date = Date(),
                source: String? = nil) {
        self.id = UUID(); self.meetingID = meetingID; self.original = original; self.chosen = chosen
        self.option = option; self.remember = remember; self.pack = pack; self.kind = kind
        self.context = context; self.time = time; self.source = source
    }
}

/// The correction dictionary: deterministic replacement + "already decided" memory.
public struct Glossary: Codable, Sendable {
    public static let defaultPack = "默认"
    public var version = 1
    public var packs: [GlossaryPack] = [GlossaryPack(name: Glossary.defaultPack)]
    public var terms: [TermEntry] = []
    /// Spelling fixes found in manual edits of the notes, waiting for one click (纠错词库 → 待加入).
    public var candidates: [LearnCandidate]?
    /// "original→corrected" pairs the user declined: never suggested again.
    public var dismissedCandidates: [String]?
    /// Per-meeting numbers of the correction step (newest last, capped), for the 纠错词库 trend.
    public var stats: [String: CorrectionStats]?

    public init() {}

    /// Keep the trend readable and the file small.
    public mutating func recordStats(_ meetingID: String, _ update: (inout CorrectionStats) -> Void) {
        var all = stats ?? [:]
        var s = all[meetingID] ?? CorrectionStats()
        update(&s)
        all[meetingID] = s
        if all.count > 200 {
            for (k, _) in all.sorted(by: { $0.value.time < $1.value.time }).prefix(all.count - 200) { all[k] = nil }
        }
        stats = all
    }

    func isEnabled(_ pack: String) -> Bool { packs.first { $0.name == pack }?.enabled ?? true }

    /// Every spelling that already has a decision (replace OR keep): never ask about it again.
    public var decidedSurfaces: Set<String> {
        var s = Set<String>()
        for t in terms where isEnabled(t.pack) { s.insert(t.canonical); t.variants.forEach { s.insert($0) } }
        return s
    }

    /// Canonical terms, most used first -- fed to whisper as an initial prompt.
    public func promptTerms(limit: Int = 40) -> [String] {
        terms.filter { isEnabled($0.pack) }.sorted { $0.hits > $1.hits }.prefix(limit).map(\.canonical)
    }

    /// Replace confirmed variants with their canonical form, longest variant first so that a
    /// shorter variant cannot break a longer one. Returns the text and per-variant hit counts.
    public func apply(to text: String) -> (text: String, hits: [(variant: String, canonical: String, count: Int)]) {
        let pairs = terms.filter { $0.decision == .replace && isEnabled($0.pack) }
            .flatMap { t in t.variants.filter { !$0.isEmpty && $0 != t.canonical }.map { ($0, t.canonical) } }
            .sorted { $0.0.count > $1.0.count }
        var out = text
        var hits: [(String, String, Int)] = []
        for (variant, canonical) in pairs {
            let n = out.components(separatedBy: variant).count - 1
            if n > 0 { out = out.replacingOccurrences(of: variant, with: canonical); hits.append((variant, canonical, n)) }
        }
        return (out, hits.map { (variant: $0.0, canonical: $0.1, count: $0.2) })
    }

    /// Fold one popup answer into the glossary. `skip` and `remember == false` leave it untouched.
    public mutating func record(_ d: DecisionRecord, now: Date = Date()) {
        guard d.option != .skip, d.remember else { return }
        let isReplace = (d.option == .suggestion || d.option == .custom) && (d.chosen ?? d.original) != d.original
        let canonical = isReplace ? (d.chosen ?? d.original) : d.original
        if !packs.contains(where: { $0.name == d.pack }) { packs.append(GlossaryPack(name: d.pack)) }
        if let i = terms.firstIndex(where: { $0.canonical == canonical && $0.pack == d.pack }) {
            if isReplace, !terms[i].variants.contains(d.original) { terms[i].variants.append(d.original) }
            if isReplace { terms[i].decision = .replace }
            terms[i].hits += 1
            terms[i].updated = now
            terms[i].lastMeetingID = d.meetingID
            if terms[i].source == nil { terms[i].source = d.source ?? TermSource.popup }
        } else {
            terms.append(TermEntry(canonical: canonical, variants: isReplace ? [d.original] : [],
                                   decision: isReplace ? .replace : .keep, pack: d.pack, kind: d.kind, hits: 1, now: now,
                                   source: d.source ?? TermSource.popup, meetingID: d.meetingID))
        }
        // A person confirmed it: a pending candidate for the same fix is no longer needed.
        if isReplace { candidates?.removeAll { $0.original == d.original && $0.corrected == canonical } }
        // A spelling that is now a variant of X must not also stand as a "keep" entry elsewhere.
        if isReplace { terms.removeAll { $0.decision == .keep && $0.canonical == d.original && $0.pack == d.pack } }
    }

    // MARK: import / export (share packs between users)
    public func exportJSON() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    public static func importJSON(_ data: Data) throws -> Glossary {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(Glossary.self, from: data)
    }

    /// Merge another glossary in (imported pack). Existing entries win on conflict; variants are unioned.
    public mutating func merge(_ other: Glossary) {
        for p in other.packs where !packs.contains(where: { $0.name == p.name }) { packs.append(p) }
        for t in other.terms {
            if let i = terms.firstIndex(where: { $0.canonical == t.canonical && $0.pack == t.pack }) {
                for v in t.variants where !terms[i].variants.contains(v) { terms[i].variants.append(v) }
            } else { terms.append(t) }
        }
    }
}
