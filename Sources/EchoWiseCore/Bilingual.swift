import Foundation

/// Notes are written in the meeting's own language; the other language is a translation made on demand.
public enum NoteLanguage: String, Codable, CaseIterable, Sendable {
    case zh, en
    public var label: String { self == .zh ? "中文" : "English" }
    public var other: NoteLanguage { self == .zh ? .en : .zh }

    /// Chinese when Han characters are at least as many as Latin words (one Han ≈ one word).
    public static func dominant(in text: String) -> NoteLanguage {
        var han = 0, words = 0, inWord = false
        for u in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) { han += 1; inWord = false }
            else if CharacterSet.letters.contains(u) && u.isASCII { if !inWord { words += 1; inWord = true } }
            else { inWord = false }
        }
        return han >= words ? .zh : .en
    }
}

/// 会议主要语言 (设置 → 转录): the default spoken language. Before each transcription you confirm the language for
/// that meeting (preselected from this default and an on-device detection); the confirmed one goes to whisper's `-l`.
/// 自动识别 preselects whatever the detection heard.
public enum MeetingLanguage: String, CaseIterable, Sendable, Identifiable {
    case auto, zh, en
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .auto: return String(localized: "自动识别")
        case .zh: return "中文"
        case .en: return "English"
        }
    }
    public var whisperCode: String { rawValue }
    public var fixed: NoteLanguage? { self == .zh ? .zh : self == .en ? .en : nil }
    public static let defaultsKey = "meetingLanguage"
    /// Until chosen (onboarding / 设置 → 转录) it is 中文. It never follows the interface or system language: an
    /// English Mac says nothing about what is spoken in the meetings, and a wrong `-l en` ruins a Chinese transcript.
    public static var current: MeetingLanguage {
        get { stored(UserDefaults.standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
    static func stored(_ d: UserDefaults) -> MeetingLanguage {
        d.string(forKey: defaultsKey).flatMap(MeetingLanguage.init) ?? .zh
    }
    /// Preselected in the 转录语言 confirmation before each transcription: the language you confirmed for this meeting
    /// last time, else what the on-device detection heard (when it is sure), else this default, else 中文.
    public static func preselect(meeting: NoteLanguage?, detected: LanguageDetection.Result?, default d: MeetingLanguage) -> NoteLanguage {
        if let meeting { return meeting }
        if let detected, let l = detected.language, detected.probability >= LanguageDetection.preselectConfidence { return l }
        return d.fixed ?? .zh
    }
    /// Language for the prompts / notes of a meeting whose text is `text`.
    public func noteLanguage(for text: String) -> NoteLanguage { fixed ?? NoteLanguage.dominant(in: text) }
    /// Language for prompts that carry no meeting text (connection test): the fixed one, else the interface's.
    public var promptLanguage: NoteLanguage { fixed ?? (UILanguage.isEnglish ? .en : .zh) }
}

/// On-device spoken-language detection (whisper-cli `-l auto -dl` on a short sample of the recording).
/// Only preselects the choice in the 转录语言 confirmation; you always confirm it.
public enum LanguageDetection {
    /// Below this probability the detection is shown but does not change the preselected language.
    public static let preselectConfidence = 0.8

    public struct Result: Sendable, Equatable {
        public var code: String
        public var probability: Double
        public init(code: String, probability: Double) { self.code = code; self.probability = probability }
        /// zh / yue -> 中文, en -> English, anything else -> nil (you pick the closer one).
        public var language: NoteLanguage? { LanguageDetection.map(code) }
    }

    public static func map(_ code: String) -> NoteLanguage? {
        switch code.lowercased() { case "zh", "yue": return .zh; case "en": return .en; default: return nil }
    }

    /// whisper-cli prints `whisper_full_with_state: auto-detected language: zh (p = 0.997457)` on stderr.
    public static func parse(_ log: String) -> Result? {
        guard let re = try? NSRegularExpression(pattern: #"auto-detected language:\s*([a-z]{2,3})\s*\(p\s*=\s*([0-9.]+)\)"#),
              let m = re.firstMatch(in: log, range: NSRange(log.startIndex..., in: log)),
              let c = Range(m.range(at: 1), in: log), let pr = Range(m.range(at: 2), in: log), let p = Double(log[pr])
        else { return nil }
        return Result(code: String(log[c]), probability: p)
    }
}

/// The interface language EchoWise is showing (English only when the app ships an English table and uses it).
public enum UILanguage {
    public static var isEnglish: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
            && Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en") != nil
    }
}

enum TranslationPrompts {
    static let englishWriting = """

    【语言】这场会议以英文为主：整份文档（包括标题、各节标题、表头、卡片标题、徽章文字）都用英文撰写。
    卡片用 `> [!Conclusion]` `> [!Decision]` `> [!Risk]` `> [!Action]` `> [!Note]`；徽章用 `{{New}}` `{{Kept}}` `{{Redesign}}` `{{Dropped}}` `{{TBD}}` `{{Risk}}` `{{Done}}` `{{In progress}}`。
    """

    static func translate(_ md: String, to lang: NoteLanguage) -> String {
        if lang == .zh {   // the original is English: instructions in English
            return """
            Translate the following Markdown meeting notes completely into Simplified Chinese. Requirements:
            - Translate every paragraph in full: add nothing, drop nothing, do not summarise, keep all facts, numbers and conclusions.
            - Keep the whole structure and visual markup: heading levels, lists, tables, `> [!Type]` cards, `{{badges}}`, **bold**, ==highlight==, <span style="..."> colours; change card types to [!结论] / [!决议] / [!风险] / [!待办] / [!提示] and badges to {{新增}} {{保留}} {{改设计}} {{划掉}} {{待确认}} {{风险}} {{已完成}} {{进行中}} and similar Chinese words.
            - Keep people's names, system and product names and acronyms as written.
            - Output only the translated Markdown, with no code fence and no explanation.

            <<<
            \(md)
            >>>
            """
        }
        let target = lang == .en ? "英文（English）" : "简体中文"
        let keys = lang == .en
            ? "卡片类型换成 [!Conclusion] / [!Decision] / [!Risk] / [!Action] / [!Note]，徽章换成 {{New}} {{Kept}} {{Redesign}} {{Dropped}} {{TBD}} {{Risk}} {{Done}} {{In progress}} 等对应英文"
            : "卡片类型换成 [!结论] / [!决议] / [!风险] / [!待办] / [!提示]，徽章换成 {{新增}} {{保留}} {{改设计}} {{划掉}} {{待确认}} {{风险}} {{已完成}} {{进行中}} 等对应中文"
        return """
        把下面这份 Markdown 会议纪要完整翻译成\(target)。要求：
        - 逐段完整翻译，不增删、不总结、不改变事实、数字和结论。
        - 保持全部结构和视觉写法：标题层级、列表、表格、`> [!类型]` 卡片、`{{徽章}}`、**加粗**、==高亮==、<span style="..."> 颜色原样保留；\(keys)。
        - 人名、系统名、产品名、英文缩写保持原文（中文人名不要改成拼音）。
        - 只输出译文 Markdown，不要代码块包裹，不要任何说明。

        <<<
        \(md)
        >>>
        """
    }
}

extension NotesPipeline {
    /// Translate a generated note into the other language (the provenance line is dropped first).
    public func translate(_ md: String, to lang: NoteLanguage) async throws -> String {
        let out = try await provider.complete([ChatMessage(role: "user", content: TranslationPrompts.translate(Provenance.strip(md), to: lang))])
        return Self.stripFence(out)
    }
}
