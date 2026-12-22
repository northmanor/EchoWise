import Foundation

/// A label you put on meetings. One shared list; a change shows on every meeting.
public struct MeetingTag: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Background colour, "#rrggbb" (white text on top).
    public var color: String
    public init(id: String = UUID().uuidString, name: String, color: String) { self.id = id; self.name = name; self.color = color }
}

public enum TagStore {
    /// Saturated enough for white text, distinct from each other.
    public static let palette = ["#1f6feb", "#1a7f37", "#bc4c00", "#cf222e", "#8250df", "#bf3989", "#0f766e", "#9a6700",
                                 "#57606a", "#0550ae", "#6639ba", "#b35900"]
    static var url: URL { AppPaths.root.appendingPathComponent("tags.json") }

    public static func load(from u: URL? = nil) -> [MeetingTag] {
        (try? JSONDecoder().decode([MeetingTag].self, from: Data(contentsOf: u ?? url))) ?? []
    }

    public static func save(_ tags: [MeetingTag], to u: URL? = nil) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(tags).write(to: u ?? url, options: .atomic)
    }

    /// The first palette colour no tag uses yet (cycling once all are taken), so every new tag looks different.
    public static func nextColor(after tags: [MeetingTag]) -> String {
        let used = Set(tags.map { $0.color.lowercased() })
        return palette.first { !used.contains($0) } ?? palette[tags.count % palette.count]
    }

    /// Case-insensitive: creating a tag that exists returns the existing one.
    public static func create(_ name: String, in tags: inout [MeetingTag]) -> MeetingTag? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if let t = tags.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) { return t }
        let t = MeetingTag(name: String(n.prefix(30)), color: nextColor(after: tags))
        tags.append(t)
        return t
    }
}

/// 置顶 (Pinned Meetings): newest pin first, at most `limit`.
public enum PinRules {
    public static let defaultLimit = 10
    public static func pinned(_ ms: [Meeting]) -> [Meeting] {
        ms.filter { $0.pinnedAt != nil }.sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
    }
    /// nil = may pin; otherwise why not.
    public static func refusal(pinnedCount: Int, limit: Int) -> String? {
        pinnedCount >= limit ? String(localized: "最多置顶 \(limit) 场会议。先取消置顶一场，或在 设置 →「纪要默认」→「左侧列表」里调大上限。") : nil
    }
}

/// 左侧列表: the newest meetings of a project stay visible; older ones fold under 「展开过往会议」.
public enum RecentSplit {
    /// `ms` newest first. Recent = within `days` days AND among the first `limit`; the rest is 过往会议.
    public static func split(_ ms: [Meeting], limit: Int, days: Int, now: Date = Date()) -> (recent: [Meeting], past: [Meeting]) {
        let cutoff = now.addingTimeInterval(-Double(max(1, days)) * 86400)
        var recent: [Meeting] = [], past: [Meeting] = []
        for m in ms.sorted(by: { $0.date > $1.date }) {
            if recent.count < max(1, limit), m.date >= cutoff || m.status == .recording || m.status == .paused { recent.append(m) } else { past.append(m) }
        }
        return (recent, past)
    }
}
