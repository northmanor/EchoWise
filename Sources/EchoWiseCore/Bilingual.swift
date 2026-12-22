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

enum TranslationPrompts {
    static let englishWriting = """

    【语言】这场会议以英文为主：整份文档（包括标题、各节标题、表头、卡片标题、徽章文字）都用英文撰写。
    卡片用 `> [!Conclusion]` `> [!Decision]` `> [!Risk]` `> [!Action]` `> [!Note]`；徽章用 `{{New}}` `{{Kept}}` `{{Redesign}}` `{{Dropped}}` `{{TBD}}` `{{Risk}}` `{{Done}}` `{{In progress}}`。
    """

    static func translate(_ md: String, to lang: NoteLanguage) -> String {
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
