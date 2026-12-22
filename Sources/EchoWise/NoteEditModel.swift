import AppKit
import Foundation
import EchoWiseCore

/// 人名识别、会议编号、搜索、在线编辑纪要、问答修改纪要.
extension AppModel {
    // MARK: - people

    /// 设置 → 纪要默认 → 人名识别 (empty until you fill it in).
    var selfName: SelfName {
        let d = UserDefaults.standard
        let name = (d.string(forKey: "selfName") ?? "").trimmingCharacters(in: .whitespaces)
        let aliases = d.string(forKey: "selfAliases").map(SelfName.parse) ?? SelfName.defaultAliases
        return SelfName(name: name, aliases: aliases)
    }

    /// Names block for the correction / notes prompts (Teams invitees + your own misheard name).
    func peopleHint(for m: Meeting, language: NoteLanguage = .zh) -> String {
        let me = selfName
        guard !(m.attendees ?? []).isEmpty || !me.name.isEmpty else { return "" }
        return PeopleHints.prompt(attendees: m.attendees ?? [], me: me, language: language)
    }

    /// The calendar meeting a recording belongs to: overlapping its time, preferring a matching title, then Teams.
    func calendarMatch(for m: Meeting) -> CalendarMeeting? {
        guard CalendarReader.authorized else { return nil }
        let end = m.date.addingTimeInterval(max(m.duration, 60))
        let known = Set(UserDefaults.standard.stringArray(forKey: "calendarSelf") ?? [])
        let evs = calendar.meetings(from: m.date.addingTimeInterval(-15 * 60), to: end, knownSelf: known)
            .filter { !$0.allDay && $0.start < end && $0.end > m.date.addingTimeInterval(-10 * 60) && !$0.attendees.isEmpty }
        return evs.first { AutoRecordRules.isWindow(m.title, for: $0.title) || AutoRecordRules.isWindow($0.title, for: m.title) }
            ?? evs.filter(\.isTeams).min { abs($0.start.timeIntervalSince(m.date)) < abs($1.start.timeIntervalSince(m.date)) }
    }

    /// 「从日历读取参会人」 for a meeting recorded before this existed (or recorded by hand).
    func fillAttendeesFromCalendar(_ m: Meeting) {
        guard CalendarReader.authorized else {
            errorMessage = String(localized: "EchoWise 现在读不到日历：设置 →「录音与自动模式」里点「允许读取日历」。"); return
        }
        guard let c = calendarMatch(for: m) else {
            errorMessage = String(localized: "日历里没有找到和这场录音同一时间、带参会人名单的会议。"); return
        }
        edit(m.id) { $0.attendees = c.attendees }
    }

    func copyMeetingNumber(_ m: Meeting) {
        guard let n = (meetings.first { $0.id == m.id } ?? m).number else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(n, forType: .string)
    }

    /// 右键「生成会议编号」 for a meeting recorded before numbers existed. Returns the new number.
    @discardableResult
    func generateMeetingNumber(_ m: Meeting) -> String? {
        edit(m.id) { $0.assignNumber() }
        return meetings.first { $0.id == m.id }?.number
    }

    // MARK: - search

    /// Full notes (精要 when a meeting has no full version) + their translations, searched off the main thread.
    func searchNotes(_ query: String) async -> [NoteSearch.Hit] {
        let ms = visibleMeetings
        let docs: [NoteSearch.Document] = ms.compactMap { m in
            let kind: NoteKind = FileManager.default.fileExists(atPath: noteURL(m, .full).path) ? .full : .brief
            let urls = [noteURL(m, kind)] + NoteLanguage.allCases.map { translationURL(m, kind, $0) }
            return NoteSearch.Document(id: m.id, title: m.title, texts: urls.map(\.path))
        }
        return (try? await offMain {
            let loaded = docs.map { d in
                NoteSearch.Document(id: d.id, title: d.title, texts: d.texts.compactMap { readTextLossy(URL(fileURLWithPath: $0)) })
            }.filter { !$0.texts.isEmpty }
            return NoteSearch.search(query, in: loaded)
        }) ?? []
    }

    /// Which tab a search hit opens: the full notes, or 精要 when there is no full version.
    func noteTab(for m: Meeting) -> String {
        FileManager.default.fileExists(atPath: noteURL(m, .full).path) ? NoteKind.full.rawValue : NoteKind.brief.rawValue
    }

    /// From a chat answer: show that note (a version just created is the current one).
    func openNoteVersion(_ m: Meeting, _ k: NoteKind, _ n: Int) {
        openTabRequest = (m.id, k.rawValue)
        if selection != m.id { selection = m.id }
    }

    func openFromSearch(_ id: String) {
        guard let m = meetings.first(where: { $0.id == id }) else { return }
        openTabRequest = (id, noteTab(for: m))
        if selection != id { selection = id }
    }

    // MARK: - saving an edited note

    /// Write a changed note: the internal Markdown, and the published file in the format it was exported in.
    /// Translations of it are now stale and are removed (re-translated next time).
    func saveNote(_ m: Meeting, _ k: NoteKind, markdown md: String) async throws {
        let internalMD = noteURL(m, k)
        let published = m.outputs[k.rawValue].map { URL(fileURLWithPath: $0) }
        let format = published.flatMap { ExportFormat(rawValue: $0.pathExtension.lowercased()) } ?? .md
        let docx = published != nil && format == .docx ? try Exporter.docxData(markdown: md) : nil   // main thread only
        try await offMain {
            try md.write(to: internalMD, atomically: true, encoding: .utf8)
            if let out = published {
                if let docx { try docx.write(to: out, options: .atomic) } else { try Exporter.write(markdown: md, to: out, format: format) }
            }
        }
        removeTranslations(m, k)
    }

