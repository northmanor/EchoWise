import Foundation
import EchoWiseCore

/// Q&A over 会议纪要精要 / 会议纪要完整版: ask, retry, delete, publish 「问答记录.md」.
extension AppModel {
    func loadQA(_ m: Meeting) { if qa[m.id] == nil { qa[m.id] = QAStore.load(m) } }

    /// Which notes exist and can be asked about.
    func askableKinds(_ m: Meeting) -> [NoteKind] {
        [.brief, .full].filter { FileManager.default.fileExists(atPath: noteURL(m, $0).path) }
    }

    func noteURL(_ m: Meeting, _ k: NoteKind) -> URL { m.folder.appendingPathComponent("\(k.rawValue).md") }

    private func mutateQA(_ id: String, _ m: Meeting, _ change: (inout [QAItem]) -> Void) {
        var items = qa[id] ?? QAStore.load(m)
        change(&items)
        qa[id] = items
        try? QAStore.save(items, for: m)
        // Readable copy next to the notes in the project folder (a synced folder: write off the main thread).
        let cur = meetings.first { $0.id == id } ?? m
        let answered = items.contains(where: { $0.answer != nil })
        let md = answered ? QAStore.markdown(items, title: cur.title) : ""
        Task.detached(priority: .utility) {
            if answered { _ = try? cur.publish(md, as: "问答记录.md") }
            else if let u = cur.outputDir?.appendingPathComponent("问答记录.md") { try? FileManager.default.removeItem(at: u) }
        }
    }

    /// Returns the new pair's id (the UI expands it so the answer can be watched arriving).
    @discardableResult
    func ask(_ m: Meeting, question: String, scope: [NoteKind], files: [URL], parent: UUID? = nil,
             others: [QANoteRef] = [], model chosen: String? = nil, goal: ChatGoal = .chat) -> UUID {
        var item = QAItem(question: question.trimmingCharacters(in: .whitespacesAndNewlines), scope: scope, parentID: parent)
        item.model = chosen.flatMap { $0.isEmpty ? nil : $0 } ?? provider.model
        item.otherNotes = others.isEmpty ? nil : others
        item.goal = goal
        let id = item.id
        mutateQA(m.id, m) { $0.append(item) }
        qaPhase[id] = files.isEmpty ? String(localized: "正在回答…") : String(localized: "正在读取附件…")
        Task { await runQA(m, id: id, newFiles: files) }
        return id
    }

