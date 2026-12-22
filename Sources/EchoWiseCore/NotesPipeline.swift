import Foundation

/// The three deliverables. Each one is a separate file.
public enum NoteKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case restored = "纠错还原稿"
    case full = "会议纪要完整版"
    case brief = "会议纪要精要"
    public var id: String { rawValue }
}

enum Prompts {
    /// Visual vocabulary EchoWise renders as coloured cards / pills / tables (preview, clipboard and docx alike).
    static let visualGuide = """
    【视觉排版规范】EchoWise 会把下列写法渲染成彩色卡片、状态徽章和表格，让纪要一眼可读。请按需使用，但不要滥用：
    - 结论卡片：`> [!结论] 一句话结论`（放在标题和日期之后）。决议、风险、待确认的要点可分别用 `> [!决议]`、`> [!风险]`、`> [!待确认]` 卡片包住，卡片内可以写列表。
    - 状态徽章：在决议 / 议题 / 待办条目前加 `{{新增}}` `{{保留}}` `{{改设计}}` `{{划掉}}` `{{待确认}}` `{{风险}}` `{{已完成}}`（徽章内只写 2-4 个字）。
    - 待办用表格：| 事项 | 负责人 | 时间 | 状态 |，状态列用徽章；多方案、多维度对比也用表格。
    - 关键数字或结论用 **加粗** 或 ==高亮==；风险词可用 <span style="color:#cf222e">红色</span>，全文不超过 5 处。
    - 二级标题前可加一个表意 emoji（如 🎯 📌 ✅ ⚠️ ❓）。
    - 不要输出 HTML 表格、div、样式表、代码块包裹，也不要使用以上之外的 HTML 标签。
    """

    static let visualGuideEN = """
    [Visual layout] EchoWise renders the markup below as coloured cards, status badges and tables so the notes read at a glance. Use it where it helps, not everywhere:
    - Conclusion card: `> [!Conclusion] one-sentence conclusion` (right after the title and date). Decisions, risks and open points can be wrapped in `> [!Decision]`, `> [!Risk]`, `> [!TBD]` cards; a card may contain a list.
    - Status badges before decision / topic / action items: `{{New}}` `{{Kept}}` `{{Redesign}}` `{{Dropped}}` `{{TBD}}` `{{Risk}}` `{{Done}}` `{{In progress}}` (1-2 words inside a badge).
    - Action items as a table: | Item | Owner | Due | Status |, with a badge in the status column; comparisons of options or dimensions are tables too.
    - Key numbers or conclusions in **bold** or ==highlight==; risk words may use <span style="color:#cf222e">red</span>, at most 5 times in the whole note.
    - A level-2 heading may start with one meaningful emoji (e.g. 🎯 📌 ✅ ⚠️ ❓).
    - No HTML tables, divs, style sheets or code-fence wrapping, and no HTML tags other than the above.
    """

    /// Human-verified corrections as few-shot examples, so new variants of the same mistakes are caught.
    static func learnedBlock(_ learned: [String], language: NoteLanguage = .zh) -> String {
        guard !learned.isEmpty else { return "" }
        if language == .en {
            return "- Corrections the user confirmed in earlier meetings (misrecognised → correct): \(learned.joined(separator: "; "))\n"
                + "  These were already replaced automatically. If the transcript has a new misspelling that sounds like one of them and is clearly the same word, list it with that correct spelling as the first suggestion and confidence high.\n"
        }
        return "- 用户以往人工确认过的纠错（识别错的写法 → 正确写法）：\(learned.joined(separator: "；"))\n"
            + "  这些原写法已在原稿里自动替换。若原稿出现与它们读音相近、明显是同一个词的新错误写法，请列出并把对应正确写法作为第一个建议，confidence 给 high。\n"
    }

    static func detect(text: String, decided: Set<String>, hints: [String], context: String, learned: [String] = [],
                       language: NoteLanguage = .zh) -> String {
        if language == .en { return detectEN(text: text, decided: decided, hints: hints, context: context, learned: learned) }
        return """
        你是会议录音转写稿的纠错助手。下面是 whisper 语音识别的中文原始稿，常见问题是专有名词、人名、英文缩写/产品名、数字被识别成同音字。

        任务：找出需要用户确认的可疑词，只输出 JSON 数组，不要输出任何其他文字。每项：
        {"term": 原稿中的写法(必须是原稿里逐字出现的子串), "kind": "人名|系统/产品|英文缩写|术语|数字|其他",
         "context": 原稿中含该词的一小段(≤40字),
         "suggestions": [{"text": 建议写法, "reason": 一句话理由}] (1~3个，最可能的在前，不能与原词相同),
         "confidence": "high|medium|low"}

        规则：
        - 只列真正可疑、会影响理解的词；口语、语气词、标点不要列；最多 20 项，按重要性排序。
        - 同一个东西被识别成多种写法时，每种写法各列一项，并在 suggestions 里互相指向。
        - 你的知识可能过时：不认识的新产品名、新版本号不要武断判错，confidence 给 low。
        - 以下写法用户已经确认过，不要再列：\(decided.isEmpty ? "（无）" : decided.sorted().joined(separator: "、"))
        - whisper 低置信片段（仅供参考）：\(hints.isEmpty ? "（无）" : hints.joined(separator: "；"))
        \(learnedBlock(learned))\(context.isEmpty ? "" : "会议背景：\(context)\n")
        原始稿：
        <<<
        \(text)
        >>>
        """
    }

