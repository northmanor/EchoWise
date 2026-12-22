import Foundation
import EchoWiseCore

/// 设置 → 纪要默认 → 生成纪要后自动删除 (自动模式 / 手动模式 separately).
extension AppModel {
    static func afterNotesKey(auto: Bool) -> String { auto ? "afterNotesDeleteAuto" : "afterNotesDeleteManual" }

    func afterNotesDeletion(auto: Bool) -> AfterNotesDeletion {
        guard let d = UserDefaults.standard.data(forKey: Self.afterNotesKey(auto: auto)) else { return .init() }
        return (try? JSONDecoder().decode(AfterNotesDeletion.self, from: d)) ?? .init()
    }

    func setAfterNotesDeletion(_ o: AfterNotesDeletion, auto: Bool) {
        if let d = try? JSONEncoder().encode(o) { UserDefaults.standard.set(d, forKey: Self.afterNotesKey(auto: auto)) }
        objectWillChange.send()
    }

    /// Right after 生成纪要 succeeded: move the chosen files to the Trash (only when 完整版 or 精要 exists).
    func deleteAfterNotes(_ id: String) {
        guard let m = meetings.first(where: { $0.id == id }) else { return }
        let o = afterNotesDeletion(auto: m.autoRecorded == true)
        guard o.any, [NoteKind.full, .brief].contains(where: { FileManager.default.fileExists(atPath: noteURL(m, $0).path) }) else { return }
        Task {
            do {
                let updated = try await offMain { () -> Meeting in var x = m; _ = try Cleanup.deleteAfterNotes(o, from: &x); return x }
                edit(id) { cur in
                    cur.audioCleared = updated.audioCleared; cur.hasSystemAudio = updated.hasSystemAudio; cur.parts = updated.parts
                    cur.transcriptsCleared = updated.transcriptsCleared; cur.outputs = updated.outputs
                    cur.error = String(localized: "提示：纪要已生成，已按设置把\(o.labels.joined(separator: String(localized: "、")))移到废纸篓（需要时可从废纸篓恢复）。")
                }
                refreshStorage()
            } catch {
                edit(id) { $0.error = String(localized: "提示：纪要已生成，但按设置自动删除文件时出错：\(error.localizedDescription)") }
            }
        }
    }
}
