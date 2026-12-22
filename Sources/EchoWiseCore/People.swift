import Foundation

/// Who you are, and how speech recognition tends to mishear your name (设置 → 纪要默认 → 人名识别).
public struct SelfName: Codable, Equatable, Sendable {
    public var name: String
    public var aliases: [String]
    public init(name: String = "", aliases: [String] = SelfName.defaultAliases) { self.name = name; self.aliases = aliases }
    public static let defaultAliases: [String] = []
    /// "Alec, Alix、Alek" → ["Alec", "Alix", "Alek"]
    public static func parse(_ s: String) -> [String] {
        s.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Names for the prompts: the Teams invite list is the authoritative spelling; your own misheard name maps to you.
public enum PeopleHints {
    /// Exchange display names come as "Li, Ming" or "Ming Li (Acme)"; e-mail-only invitees as "ming.li@x.com".
    public static func displayName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
        if s.contains("@"), !s.contains(" ") {
            let local = s.split(separator: "@").first.map(String.init) ?? s
            return local.split(whereSeparator: { $0 == "." || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        s = s.replacingOccurrences(of: #"\s*[\(（\[][^\)）\]]*[\)）\]]\s*$"#, with: "", options: .regularExpression)   // "(Acme)", "[C]"
        let parts = s.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count == 2, !parts[0].contains(" ") || parts[0].count <= 20 { return parts[1] + " " + parts[0] }   // "Li, Ming"
        return s
    }

    /// Clean, de-duplicated list (first spelling of each name wins).
    public static func clean(_ names: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for n in names.map(displayName) where !n.isEmpty {
            let k = n.lowercased()
            if seen.insert(k).inserted { out.append(n) }
        }
        return out
    }

    static func firstName(_ n: String) -> String { n.split(separator: " ").first.map(String.init) ?? n }

    /// Short list for whisper's initial prompt (first names are what people say out loud).
    public static func whisperNames(_ attendees: [String], me: SelfName, limit: Int = 15) -> [String] {
        var out = me.name.isEmpty ? [String]() : [me.name]
        for a in attendees {
            let f = firstName(a)
            if !out.contains(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) { out.append(f) }
            if out.count >= limit { break }
        }
        return out
    }

    /// Appended to the correction and notes prompts.
    public static func prompt(attendees: [String], me: SelfName, language: NoteLanguage = .zh) -> String {
        if language == .en { return promptEN(attendees: attendees, me: me) }
        var s = "【人名参考】\n"
        if !attendees.isEmpty {
            s += "- 参会人员名单（来自 Teams 会议邀请，邀请了不代表一定到会）：\(attendees.joined(separator: "、"))。\n"
            s += "- 转写稿里发音相近、拼写接近的人名，请按名单里的写法统一（英文名用名单里的拼写）；名单之外的人名保留原样，拿不准的列入待核对。\n"
        }
        let aliases = me.aliases.filter { $0.caseInsensitiveCompare(me.name) != .orderedSame }
        if !me.name.isEmpty {
            s += "- 录音人（“我”）是 \(me.name)。转写稿里出现的\(aliases.isEmpty ? "" : " " + aliases.joined(separator: " / ") + " 等")与 \(me.name) 发音相近的名字，都是指 \(me.name) 本人，请统一写成 \(me.name)。\n"
            let firsts = Set(attendees.map { firstName($0).lowercased() })
            let clash = aliases.filter { firsts.contains($0.lowercased()) }
            if !clash.isEmpty {
                let who = attendees.filter { clash.map { $0.lowercased() }.contains(firstName($0).lowercased()) }
                s += "- 注意：参会名单里确实有 \(who.joined(separator: "、"))，遇到 \(clash.joined(separator: " / ")) 时请结合上下文判断是不是指 \(me.name)，拿不准的列入待核对。\n"
            }
        }
        return s
    }

    static func promptEN(attendees: [String], me: SelfName) -> String {
        var s = "[People reference]\n"
        if !attendees.isEmpty {
            s += "- Invitees (from the Teams meeting invite; being invited does not mean they attended): \(attendees.joined(separator: ", ")).\n"
            s += "- Names in the transcript that sound or are spelled like an invitee's should use the list's spelling; keep names not on the list as they are, and list doubtful ones under To verify.\n"
        }
        let aliases = me.aliases.filter { $0.caseInsensitiveCompare(me.name) != .orderedSame }
        if !me.name.isEmpty {
            s += "- The person recording (\"me\") is \(me.name). Names in the transcript that sound like \(me.name)\(aliases.isEmpty ? "" : " (such as " + aliases.joined(separator: " / ") + ")") all refer to \(me.name); write them as \(me.name).\n"
            let firsts = Set(attendees.map { firstName($0).lowercased() })
            let clash = aliases.filter { firsts.contains($0.lowercased()) }
            if !clash.isEmpty {
                let who = attendees.filter { clash.map { $0.lowercased() }.contains(firstName($0).lowercased()) }
                s += "- Note: the invitees do include \(who.joined(separator: ", ")); when you meet \(clash.joined(separator: " / ")), decide from context whether it means \(me.name), and list doubtful ones under To verify.\n"
            }
        }
        return s
    }
}