    static func detectEN(text: String, decided: Set<String>, hints: [String], context: String, learned: [String]) -> String {
        """
        You help correct meeting transcripts. Below is a raw whisper speech-recognition transcript. Typical errors are proper nouns, people's names, acronyms / product names and numbers recognised as similar-sounding words.

        Task: find the suspicious words the user should confirm. Output only a JSON array, nothing else. Each item:
        {"term": the spelling in the transcript (must be a verbatim substring of it), "kind": "人名|系统/产品|英文缩写|术语|数字|其他" (keep these exact Chinese category values: person name | system/product | acronym | term | number | other),
         "context": a short excerpt of the transcript containing the word (≤ 20 words),
         "suggestions": [{"text": suggested spelling, "reason": one-sentence reason}] (1-3, most likely first, never equal to the term),
         "confidence": "high|medium|low"}

        Rules:
        - List only words that are really suspicious and affect understanding; no fillers, interjections or punctuation; at most 20 items, most important first.
        - When one thing was recognised in several spellings, list each spelling as its own item and point the suggestions at each other.
        - Your knowledge may be out of date: do not reject unfamiliar new product names or version numbers outright; use confidence low.
        - The user already confirmed these spellings, do not list them: \(decided.isEmpty ? "(none)" : decided.sorted().joined(separator: ", "))
        - whisper low-confidence segments (for reference only): \(hints.isEmpty ? "(none)" : hints.joined(separator: "; "))
        - Keep "context" and "reason" in the transcript's language.
        \(learnedBlock(learned, language: .en))\(context.isEmpty ? "" : "Meeting background: \(context)\n")
        Transcript:
        <<<
        \(text)
        >>>
        """
    }

    static func noteEN(_ kind: NoteKind, title: String, date: String, text: String, confirmed: [String]) -> String {
        let confirmedLine = "The user confirmed these spellings; treat them as correct and do not list them under To verify: \(confirmed.isEmpty ? "(none)" : confirmed.joined(separator: ", "))"
        switch kind {
        case .restored:
            return """
            Turn the meeting transcript below into a "Corrected Transcript" (Markdown): keep the meaning and all information, do not summarise; only fix obvious misrecognised words, sentence breaks and punctuation, split it into paragraphs by topic with subheadings, and drop meaningless repeated fillers. Add nothing that is not in the transcript. Keep the speakers' own language.
            First line: # Corrected Transcript | \(title) (\(date))
            \(confirmedLine)

            Transcript:
            <<<
            \(text)
            >>>
            """
        case .full:
            return """
            From the corrected meeting transcript below, write "Full Meeting Notes" (Markdown) in English. Only include what the transcript says; invent nothing.
            \(visualGuideEN)
            Structure:
            # Full Meeting Notes | \(title)
            - Date: \(date)
            ## Background and purpose
            ## Discussion (one section per topic: views, reasons, data)
            ## Decisions
            ## Action items (owner / item / due; write "Not specified" when the transcript does not say)
            ## Open questions
            ## To verify (names / numbers / terms that are unclear in the transcript; "None" if there are none)
            \(confirmedLine)

            Transcript:
            <<<
            \(text)
            >>>
            """
        case .brief:
            return """
            From the corrected meeting transcript below, write "Brief Meeting Notes" (Markdown) in English. Only include what the transcript says; invent nothing.
            \(visualGuideEN)
            Structure:
            # Brief Meeting Notes | \(title)
            - Date: \(date)
            ## One-sentence conclusion
            ## Key points (3-7)
            ## Decisions / action items ("No clear decisions" if there are none)
            ## To verify (names / numbers / terms that are unclear in the transcript; "None" if there are none)
            \(confirmedLine)

            Transcript:
            <<<
            \(text)
            >>>
            """
        }
    }

