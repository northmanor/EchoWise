import AppKit
import EchoWiseCore
import SwiftUI

/// 设置 → 导出与导入 (see `DataTransfer`): runs off the main thread, progress and result shown live.
@MainActor
final class DataTransferState: ObservableObject {
    enum Phase: Equatable { case idle, running, finished }
    @Published var phase: Phase = .idle
    @Published var fraction = 0.0
    @Published var current = ""
    @Published var report: DataTransfer.Report?
    @Published var error: String?
    @Published var languageChanged = false

    func begin() { phase = .running; fraction = 0; current = ""; report = nil; error = nil; languageChanged = false }

    /// Called from the worker thread; never lets the bar go backwards.
    nonisolated func progressHandler() -> DataTransfer.Progress {
        { [weak self] f, s in
            Task { @MainActor in
                guard let self, self.phase == .running, f >= self.fraction else { return }
                self.fraction = f; self.current = s
            }
        }
    }
}

extension AppModel {
    /// Why export / import is not possible right now (nil = it is).
    var transferBlocker: String? {
        if recordingID != nil { return String(localized: "正在录音，录音结束后再导出或导入。") }
        if !busy.isEmpty { return String(localized: "有会议步骤正在运行，完成后再导出或导入。") }
        return nil
    }

    func runExport(to parent: URL, sections: Set<DataTransfer.Section>, state: DataTransferState) {
        state.begin()
        let ms = meetings.filter { $0.id != recordingID }, entries = projectEntries, version = Self.appVersion
        let progress = state.progressHandler()
        Task {
            do {
                let r = try await offMain {
                    try DataTransfer.export(to: parent, sections: sections, meetings: ms, projectEntries: entries,
                                            appVersion: version, progress: progress)
                }
                state.fraction = 1; state.report = r
            } catch { state.error = String(localized: "导出失败：\(error.localizedDescription)") }
            state.phase = .finished
        }
    }

    func runImport(from folder: URL, sections: Set<DataTransfer.Section>, projects: Set<String>, state: DataTransferState) {
        state.begin()
        let progress = state.progressHandler()
        Task {
            do {
                let r = try await offMain {
                    try DataTransfer.importBackup(from: folder, sections: sections, projects: projects, progress: progress)
                }
                applyImported(r, sections: sections)
                state.fraction = 1; state.report = r.report; state.languageChanged = r.languageChanged
            } catch { state.error = String(localized: "导入失败：\(error.localizedDescription)") }
            state.phase = .finished
        }
    }

    /// The files and UserDefaults changed underneath: bring the in-memory state up to date.
    private func applyImported(_ r: DataTransfer.ImportResult, sections: Set<DataTransfer.Section>) {
        let d = UserDefaults.standard
        if sections.contains(.meetings) {
            for e in r.projectEntries where !projectEntries.contains(where: { $0.path == e.path }) { projectEntries.append(e) }
            saveProjectEntries()
            tags = TagStore.load()
        }
        if sections.contains(.userSettings) {
            recentProjects = d.stringArray(forKey: "recentProjects") ?? []
            meetingLanguage = MeetingLanguage.current
        }
        if sections.contains(.providers) {
            customProviders = Self.loadCustomProviders()
            if let data = d.data(forKey: "provider"), let p = try? JSONDecoder().decode(ProviderSettings.self, from: data) { provider = p }
        }
        if sections.contains(.recording) {
            captureSystemAudio = d.object(forKey: "captureSystemAudio") as? Bool ?? true
            autoNotify = d.bool(forKey: "autoNotify")
            autoCorrect = d.object(forKey: "autoCorrect") as? Bool ?? true
            autoNotes = d.object(forKey: "autoNotes") as? Bool ?? true
            reviewAfterAuto = d.object(forKey: "reviewAfterAuto") as? Bool ?? true
            learnFromEdits = d.object(forKey: "learnFromEdits") as? Bool ?? true
            autoConfig = d.data(forKey: "autoConfig").flatMap { try? JSONDecoder().decode(AutoRecordConfig.self, from: $0) } ?? AutoRecordConfig()
            autoMode = d.bool(forKey: "autoMode")
        }
        reload()
        objectWillChange.send()
    }
}

