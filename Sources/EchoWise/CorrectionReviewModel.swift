import Foundation
import EchoWiseCore
import UserNotifications

/// 自动纠错后的复核 + 从人工校对中学习（纠错词库越用越准）.
extension AppModel {
    // MARK: - 复核

    func openReview(_ m: Meeting) {
        guard let q = store.loadJSON(ReviewQueue.self, from: m.reviewURL), !q.items.isEmpty else {
            edit(m.id) { $0.pendingReview = nil }
            errorMessage = String(localized: "这场会议没有待复核的纠错词了。")
            return
        }
        pendingReview = (m.id, q)
    }

    func hasReview(_ m: Meeting) -> Bool { FileManager.default.fileExists(atPath: m.reviewURL.path) }

    /// Review answered. The corrected text (and any notes written from it) are updated in place, and every answer
    /// a person gave is learned. `records` are the person's final decisions, per spelling.
    func applyReview(_ records: [DecisionRecord], queue: ReviewQueue, to m: Meeting) {
        let id = m.id
        pendingReview = nil
        let auto = queue.autoApplied
        // What the text currently has for each original spelling (auto pass) vs. what the person chose.
        var replace: [(from: String, to: String)] = []
        var changed = 0
        for item in queue.items {
            let s = item.suspect
            let mine = records.filter { s.terms.contains($0.original) }
            guard let r = mine.first, r.option != .skip else { continue }
            let applied = auto[s.id]   // nil = still as transcribed
            let target = (r.option == .keep) ? nil : r.chosen
            if applied != target { changed += 1 }
            for term in s.terms {
                let now = applied ?? term
                let want = target ?? term
                if now != want { replace.append((now, want)) }
            }
        }
        let learned = records.filter { $0.option != .skip && $0.remember }
        learned.forEach { glossary.record($0) }
        glossary.recordStats(id) {
            $0.reviewed = ($0.reviewed ?? 0) + learned.count
            $0.changedByUser = ($0.changedByUser ?? 0) + changed
            $0.needReview = 0
        }
        let g = glossary, store = store, pairs = replace.sorted { $0.from.count > $1.from.count }
        let notes = NoteKind.allCases.map { noteURL(m, $0) }
        busy[id] = "应用纠错"
        Task {
            do {
                let touchedNotes = try await offMain { () -> Bool in
                    var any = false
                    func fix(_ s: String) -> String {
                        var out = s
                        for (from, to) in pairs where !from.isEmpty {
                            out = out.replacingOccurrences(of: from, with: to)
                        }
                        return out
                    }
                    if !pairs.isEmpty, let c = try? String(contentsOf: m.correctedURL, encoding: .utf8) {
                        let n = fix(c)
                        if n != c { try n.write(to: m.correctedURL, atomically: true, encoding: .utf8); _ = try m.publish(n, as: "纠错稿.txt") }
                    }
                    // Notes already written from the corrected text: the same spellings are fixed there too.
                    if !pairs.isEmpty {
                        for u in notes {
                            guard let t = try? String(contentsOf: u, encoding: .utf8) else { continue }
                            let n = fix(t)
                            if n != t { try n.write(to: u, atomically: true, encoding: .utf8); any = true }
                        }
                    }
                    if !learned.isEmpty { try store.appendDecisions(learned) }
                    try store.saveGlossary(g)
                    try? FileManager.default.removeItem(at: m.reviewURL)
                    return any
                }
                busy[id] = nil
                edit(id) { $0.pendingReview = nil; $0.error = nil }
                if touchedNotes, let cur = meetings.first(where: { $0.id == id }) { republishNotes(cur) }
                var msg = String(localized: "复核完成：\(learned.count) 条写进纠错词库")
                if changed > 0 { msg += String(localized: "，改动了 \(changed) 处自动纠错的结果") }
                msg += touchedNotes ? String(localized: "，已同步修改纪要。") : String(localized: "。")
                edit(id) { $0.error = String(localized: "提示：\(msg)") }
            } catch {
                busy[id] = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Later: keep the review, close the sheet.
    func postponeAutoReview() { pendingReview = nil }

    /// Drop the review: the automatic result stands, nothing is learned.
    func discardReview(_ m: Meeting) {
        pendingReview = nil
        try? FileManager.default.removeItem(at: m.reviewURL)
        edit(m.id) { $0.pendingReview = nil; if let e = $0.error, e.contains("复核纠错") || e.contains(String(localized: "复核纠错")) { $0.error = nil } }
    }

    /// Re-export each generated note in the format it was published in (after the review changed it).
    func republishNotes(_ m: Meeting) {
        for k in NoteKind.allCases where m.outputs[k.rawValue] != nil {
            guard let md = readTextLossy(noteURL(m, k)) else { continue }
            Task { try? await saveNote(m, k, markdown: md) }
        }
    }

    func notifyReview(_ title: String, count: Int) {
        guard autoNotify else { return }
        let c = UNMutableNotificationContent()
        c.title = String(localized: "EchoWise：有 \(count) 个纠错词等你确认")
        c.body = String(localized: "「\(title)」已自动纠错，把握低的词保持原样。打开会议点「复核纠错」逐条确认，确认结果会记进纠错词库。")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: - 从手动编辑中学习

    /// A person changed a note by hand: spelling fixes of words that come from the transcript become
    /// 待加入 candidates in 纠错词库 (one click to confirm; nothing is replaced automatically).
    func learnFromEdit(_ m: Meeting, old: String, new: String) {
        guard learnFromEdits else { return }
        let id = m.id, rawURL = m.rawTextURL
        Task {
            let found = (try? await offMain { () -> [EditLearner.Change] in
                let transcript = readTextLossy(rawURL) ?? ""
                guard !transcript.isEmpty else { return [] }
                return EditLearner.changes(old: old, new: new, transcript: transcript)
            }) ?? []
            guard !found.isEmpty else { return }
            let n = glossary.addCandidates(found.map { LearnCandidate(original: $0.original, corrected: $0.corrected, meetingID: id, context: $0.context) })
            if n > 0 {
                saveGlossary()
                edit(id) { $0.error = String(localized: "提示：从你的修改里发现 \(n) 处可能的识别错误，可在 设置 →「纠错词库」→「待加入」一键加入，以后自动改正。") }
            }
        }
    }

    func acceptCandidates(_ ids: [UUID], pack: String = Glossary.defaultPack) {
        let picked = (glossary.candidates ?? []).filter { ids.contains($0.id) }
        ids.forEach { glossary.acceptCandidate($0, pack: pack) }
        saveGlossary()
        let records = picked.map {
            DecisionRecord(meetingID: $0.meetingID, original: $0.original, chosen: $0.corrected, option: .custom,
                           pack: pack, context: $0.context, source: TermSource.edit)
        }
        try? store.appendDecisions(records)
    }

    func dismissCandidates(_ ids: [UUID]) {
        ids.forEach { glossary.dismissCandidate($0) }
        saveGlossary()
    }
}
