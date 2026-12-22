import Foundation
import EchoWiseCore

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}

/// Disk use of EchoWise (toolbar) and 设置 → 清除历史.
extension AppModel {
    struct CleanupResult: Identifiable {
        let id = UUID()
        var mode: CleanupMode
        var done: [String] = []          // meeting titles
        var skipped: [String] = []       // "title：why"
        var failed: [String] = []        // "title：error"
        var freed: Int64 = 0
    }

    /// Re-measure every meeting's files off the main thread (toolbar total and the 清除历史 dashboard).
    /// Until 设置 → 清除历史 is opened (`includeProjects`), only EchoWise's own data folder is measured, so launching
    /// never reaches into project folders elsewhere (OneDrive, external disks…) and triggers no access prompts.
    func refreshStorage(includeProjects: Bool = false) {
        if includeProjects { storageIncludesProjects = true }
        let full = storageIncludesProjects
        let ms = meetings
        storageTask?.cancel()
        storageTask = Task { [weak self] in
            let usage = (try? await offMain { Dictionary(uniqueKeysWithValues: ms.map { ($0.id, Cleanup.usage($0, includeOutput: full)) }) }) ?? [:]
            guard let self, !Task.isCancelled else { return }
            self.usage = usage
        }
    }

    /// All meetings, archived ones included.
    var storageTotal: MeetingUsage { usage.values.reduce(MeetingUsage(), +) }

    /// Why this meeting cannot be cleaned up right now, or nil.
    func cleanupBlocker(_ m: Meeting) -> String? {
        if m.id == recordingID { return String(localized: "正在录音") }
        if busy[m.id] != nil || runs[m.id] != nil { return String(localized: "有步骤正在运行") }
        if pendingSuspects?.meetingID == m.id { return String(localized: "纠错确认中") }
        if pendingReview?.meetingID == m.id { return String(localized: "复核纠错中") }
        return nil
    }

    /// Run the cleanup on the given meetings, one by one. Files go to the Trash.
    func cleanup(_ ids: [String], mode: CleanupMode) async -> CleanupResult {
        var r = CleanupResult(mode: mode)
        for id in ids {
            guard let m = meetings.first(where: { $0.id == id }) else { continue }
            if let why = cleanupBlocker(m) { r.skipped.append("「\(m.title)」：\(why)"); continue }
            let before = usage[id] ?? Cleanup.usage(m)
            do {
                if mode == .all {
                    let store = self.store
                    _ = try await offMain { try store.trash(m) }
                    meetings.removeAll { $0.id == id }
                    usage[id] = nil
                    r.freed += before.total
                } else {
                    let original = m
                    let (freedBytes, cleaned) = try await offMain { () throws -> (Int64, Meeting) in
                        var c = original
                        let f = try Cleanup.apply(mode, to: &c)
                        return (f, c)
                    }
                    var copy = cleaned
                    let note = mode == .audio ? String(localized: "提示：录音文件已在「清除历史」中删除（已移到废纸篓），不能再重新转录。")
                        : String(localized: "提示：录音和原始稿、纠错稿已在「清除历史」中删除（已移到废纸篓），纪要保留。")
                    copy.error = note
                    update(copy)
                    usage[id] = Cleanup.usage(copy)
                    r.freed += freedBytes
                }
                r.done.append(m.title)
            } catch {
                r.failed.append("「\(m.title)」：\(error.localizedDescription)")
            }
        }
        if let sel = selection, !meetings.contains(where: { $0.id == sel }) { selection = visibleMeetings.first?.id }
        refreshStorage(includeProjects: true)
        return r
    }
}