/// 设置 → 导出与导入.
struct DataTransferSettingsView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var exportState = DataTransferState()
    @StateObject private var importState = DataTransferState()
    @State private var exportSections = Set(DataTransfer.Section.allCases)
    @State private var backup: URL?
    @State private var manifest: DataTransfer.Manifest?
    @State private var importSections: Set<DataTransfer.Section> = []
    @State private var importProjects: Set<String> = []
    @State private var pickError: String?

    private var running: Bool { exportState.phase == .running || importState.phase == .running }

    var body: some View {
        Form {
            Section {
                Text("把本机 EchoWise 的会议数据和各项设置导出到一个文件夹（例如放进 OneDrive 或移动硬盘），重装应用或换电脑后选这个文件夹即可导入。")
                Text("不包含：API Key（导入后在「模型」里重新填写）、录音文件、「清除历史」。")
                    .font(.caption).foregroundStyle(.secondary)
                if let why = model.transferBlocker { Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            exportSection
            importSection
        }
        .formStyle(.grouped)
    }

    // MARK: export

    private var exportSection: some View {
        Section("导出") {
            ForEach(DataTransfer.Section.allCases) { s in
                Toggle(s.title, isOn: binding(s, in: $exportSections)).disabled(running)
                if s == .meetings, exportSections.contains(.meetings) {
                    Text("共 \(model.meetings.count) 场会议、\(model.knownProjects.count) 个项目：包括会议内容文件（原始稿、纠错稿、纪要、问答等）和项目文件夹里「00会议纪要」下的文件。")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
                }
            }
            HStack {
                Button("导出到文件夹…") { pickExportFolder() }
                    .disabled(running || exportSections.isEmpty || model.transferBlocker != nil)
                Spacer()
            }
            TransferProgressView(state: exportState, isExport: true)
        }
    }

    private func pickExportFolder() {
        Self.chooseFolder(prompt: String(localized: "导出到这里"),
                          message: String(localized: "选择存放备份的位置，EchoWise 会在里面新建一个「EchoWise 备份 日期」文件夹。"),
                          canCreate: true, rememberKey: "transferExportFolder") { u in
            model.runExport(to: u, sections: exportSections, state: exportState)
        }
    }

    /// Folder chooser for export / import. Shown as a sheet on the Settings window instead of a blocking
    /// `runModal()` (which froze the Settings window while browsing), and starting in the last folder used here
    /// or else the local Documents folder, not wherever the system panel was last (often a synced cloud folder).
    static func chooseFolder(prompt: String, message: String, canCreate: Bool, rememberKey: String,
                             completion: @escaping (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.canCreateDirectories = canCreate; p.treatsFilePackagesAsDirectories = false
        p.prompt = prompt; p.message = message
        let fm = FileManager.default
        if let last = UserDefaults.standard.string(forKey: rememberKey), fm.fileExists(atPath: last) {
            p.directoryURL = URL(fileURLWithPath: last, isDirectory: true)
        } else {
            p.directoryURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        }
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .OK, let u = p.url else { return }
            UserDefaults.standard.set(u.deletingLastPathComponent().path, forKey: rememberKey)
            completion(u)
        }
        if let w = NSApp.keyWindow { p.beginSheetModal(for: w, completionHandler: done) } else { p.begin(completionHandler: done) }
    }

    // MARK: import

    private var importSection: some View {
        Section("导入") {
            HStack {
                Button(manifest == nil ? "选择备份文件夹…" : "换一个备份文件夹…") { pickBackup() }.disabled(running)
                if let b = backup { Text(b.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                Spacer()
            }
            if let e = pickError { Text(e).foregroundStyle(.red).font(.caption) }
            if let m = manifest {
                Text("导出于 \(m.created.formatted(date: .abbreviated, time: .shortened))\(m.app.isEmpty ? "" : " · EchoWise \(m.app)")：请勾选要导入的内容（默认全部）。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(m.sections) { s in
                    Toggle(s.title, isOn: binding(s, in: $importSections)).disabled(running)
                    if s == .meetings, importSections.contains(.meetings) { projectList(m) }
                }
                Text("已在本机的会议（同一会议编号）保留不动；项目文件夹里已有的同名文件不覆盖；纠错词库、彩色标签和自定义模型服务合并；其余设置以备份为准。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("开始导入") {
                        if let b = backup { model.runImport(from: b, sections: importSections, projects: importProjects, state: importState) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(running || importSections.isEmpty || model.transferBlocker != nil
                              || (importSections == [.meetings] && importProjects.isEmpty))
                    Spacer()
                }
            }
            TransferProgressView(state: importState, isExport: false)
            if importState.languageChanged, importState.phase == .finished {
                HStack {
                    Text("界面语言已改为备份里的设置，重新打开 EchoWise 后生效。").font(.caption)
                    Button("立即重新打开") { AppLanguage.relaunch() }.controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private func projectList(_ m: DataTransfer.Manifest) -> some View {
        let unassigned = m.meetingCount - m.projects.reduce(0) { $0 + $1.meetingIDs.count }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(m.projects) { p in
                Toggle(isOn: binding(p.path, in: $importProjects)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(p.name)（\(p.meetingIDs.count) 场会议）")
                        Text(DataTransfer.targetPath(p.path, oldHome: m.home)).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }.disabled(running)
            }
            if unassigned > 0 {
                Toggle("未归属项目的会议（\(unassigned) 场）", isOn: binding("", in: $importProjects)).disabled(running)
            }
        }
        .padding(.leading, 20)
    }

    private func pickBackup() {
        Self.chooseFolder(prompt: String(localized: "选择"),
                          message: String(localized: "选择导出时生成的「EchoWise 备份 …」文件夹。"),
                          canCreate: false, rememberKey: "transferImportFolder") { u in loadBackup(u) }
    }

    private func loadBackup(_ u: URL) {
        pickError = nil; importState.phase = .idle
        do {
            let m = try DataTransfer.readManifest(u)
            backup = u; manifest = m
            importSections = Set(m.sections)          // everything ticked by default
            importProjects = Set(m.projects.map(\.path) + [""])
        } catch {
            backup = nil; manifest = nil; pickError = error.localizedDescription
        }
    }

    private func binding<T: Hashable>(_ v: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(v) },
                set: { on in if on { set.wrappedValue.insert(v) } else { set.wrappedValue.remove(v) } })
    }
}

/// Live percentage while running; what was done when finished.
private struct TransferProgressView: View {
    @ObservedObject var state: DataTransferState
    let isExport: Bool

    var body: some View {
        switch state.phase {
        case .idle: EmptyView()
        case .running:
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: state.fraction)
                HStack {
                    Text(running(Int((state.fraction * 100).rounded(.down)))).monospacedDigit()
                    Text(state.current).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }.font(.caption)
            }
        case .finished:
            if let e = state.error {
                Label(e, systemImage: "xmark.octagon").foregroundStyle(.red)
            } else if let r = state.report {
                VStack(alignment: .leading, spacing: 4) {
                    Label(r.failures.isEmpty ? (isExport ? String(localized: "导出完成 100%") : String(localized: "导入完成 100%"))
                          : (isExport ? String(localized: "导出完成，有 \(r.failures.count) 项没有成功") : String(localized: "导入完成，有 \(r.failures.count) 项没有成功")),
                          systemImage: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.failures.isEmpty ? .green : .orange)
                    Text(summary(r)).font(.caption)
                    if !r.failures.isEmpty {
                        ScrollView {
                            Text(r.failures.joined(separator: "\n")).font(.caption2).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }.frame(maxHeight: 80)
                    }
                    if let f = r.folder {
                        HStack {
                            Text(f.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func running(_ pct: Int) -> String {
        isExport ? String(localized: "正在导出 \(pct)%") : String(localized: "正在导入 \(pct)%")
    }

    private func summary(_ r: DataTransfer.Report) -> String {
        var parts: [String] = []
        if r.meetings > 0 || r.projects > 0 || r.meetingsSkipped > 0 {
            parts.append(String(localized: "会议 \(r.meetings) 场、项目 \(r.projects) 个、文件 \(r.files) 个"))
        }
        if r.meetingsSkipped > 0 { parts.append(String(localized: "已在本机的会议 \(r.meetingsSkipped) 场未改动")) }
        if r.settings.contains(.glossary) || r.glossaryTerms > 0 { parts.append(String(localized: "纠错词库 \(r.glossaryTerms) 条")) }
        let s = r.settings.filter { $0 != .glossary && $0 != .meetings }
        if !s.isEmpty { parts.append(String(localized: "设置：\(s.map { $0.shortTitle }.joined(separator: String(localized: "、")))")) }
        return parts.joined(separator: String(localized: "；"))
    }
}

extension DataTransfer.Section {
    var shortTitle: String {
        switch self {
        case .meetings: return String(localized: "会议数据")
        case .glossary: return String(localized: "纠错词库")
        case .noteDefaults: return String(localized: "纪要默认")
        case .userSettings: return String(localized: "用户设置")
        case .providers: return String(localized: "大模型服务")
        case .recording: return String(localized: "录音与自动模式")
        }
    }
}