    func retryQA(_ m: Meeting, _ item: QAItem) {
        mutateQA(m.id, m) { items in
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].answer = nil; items[i].error = nil; items[i].askedAt = Date(); items[i].answeredAt = nil }
        }
        qaPhase[item.id] = String(localized: "正在回答…")
        Task { await runQA(m, id: item.id, newFiles: []) }
    }

    func deleteQA(_ m: Meeting, _ item: QAItem) {
        // Deleting a thread's first question removes its follow-ups too.
        let gone = (qa[m.id] ?? []).filter { $0.id == item.id || (item.parentID == nil && $0.parentID == item.id) }
        for g in gone { QAStore.removeFiles(of: g, in: m) }
        let ids = Set(gone.map(\.id))
        mutateQA(m.id, m) { $0.removeAll { ids.contains($0.id) } }
    }

    private func runQA(_ m: Meeting, id: UUID, newFiles: [URL]) async {
        func fail(_ msg: String) {
            qaPhase[id] = nil
            mutateQA(m.id, m) { items in if let i = items.firstIndex(where: { $0.id == id }) { items[i].error = msg } }
        }
        // 1. Attachments: copy + extract (OCR) off the main thread.
        if !newFiles.isEmpty {
            let result: Result<[QAAttachment], Error> = await Task.detached {
                Result { try newFiles.map { try QAStore.ingest($0, into: m) } }
            }.value
            switch result {
            case .success(let atts):
                mutateQA(m.id, m) { items in if let i = items.firstIndex(where: { $0.id == id }) { items[i].attachments = atts } }
            case .failure(let e): return fail(e.localizedDescription)
            }
        }
        guard let item = qa[m.id]?.first(where: { $0.id == id }) else { qaPhase[id] = nil; return }
        // A request to change the notes sees both notes, so a wrong name gets fixed everywhere it appears.
        let goal = item.goal
        let editIntent = goal == .edit || (goal == nil && QAEdits.looksLikeEdit(item.question))
        // 修改并新增: which of this meeting's notes get a new version (the ones loaded; else the full version).
        var targets = item.scope.filter { $0 != .restored }
        if goal == .newVersion, targets.isEmpty { targets = askableKinds(m).contains(.full) ? [.full] : Array(askableKinds(m).prefix(1)) }
        if goal == .newVersion, targets.isEmpty { return fail(String(localized: "这场会议还没有会议纪要完整版或精要，无法生成新版本。请先「生成纪要」。")) }
        let kinds = editIntent ? NoteKind.allCases.filter { k in k != .restored && (item.scope.contains(k) || askableKinds(m).contains(k)) } : item.scope
        let notes = kinds.compactMap { k in readTextLossy(noteURL(m, k)).map { (k, $0) } }
        // Notes of other meetings ride along like attachments, labelled with their meeting.
        let others: [(String, String)] = (item.otherNotes ?? []).compactMap { r in
            guard let om = meetings.first(where: { $0.id == r.meetingID }) else { return nil }
            let u = r.version.map { NoteVersions.url(om, r.kind, $0) } ?? noteURL(om, r.kind)
            guard let t = readTextLossy(u) else { return nil }
            let v = r.version.map { " v\($0)（旧版本）" } ?? ""
            return (om.id == m.id ? "本会议的\(r.kind.rawValue)\(v)" : "会议「\(om.title)」（\(om.dateString)）的\(r.kind.rawValue)\(v)", Provenance.strip(t))
        }
        guard !notes.isEmpty || !others.isEmpty || !item.attachments.isEmpty else {
            return fail(String(localized: "没有加载任何内容：请在输入框上方「加载」会议纪要完整版、精要，或项目文件夹里的文件。"))
        }
        // 2. Ask the model.
        qaPhase[id] = String(localized: "正在回答…")
        do {
            var p = try makeProvider(for: m.id)
            if !item.model.isEmpty { p.model = item.model }   // the model picked in the chat box
            guard await ensureConsent(p) else { return fail(String(localized: "你取消了发送到外部服务。")) }
            let texts = item.attachments.map { ($0.fileName, QAStore.text(of: $0, in: m)) } + others
            let cur = meetings.first { $0.id == m.id } ?? m
            if goal == .newVersion {
                var summaries: [String] = [], made: [QANoteVersion] = []
                for k in targets {
                    guard let currentText = readTextLossy(noteURL(cur, k)) else { continue }
                    qaPhase[id] = String(localized: "正在生成「\(k.uiKindName)」新版本…")
                    let (sum, md) = try await QAService(provider: p).newVersion(item, kind: k, current: currentText, notes: notes,
                        attachmentTexts: texts, history: qa[m.id] ?? [], title: cur.title, date: cur.dateString,
                        language: originalLanguage(cur))
                    let n = try await addNoteVersion(cur, k, markdown: md, model: item.model)
                    made.append(QANoteVersion(kind: k, version: n))
                    summaries.append("**\(k.uiKindName) v\(n)**" + String(localized: "：") + (sum.isEmpty ? String(localized: "已生成新版本。") : sum))
                }
                qaPhase[id] = nil
                mutateQA(m.id, m) { items in
                    if let i = items.firstIndex(where: { $0.id == id }) {
                        items[i].answer = summaries.joined(separator: "\n\n") + "\n"; items[i].error = nil; items[i].answeredAt = Date()
                        items[i].newVersions = made; items[i].vendor = vendorName
                    }
                }
                return
            }
            let lang = originalLanguage(cur)
            let addendum = lang == .en
                ? (goal == .chat ? "\n\n(The user chose \"Just chat\": only answer, output no edit instructions.)"
                   : goal == .edit ? "\n\n(The user chose \"Edit existing meeting notes\": output edit instructions as requested.)" : "")
                : (goal == .chat ? "\n\n（用户选择了「简单聊聊」：只回答问题，不要输出修改指令。）"
                   : goal == .edit ? "\n\n（用户选择了「修改已有的会议纪要」：请按要求输出修改指令。）" : "")
            let answer = try await QAService(provider: p).answer(item, notes: notes, attachmentTexts: texts,
                                                                 history: qa[m.id] ?? [], title: cur.title, date: cur.dateString, addendum: addendum,
                                                                 language: lang)
            var (text, edits) = QAEdits.parse(answer)
            if goal == .chat { edits = [] }
            var changes: [QANoteChange]? = nil
            if !edits.isEmpty {
                qaPhase[id] = String(localized: "正在更新纪要…")
                changes = await applyQAEdits(cur, itemID: id, edits: edits, scope: notes.map(\.0))
            }
            qaPhase[id] = nil
            mutateQA(m.id, m) { items in
                if let i = items.firstIndex(where: { $0.id == id }) {
                    items[i].answer = text; items[i].error = nil; items[i].answeredAt = Date(); items[i].noteChanges = changes
                    items[i].vendor = vendorName
                }
            }
        } catch { fail(friendly(error)) }
    }

    func setQAChanges(_ m: Meeting, _ id: UUID, _ change: (inout [QANoteChange]) -> Void) {
        mutateQA(m.id, m) { items in
            if let i = items.firstIndex(where: { $0.id == id }), var cs = items[i].noteChanges { change(&cs); items[i].noteChanges = cs }
        }
    }

    /// 修改并新增会议纪要: keep the current note as v<n> (internal + `<file>-v<n>.md` in the project folder), then make
    /// `markdown` the current note (v<n+1>). Returns the new version number.
    func addNoteVersion(_ m: Meeting, _ k: NoteKind, markdown: String, model used: String) async throws -> Int {
        let published = m.outputs[k.rawValue].map { URL(fileURLWithPath: $0) }
        let kept = try await offMain { () -> Int in
            let n = try NoteVersions.snapshotCurrent(m, k)
            if let pub = published {
                try? Exporter.write(markdown: readTextLossy(NoteVersions.snapshotURL(m, k, n)) ?? "", to: NoteVersions.publishedURL(pub, n), format: .md)
            }
            return n
        }
        let line = provenanceLine(for: m, modelOverride: used.isEmpty ? nil : used)
            .replacingOccurrences(of: "</span>", with: " · 版本 v\(kept + 1)（由聊天生成）</span>")
        try await saveNote(m, k, markdown: Provenance.stamp(markdown, with: line))
        objectWillChange.send()
        return kept + 1
    }
}