    static func note(_ kind: NoteKind, title: String, date: String, text: String, confirmed: [String]) -> String {
        let confirmedLine = "以下写法已由用户确认，视为准确，不要列入待核对：\(confirmed.isEmpty ? "（无）" : confirmed.joined(separator: "、"))"
        switch kind {
        case .restored:
            return """
            把下面的会议文字稿整理成「纠错还原稿」（Markdown）：保留原意和全部信息，不做摘要；只修正明显的同音错字、断句和标点，按话题分段并加小标题；去掉无意义的口头禅重复。不要添加原文没有的内容。
            第一行写：# 纠错还原稿｜\(title)（\(date)）
            \(confirmedLine)

            文字稿：
            <<<
            \(text)
            >>>
            """
        case .full:
            return """
            根据下面已纠错的会议文字稿，写一份「会议纪要完整版」（Markdown）。只写原文里有的内容，不编造。
            \(visualGuide)
            结构：
            # 会议纪要完整版｜\(title)
            - 日期：\(date)
            ## 会议背景与目的
            ## 讨论内容（按议题分节，每节写清观点、理由、数据）
            ## 决议
            ## 待办（负责人 / 事项 / 时间，原文没有的写“未明确”）
            ## 待议问题
            ## 待核对（原文里含糊、无法确认的人名/数字/术语，如无写“无”）
            \(confirmedLine)

            文字稿：
            <<<
            \(text)
            >>>
            """
        case .brief:
            return """
            根据下面已纠错的会议文字稿，写一份「会议纪要精要」（Markdown）。只写原文里有的内容，不编造。
            \(visualGuide)
            结构：
            # 会议纪要精要｜\(title)
            - 日期：\(date)
            ## 一句话结论
            ## 关键要点（3-7条）
            ## 决议 / 待办（如无写“无明确决议”）
            ## 待核对（原文里含糊、无法确认的人名/数字/术语，如无写“无”）
            \(confirmedLine)

            文字稿：
            <<<
            \(text)
            >>>
            """
        }
    }
}

/// The correction + notes steps. Pure logic over a provider; UI drives it.
public struct NotesPipeline: Sendable {
    public var provider: any LLMProvider
    public init(provider: any LLMProvider) { self.provider = provider }

    /// Step: find suspicious terms in the (glossary-applied) working text.
    public func detectSuspects(working: String, glossary: Glossary, segments: [TranscriptSegment],
                               lowConfidenceHints: [String], context: String, people: String = "",
                               language: NoteLanguage = .zh) async throws -> [Suspect] {
        let decided = glossary.decidedSurfaces
        var prompt = Prompts.detect(text: working, decided: decided, hints: lowConfidenceHints, context: context,
                                    learned: glossary.promptExamples(), language: language)
        if !people.isEmpty {
            prompt += "\n\n" + people + (language == .en
                ? "Judge names against the reference above: a name spelled differently from the list is a suspicious word (kind 「人名」), suggesting the list's spelling.\n"
                : "人名按以上参考判断：与名单写法不一致的人名要列为可疑词（kind 写「人名」），建议写法用名单里的拼写。\n")
        }
        let out = try await provider.complete([ChatMessage(role: "user", content: prompt)])
        let raw = try JSONExtract.suspects(from: out)
        return SuspectFilter.build(from: raw, text: working, decided: decided, segments: segments)
    }

    /// Step: generate one deliverable.
    public func generate(_ kind: NoteKind, corrected: String, title: String, date: String, glossary: Glossary,
                         language: NoteLanguage = .zh, people: String = "") async throws -> String {
        let confirmed = glossary.terms.map(\.canonical)
        var prompt = language == .en
            ? Prompts.noteEN(kind, title: title, date: date, text: corrected, confirmed: confirmed)
            : Prompts.note(kind, title: title, date: date, text: corrected, confirmed: confirmed)
        if !people.isEmpty { prompt += "\n\n" + people }
        let out = try await provider.complete([ChatMessage(role: "user", content: prompt)])
        return Self.stripFence(out)
    }

    static func stripFence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            t = String(t.drop { $0 != "\n" }.dropFirst())
            if t.hasSuffix("```") { t = String(t.dropLast(3)) }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
}

/// Apply popup answers to the working text: each answered spelling becomes the chosen one.
public enum Corrections {
    /// Turns a popup answer for one (possibly merged) suspect into per-spelling decision records.
    public static func records(for suspect: Suspect, option: DecisionRecord.Option, chosen: String?,
                               remember: Bool, pack: String, meetingID: String) -> [DecisionRecord] {
        suspect.terms.map { term in
            let target: String? = (option == .keep) ? term : chosen
            return DecisionRecord(meetingID: meetingID, original: term, chosen: target, option: option,
                                  remember: remember, pack: pack, kind: suspect.kind, context: suspect.context)
        }
    }

    public static func apply(_ records: [DecisionRecord], to text: String) -> String {
        var out = text
        // longest first so "Astra 2" is handled before "Astra"
        for r in records.sorted(by: { $0.original.count > $1.original.count })
        where (r.option == .suggestion || r.option == .custom) {
            if let c = r.chosen, !c.isEmpty, c != r.original { out = out.replacingOccurrences(of: r.original, with: c) }
        }
        return out
    }
}
