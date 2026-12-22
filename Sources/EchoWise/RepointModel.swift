import AppKit
import EchoWiseCore

/// 重新指定项目文件夹: point a project at another local folder (e.g. the project folder you already keep your
/// documents in) and move every meeting of it there, so project files and meeting notes live together.
extension AppModel {
    /// `cd '<path>'` for Terminal: quoted, so spaces and the parentheses in "My Docs(OneDrive)" are not
    /// read as glob patterns ("zsh: no matches found").
    static func cdCommand(_ path: String) -> String { "cd '" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func copyCdCommand(_ m: Meeting) {
        guard let u = notesFolder(m) else { errorMessage = String(localized: "这场会议还没有所属项目，没有会议文件夹。"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.cdCommand(u.path), forType: .string)
    }

    func openProjectFolder(_ m: Meeting) {
        guard let p = m.projectPath, FileManager.default.fileExists(atPath: p) else {
            errorMessage = String(localized: "找不到这场会议的项目文件夹（可能已被移动或删除）。"); return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: p, isDirectory: true))
    }

    var homeProjectPath: String { AppPaths.homeProject.standardizedFileURL.path }

    /// Ask for the new folder, confirm, then move. `path` = the project's current folder.
    func chooseNewProjectFolder(_ path: String) {
        guard path != homeProjectPath else {
            errorMessage = String(localized: "「主页」是一键录音的默认项目，不能重新指定。可以把其中的会议右键「移动到项目」。"); return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "指定为项目文件夹")
        panel.message = String(localized: "为项目「\(projectName(path))」选择新的文件夹（例如你已有的项目资料文件夹）")
        panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let new = url.standardizedFileURL.path
        guard new != path else { return }
        if let other = knownProjects[new] {
            errorMessage = String(localized: "这个文件夹已经是项目「\(other)」了。想合并的话，可以把会议右键「移动到项目」。"); return
        }
        let ms = meetings(inProject: path)
        let alert = NSAlert()
        alert.messageText = String(localized: "把项目「\(projectName(path))」改为使用这个文件夹？")
        alert.informativeText = String(localized: "新文件夹：\(new)") + "\n\n"
            + (ms.isEmpty ? String(localized: "这个项目还没有会议，只改项目指向的文件夹。")
               : String(localized: "这个项目的 \(ms.count) 场会议（含已归档的）会连同转录稿、纠错稿、纪要、问答记录一起，按原来的结构移到新文件夹的「\(Meeting.projectNotesDir)」下，旧文件夹里不再保留这些会议的文件。"))
            + "\n" + String(localized: "旧文件夹本身和里面的其他文件不会动。项目名称保持不变。")
        alert.addButton(withTitle: String(localized: "重新指定并移动"))
        alert.addButton(withTitle: String(localized: "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        repointProject(from: path, to: URL(fileURLWithPath: new, isDirectory: true))
    }

    func repointProject(from old: String, to newURL: URL) {
        let ms = meetings(inProject: old)
        if ms.contains(where: { $0.id == recordingID }) { errorMessage = String(localized: "项目里有会议正在录音，请先结束录音。"); return }
        if ms.contains(where: { busy[$0.id] != nil }) { errorMessage = String(localized: "项目里有会议正在转录 / 纠错 / 生成纪要，请等它完成后再操作。"); return }
        let new = newURL.standardizedFileURL.path
        let name = projectName(old)
        let store = self.store
        for m in ms { busy[m.id] = "正在移到新的项目文件夹"; relocating.insert(m.id) }
        Task {
            var failed: [String] = []
            for m in ms {
                do {
                    let r = try await offMain { try store.relocate(m, to: newURL, copy: false) }
                    if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = r }
                } catch { failed.append("「\(m.title)」：\(error.localizedDescription)") }
                busy[m.id] = nil; relocating.remove(m.id)
            }
            // The project keeps its name; it now lives at the new folder (kept at the old one only if a meeting stayed).
            let stayed = !meetings(inProject: old).isEmpty
            var entries = projectEntries
            let created = entries.first { $0.path == old }?.created ?? Date()
            if !stayed { entries.removeAll { $0.path == old } }
            if !entries.contains(where: { $0.path == new }) { entries.append(ProjectEntry(path: new, name: name, created: created)) }
            projectEntries = entries
            if let d = try? JSONEncoder().encode(projectEntries) { UserDefaults.standard.set(d, forKey: "projectEntries") }
            if !stayed { recentProjects.removeAll { $0 == old } }
            rememberProject(newURL)
            if failed.isEmpty {
                errorMessage = nil
            } else {
                errorMessage = String(localized: "有 \(failed.count) 场会议没能移动，仍留在旧文件夹：\n\(failed.joined(separator: "\n"))")
            }
        }
    }
}