    // MARK: - 所见即所得 editing

    func beginEditing(_ m: Meeting, _ k: NoteKind) {
        editingNote = m.id + "|" + k.rawValue; noteSavedAt = nil
        // The note as it was before this edit session: compared with the final text when editing ends.
        editBaseline = (m.id + "|" + k.rawValue, m, Provenance.strip(readTextLossy(noteURL(m, k)) ?? ""))
    }

    func isEditing(_ m: Meeting, _ k: NoteKind) -> Bool { editingNote == m.id + "|" + k.rawValue }

    /// Called (debounced) while typing. `body` is the edited note without its grey provenance line.
    func autosaveEdit(_ m: Meeting, _ k: NoteKind, body: String, immediately: Bool = false) {
        noteSaveTask?.cancel()
        noteSaveTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            guard let self, !Task.isCancelled else { return }
            let old = readTextLossy(self.noteURL(m, k)) ?? ""
            guard Provenance.strip(old).trimmingCharacters(in: .whitespacesAndNewlines) != body.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            let first = old.components(separatedBy: "\n").first ?? ""
            let md = Provenance.markEdited((Provenance.text(of: first) != nil ? first + "\n\n" : "") + body, how: "手动编辑")
            do {
                try await self.saveNote(m, k, markdown: md); self.noteSavedAt = Date()
            }
            catch { self.errorMessage = String(localized: "纪要没能保存：\(error.localizedDescription)") }
        }
    }

    func endEditing() {
        editingNote = nil
        guard let b = editBaseline else { return }
        editBaseline = nil
        // The last autosave may still be running: wait for it, then learn from the whole session's changes.
        let pending = noteSaveTask
        Task {
            await pending?.value
            let final = editBaselineLatest(b.key) ?? b.old
            if final != b.old { learnFromEdit(b.meeting, old: b.old, new: final) }
        }
    }

    private func editBaselineLatest(_ key: String) -> String? {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let m = meetings.first(where: { $0.id == parts[0] }), let k = NoteKind(rawValue: parts[1]) else { return nil }
        return readTextLossy(noteURL(m, k)).map(Provenance.strip)
    }

    // MARK: - 问答修改纪要

    /// Apply the edit block of an answer to the notes. Each changed note is backed up first (for 撤销).
    func applyQAEdits(_ m: Meeting, itemID: UUID, edits: [NoteEdit], scope: [NoteKind]) async -> [QANoteChange] {
        var changes: [QANoteChange] = []
        let byKind = Dictionary(grouping: edits) { $0.kind ?? (scope.count == 1 ? scope[0] : .full) }
        for (k, es) in byKind.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let old = readTextLossy(noteURL(m, k)) else {
                changes.append(QANoteChange(kind: k, applied: 0, failed: es.map(\.find), backup: "")); continue
            }
            let r = QAEdits.apply(es, to: old)
            guard r.applied > 0 else { changes.append(QANoteChange(kind: k, applied: 0, failed: r.failed, backup: "")); continue }
            let backup = "\(k.rawValue).before-qa-\(itemID.uuidString.prefix(8)).md"
            do {
                try await offMain { try old.write(to: m.folder.appendingPathComponent(backup), atomically: true, encoding: .utf8) }
                try await saveNote(m, k, markdown: Provenance.markEdited(r.text, how: "问答修改"))
                changes.append(QANoteChange(kind: k, applied: r.applied, failed: r.failed, backup: backup))
            } catch {
                changes.append(QANoteChange(kind: k, applied: 0, failed: es.map(\.find), backup: ""))
            }
        }
        return changes
    }

    /// 撤销 a Q&A change: put the note back as it was before that answer.
    func undoQAChange(_ m: Meeting, item: QAItem, change: QANoteChange) {
        let u = m.folder.appendingPathComponent(change.backup)
        guard !change.backup.isEmpty, let old = readTextLossy(u) else { errorMessage = String(localized: "找不到修改前的备份，无法撤销。"); return }
        Task {
            do {
                try await saveNote(m, change.kind, markdown: old)
                setQAChanges(m, item.id) { cs in
                    for i in cs.indices where cs[i].kind == change.kind && cs[i].backup == change.backup { cs[i].undone = true }
                }
            } catch { errorMessage = String(localized: "撤销失败：\(error.localizedDescription)") }
        }
    }

    // MARK: - switching model service

    /// Switch service, keeping each service's own model name and address (switching away and back must not
    /// reset a service's model to the preset default).
    func switchProvider(to id: String) {
        guard let p = allPresets.first(where: { $0.id == id }), id != provider.presetID else { return }
        let d = UserDefaults.standard
        var models = d.dictionary(forKey: "providerModels") as? [String: String] ?? [:]
        var urls = d.dictionary(forKey: "providerBaseURLs") as? [String: String] ?? [:]
        if !provider.model.isEmpty { models[provider.presetID] = provider.model }
        if !provider.baseURL.isEmpty { urls[provider.presetID] = provider.baseURL }
        d.set(models, forKey: "providerModels"); d.set(urls, forKey: "providerBaseURLs")
        provider = p.isCustom ? ProviderSettings(presetID: id, baseURL: p.baseURL, model: p.defaultModel)
                              : ProviderSettings(presetID: id, baseURL: urls[id] ?? p.baseURL, model: models[id] ?? p.defaultModel)
    }
}
