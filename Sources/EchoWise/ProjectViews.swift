import AppKit
import EchoWiseCore
import SwiftUI

/// Choose the project folder a new meeting belongs to: the last 10 used folders (most recent first, click to
/// pick, names only — hover shows the full path) plus 「选择其他文件夹…」. The binding is fixed afterwards.
struct ProjectPicker: View {
    @EnvironmentObject var model: AppModel
    @Binding var project: URL?
    var title = String(localized: "所属项目（必选）")
    /// Pre-select the most recently used folder.
    var preselect = true
    /// Called when the USER picks a folder (a row click or the dialog), as opposed to the automatic preselection.
    var onUserPick: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button { choose() } label: { Label("选择其他文件夹…", systemImage: "folder.badge.plus") }
            }
            let recents = Array(model.recentProjects.prefix(10))
            if recents.isEmpty && project == nil {
                Text("还没有用过的项目文件夹，点右上角选择一个。").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        // A folder picked from the dialog that is not in the history yet shows on top.
                        if let p = project, !recents.contains(p.standardizedFileURL.path) { row(p.standardizedFileURL.path, selected: true) }
                        ForEach(recents, id: \.self) { path in row(path, selected: project?.standardizedFileURL.path == path) }
                    }
                }
                .frame(minHeight: 120, maxHeight: 230)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }
            if let p = project {
                Text("会议文件将保存到「\(model.projectName(p.standardizedFileURL.path))」下的「\(Meeting.projectNotesDir)」；之后可在左侧右键「移动到项目」。原始录音保存在 EchoWise 应用数据中。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            if preselect, project == nil, let last = model.recentProjects.first { project = URL(fileURLWithPath: last, isDirectory: true) }
        }
    }

    private func row(_ path: String, selected: Bool) -> some View {
        Button {
            project = URL(fileURLWithPath: path, isDirectory: true)
            onUserPick?()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "folder").foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(model.projectName(path)).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                Spacer()
                if path == model.recentProjects.first { Text("最近使用").font(.caption2).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.14) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = String(localized: "选择项目")
        p.message = String(localized: "选择这场会议所属的项目文件夹，转录稿和纪要会保存在其下的「\(Meeting.projectNotesDir)」中")
        if p.runModal() == .OK, let u = p.url { project = u; onUserPick?() }
    }
}

/// Shown after the user picks audio files to import (file dialog or drag & drop).
struct ImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let files: [URL]
    @State private var project: URL?
    @AppStorage("autoRunDefault") private var autoRun = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导入 \(files.count) 个音频").font(.title2.bold())
            ForEach(files, id: \.self) { Text($0.lastPathComponent).font(.callout).foregroundStyle(.secondary) }
            ProjectPicker(project: $project)
            AutoRunToggle(isOn: $autoRun, afterImport: true)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("导入") { if let p = project { model.importAudio(files, project: p, autoRun: autoRun) }; dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(project == nil)
            }
        }.padding(24).frame(width: 520)
    }
}

/// "Run all three steps automatically" switch, shared by the record and import sheets.
struct AutoRunToggle: View {
    @EnvironmentObject var model: AppModel
    @Binding var isOn: Bool
    var afterImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(afterImport ? "导入后自动执行：转录 → 纠错 → 生成纪要" : "结束录音后自动执行：转录 → 纠错 → 生成纪要", isOn: $isOn)
            Text((model.autoCorrect ? String(localized: "纠错自动采纳把握高的建议；") : String(localized: "纠错环节如有需要确认的词会弹框，确认后继续；"))
                 + (model.autoNotes ? "" : String(localized: "纪要需手动生成（设置 →「录音与自动模式」可改）；"))
                 + String(localized: "纪要按上次选择的类型（\(model.defaultNoteKinds.map(\.uiKindName).joined(separator: "、"))）和格式（\(model.defaultFormat.rawValue)）生成。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Read-only project line in the meeting detail. Only legacy meetings (no project yet) can be bound, once.
struct ProjectLine: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    @State private var legacyPick: URL?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
            if let p = meeting.projectPath {
                Text("项目：\(model.projectName(p))").foregroundStyle(.secondary)
                Text(p).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(p)
                Spacer()
                Button("打开项目文件夹") { model.openProjectFolder(meeting) }
                    .help("在访达中打开这场会议所属的项目文件夹")
                Button("打开会议文件夹") {
                    if let d = meeting.outputDir {
                        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([d])
                    }
                }
            } else {
                Text("这场会议还没有所属项目（旧数据），转录前需要指定一次，指定后不可更改。").foregroundStyle(.orange)
                Spacer()
                Button("指定项目…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { model.bindLegacy(meeting, to: u) }
                }
            }
        }.font(.callout)
    }
}
