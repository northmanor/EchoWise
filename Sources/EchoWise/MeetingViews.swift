import AppKit
import EchoWiseCore
import SwiftUI

/// New recording. Normal: title + project (required) + optional auto-run. 一键录音: starts at once with no
/// required field — only recording and offline transcription happen afterwards; with no folder picked the
/// meeting goes to the default 「主页」 project.
struct RecordingSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var project: URL?
    @State private var starting = false
    /// True only after the user clicked a folder; the automatic「最近使用」preselection does not count, so
    /// 一键录音 without a deliberate choice goes to 主页.
    @State private var userPicked = false
    @AppStorage("autoRunDefault") private var autoRun = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                Text("新录音").font(.title2.bold())
                Spacer()
                quickStart
            }
            TextField("会议主题（用于文件名，如：新能源汽车季度复盘；可不填）", text: $title)
                .textFieldStyle(.roundedBorder).controlSize(.large)
            ProjectPicker(project: $project, onUserPick: { userPicked = true })
            AutoRunToggle(isOn: $autoRun)
            Divider()
            HStack {
                Text("请确保已取得与会者同意后再录音。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button { start(quick: false) } label: { Label("开始录音", systemImage: "record.circle") }
                    .keyboardShortcut(.defaultAction).disabled(project == nil || starting)
            }
        }
        .padding(28).frame(width: 680, height: 640)
    }

    /// Time is short: one tap, nothing to fill in, works without network.
    private var quickStart: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button { start(quick: true) } label: {
                Label("一键开始录音", systemImage: "bolt.circle.fill").font(.headline).padding(.horizontal, 6).padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(starting)
            .help("不用填任何内容，立即开始录音")
            let follow = model.autoConfig.followUp == .recordOnly ? AutoFollowUp.transcribe.title : model.autoConfig.followUp.title
            Text(userPicked && project != nil
                 ? "录音结束后：\(follow)（设置 →「录音与自动模式」可改）\n存入你选中的「\(project!.lastPathComponent)」"
                 : "录音结束后：\(follow)（设置 →「录音与自动模式」可改）\n存入默认项目「主页」（点选下方项目可改存）")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    private func start(quick: Bool) {
        if !quick && project == nil { return }
        starting = true
        Task {
            await model.startRecording(title: title, project: quick && !userPicked ? nil : project,
                                       autoRun: autoRun, transcribeOnly: quick)
            dismiss()
        }
    }
}

/// Live controls shown in the detail page of the meeting being recorded.
struct RecordingPanel: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    @State private var confirmDiscard = false

    var body: some View {
        let paused = meeting.status == .paused
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let level = paused ? 0 : model.recorder.level
            HStack(spacing: 16) {
                Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill")
                    .font(.system(size: 28)).foregroundStyle(paused ? Color.orange : Color.red)
                Text(formatDuration(model.recordedSoFar)).font(.system(size: 32, weight: .light, design: .monospaced))
                ProgressView(value: Double(level)).tint(level > 0.85 ? .red : .accentColor).frame(width: 180)
                Spacer()
                Button { model.togglePause() } label: { Label(paused ? "继续录音" : "暂停", systemImage: paused ? "play.fill" : "pause.fill") }
                Button { model.stopRecording() } label: { Label("结束录音", systemImage: "stop.fill") }
                    .keyboardShortcut(.defaultAction)
                Button(role: .destructive) { confirmDiscard = true } label: { Image(systemName: "trash") }.help("放弃这段录音")
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        }
        .confirmationDialog("放弃这段录音？", isPresented: $confirmDiscard) {
            Button("放弃并删除", role: .destructive) { model.discardRecording() }
        } message: { Text("录音文件会被删除，无法恢复。") }
    }
}

struct MeetingDetailView: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    @State private var tab = "raw"
    @State private var showGenerate = false
    @State private var title = ""
    @State private var context = ""
    @State private var editingTitle = false
    @State private var suggestingTitle = false
    @State private var numberCopied = false
    @State private var reading = false
    @State private var showAttendees = false
    /// 中文 / English on the tab row: nil = the note's own language.
    @State private var noteLang: NoteLanguage?
    @State private var confirmLang: NoteLanguage?
    /// Older version shown on a 完整版 / 精要 tab (nil = the current version).
    @State private var noteVersion: Int?
    @AppStorage("showTranscriptTabs") private var showTranscriptTabs = false
    @FocusState private var titleFocused: Bool

    var m: Meeting { model.meetings.first { $0.id == meeting.id } ?? meeting }

    var body: some View {
        // The whole page scrolls: scroll the header (title, steps, settings) away and the document / chat below
        // fills the window. 「专注阅读」 jumps there in one click.
        GeometryReader { geo in
        ScrollViewReader { proxy in
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 12) {
            Color.clear.frame(height: 0).id("top")
            HStack {
                if editingTitle {
                    TextField("会议标题", text: $title)
                        .font(.title2.bold()).textFieldStyle(.roundedBorder).focused($titleFocused)
                        .onSubmit { commitTitle() }
                        .onChange(of: titleFocused) { _, f in if !f { commitTitle() } }
                    Button("完成") { commitTitle() }
                } else {
                    Text(m.title).font(.title2.bold()).lineLimit(1)
                    Button { title = m.title; editingTitle = true; titleFocused = true } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help("修改会议标题")
                    if model.hasNotesForTitle(m) {
                        Button {
                            suggestingTitle = true
                            Task {
                                if let t = await model.suggestTitle(m) { title = t; editingTitle = true; titleFocused = true }
                                suggestingTitle = false
                            }
                        } label: {
                            if suggestingTitle { ProgressView().controlSize(.small) } else { Image(systemName: "sparkles") }
                        }
                        .buttonStyle(.borderless).disabled(suggestingTitle)
                        .help("AI 根据会议纪要总结标题：建议的标题会放进输入框，按回车或「完成」才保存")
                    }
                }
                Spacer()
                DepartmentBadge(meeting: m)
                MeetingTagsBar(meeting: m)
                numberBadge
                StatusBadge(meeting: m, busy: model.busy[m.id])
                Menu {
                    if stepsFolded {
                        Button("重新转录") { model.transcribe(m) }.disabled(m.projectPath == nil || m.audioCleared == true)
                        Button("重新纠错") { model.detect(m) }.disabled(!FileManager.default.fileExists(atPath: m.rawTextURL.path))
                        if model.hasReview(m) { Button("复核自动纠错…") { model.openReview(m) } }
                        Button("重新生成纪要…") { showGenerate = true }.disabled(!FileManager.default.fileExists(atPath: m.correctedURL.path))
                        Button("从转录开始全部重新执行") { model.runAll(m, manual: true) }.disabled(m.projectPath == nil || m.audioCleared == true)
                        Divider()
                    }
                    Button("打开项目文件夹") { model.openProjectFolder(m) }.disabled(m.projectPath == nil)
                    Button("打开会议文件夹") {
                        if let d = m.outputDir {
                            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([d])
                        }
                    }.disabled(m.outputDir == nil)
                    Divider()
                    let targets = model.relocationTargets(for: m)
                    Menu("移动到项目") {
                        ForEach(targets, id: \.path) { t in Button(t.name) { model.moveRequest = .init(meeting: m, project: t.path) } }
                    }.disabled(m.projectPath == nil || targets.isEmpty || model.busy[m.id] != nil)
                    Menu("复制到项目") {
                        ForEach(targets, id: \.path) { t in Button(t.name) { model.relocate(m, to: t.path, copy: true) } }
                    }.disabled(m.projectPath == nil || targets.isEmpty || model.busy[m.id] != nil)
                    Divider()
                    Button("归档（不删除文件）") { model.setArchived([m], true) }
                    Button("删除会议…", role: .destructive) { model.deleteRequest = .meeting(m) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("打开项目 / 会议文件夹，移动、复制、归档或删除")
                    .disabled(m.id == model.recordingID)
            }
            HStack(spacing: 10) {
                Text("\(m.minuteString) · 时长 \(formatDurationCN(m.duration))\(m.projectPath.map { String(localized: " · 项目 \(model.projectName($0))") } ?? "")\(m.model.isEmpty ? "" : String(localized: " · 转录模型 \(m.model)"))\(m.llmVendor.map { " · \($0)" } ?? "")")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(m.llmVendor.map { String(localized: "这场会议最近一次使用的大模型服务：\($0)") } ?? "")
                Spacer(minLength: 8)
                if let people = m.attendees, !people.isEmpty {
                    Button { showAttendees = true } label: {
                        Label("参会人 \(people.count) 人", systemImage: "person.2").font(.caption)
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("点击查看从 Teams 会议邀请同步来的参会人名单")
                    .popover(isPresented: $showAttendees, arrowEdge: .bottom) { AttendeeList(meeting: m) }
                } else if CalendarReader.authorized && m.id != model.recordingID {
                    Button { model.fillAttendeesFromCalendar(m) } label: { Label("从日历读取参会人", systemImage: "person.2.badge.plus").font(.caption) }
                        .buttonStyle(.borderless)
                        .help("按录音时间在日历里找到这场会议，读取 Teams 邀请里的参会人名单，用于纠正人名")
                }
            }
            if m.projectPath == nil { ProjectLine(meeting: m) }   // legacy meeting: bind a project once
            if m.id == model.recordingID { RecordingPanel(meeting: m) } else if !stepsFolded { steps }
            if let n = m.pendingReview, n > 0, model.busy[m.id] == nil, model.hasReview(m) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.bubble").foregroundStyle(.orange)
                    Text("自动纠错留下 \(n) 个把握低的词等你确认。确认或改正后会写进纠错词库，以后自动改对。")
                        .lineLimit(2)
                    Spacer()
                    Button("复核纠错") { model.openReview(m) }.buttonStyle(.borderedProminent).controlSize(.small)
                }
                .font(.callout)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
            }
            if let e = m.error, !((m.pendingReview ?? 0) > 0 && (e.contains("复核纠错") || e.contains(String(localized: "复核纠错")))) {
                Text(e).foregroundStyle(.red).textSelection(.enabled).lineLimit(4).help(e)
            }
            HStack(spacing: 8) {
                Picker("", selection: $tab) {
                    ForEach(tabs, id: \.id) { t in Text(t.exists ? "\(t.label) ✓" : t.label).tag(t.id) }
                    let n = model.qa[m.id]?.filter { $0.parentID == nil }.count ?? 0
                    Text(n > 0 ? "聊天（\(n)）" : "聊天").tag("qa")
                }.pickerStyle(.segmented).labelsHidden()
                versionMenu
                if noteVersion == nil { langSwitch }
                Button {
                    reading.toggle()
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(reading ? "tabs" : "top", anchor: .top) }
                } label: { Image(systemName: reading ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless)
                    .help(reading ? "回到顶部（显示标题、步骤和设置）" : "专注阅读：把上方区域滚走，下面的内容占满窗口")
            }
            .id("tabs")
            Group {
                if tab == "qa" {
                    MeetingChatPanel(meeting: m, onGenerate: FileManager.default.fileExists(atPath: m.correctedURL.path) && model.busy[m.id] == nil
                                     ? { showGenerate = true } : nil)
                        .id("qa-" + m.id)
                } else {
                    documentPane
                }
            }
            // As tall as the window minus the tab row, so after scrolling down it fills the view.
            .frame(height: max(420, geo.size.height - 70))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        }
        }
        .onAppear {
            title = m.title; context = m.context; model.loadQA(m)
            if let r = model.openTabRequest, r.id == m.id { tab = r.tab; model.openTabRequest = nil }
            fixTab()
        }
        .onChange(of: hidesTranscripts) { _, _ in fixTab() }
        .onChange(of: model.openTabRequest?.tab) { _, _ in
            if let r = model.openTabRequest, r.id == m.id { tab = r.tab; noteVersion = nil; model.openTabRequest = nil }
        }
        .onChange(of: tab) { _, _ in noteVersion = nil }
        .onChange(of: tab) { _, _ in if model.editingNote?.hasPrefix(m.id + "|") == true { model.endEditing() } }
        .onDisappear { if model.editingNote?.hasPrefix(m.id + "|") == true { model.endEditing() } }
        .sheet(isPresented: $showGenerate) { GenerateSheet(meeting: m).environmentObject(model) }
    }

    /// 会议编号 at the top right, with a copy button (or 生成会议编号 for a meeting recorded before numbers existed).
    @ViewBuilder private var numberBadge: some View {
        if let n = m.number {
            HStack(spacing: 4) {
                Image(systemName: "number").foregroundStyle(.secondary)
                Text(n).font(.caption.monospacedDigit()).textSelection(.enabled)
                Button {
                    model.copyMeetingNumber(m); numberCopied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); numberCopied = false }
                } label: {
                    Image(systemName: numberCopied ? "checkmark" : "doc.on.doc").foregroundStyle(numberCopied ? Color.green : Color.accentColor)
                }
                .buttonStyle(.borderless).help("复制会议编号。把它交给你的 AI 助手，就能按编号找到这场会议的纪要文件。")
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
            .help("会议编号")
        } else {
            Button { model.generateMeetingNumber(m) } label: { Label("生成会议编号", systemImage: "number").font(.caption) }
                .buttonStyle(.bordered).controlSize(.small)
                .help("这场会议录于会议编号推出之前，点一下生成编号（按录音开始时间，之后不会再变）")
        }
    }

    private func commitTitle() {
        guard editingTitle else { return }
        model.rename(m, to: title)
        editingTitle = false
    }

    /// Which step a busy label belongs to (排队等待转录 / 转录中 / 检测纠错词 / 生成…).
    private func runningStep(_ b: String?) -> PipelineStep? {
        guard let b else { return nil }
        if b.hasPrefix("生成") { return .notes }   // before the 纠错 check: 「纠错还原稿」 is a note kind
        if b.contains("转录") { return .transcribe }
        if b.contains("纠错") { return .correct }
        return .notes
    }

    private var steps: some View {
        let b = model.busy[m.id]
        let busy = b != nil
        let running = runningStep(b)
        let hasRaw = FileManager.default.fileExists(atPath: m.rawTextURL.path)
        let hasCorrected = FileManager.default.fileExists(atPath: m.correctedURL.path)
        func live(_ step: PipelineStep) -> StepCard.Live? {
            guard running == step, let b else { return nil }
            switch step {
            case .transcribe:
                let paused = model.pausedSteps.contains(m.id)
                return StepCard.Live(label: b, progress: b == "转录中" || paused ? model.progress[m.id] : nil, paused: paused,
                                     canPause: model.runningStep(m.id) == .transcribe && b != "排队等待转录" && b != "保存转录稿")
            case .notes: return StepCard.Live(label: b, progress: model.progress[m.id] ?? 0, showPercent: false)
            case .correct: return StepCard.Live(label: b, progress: nil)
            }
        }
        let controls = StepCard.Controls(
            canStop: model.runningStep(m.id) != nil,
            stop: { model.stopStep(m) }, pause: { model.pauseTranscription(m) }, resume: { model.resumeTranscription(m) })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                StepCard(index: 1, step: .transcribe, state: m.state(of: .transcribe),
                         actionTitle: m.state(of: .transcribe) == .notDone ? "开始转录" : "重新转录",
                         enabled: !busy && m.projectPath != nil, live: live(.transcribe), controls: controls) { model.transcribe(m) }
                StepCard(index: 2, step: .correct, state: m.status == .reviewing ? .notDone : m.state(of: .correct),
                         actionTitle: m.status == .reviewing ? "继续确认纠错词" : (m.state(of: .correct) == .notDone ? "检测纠错词" : "重新纠错"),
                         enabled: !busy && hasRaw, waiting: m.status == .reviewing && !busy, live: live(.correct), controls: controls) {
                    m.status == .reviewing ? model.reopenReview(m) : model.detect(m)
                }
                StepCard(index: 3, step: .notes, state: m.state(of: .notes),
                         actionTitle: m.state(of: .notes) == .notDone ? "生成纪要" : "重新生成",
                         enabled: !busy && hasCorrected && m.projectPath != nil, live: live(.notes), controls: controls) { showGenerate = true }
            }
            HStack {
                Button { model.runAll(m, manual: true) } label: { Label("从转录开始全部重新执行", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(busy || m.projectPath == nil)
                if m.transcribeOnly == true && !model.autoChain.contains(m.id) {
                    Label("一键录音：录音结束后只做本机转录；有网络时可继续「纠错」和「生成纪要」", systemImage: "bolt.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.autoChain.contains(m.id) {
                    let steps = PipelineStep.allCases.prefix { $0 != model.chainUntil[m.id] }.map(\.title) + (model.chainUntil[m.id].map { [$0.title] } ?? [])
                    Label(steps.isEmpty ? String(localized: "自动执行中：转录 → 纠错 → 生成纪要") : String(localized: "自动执行中：\(steps.joined(separator: " → "))"), systemImage: "bolt.fill")
                        .font(.caption).foregroundStyle(.blue)
                }
                Spacer()
            }
        }
    }

    struct DocTab { let id: String; let label: String; let source: URL; let published: URL?; var exists: Bool }

    private var tabs: [DocTab] {
        func tab(_ id: String, _ label: String, _ src: URL, _ pub: URL?) -> DocTab {
            DocTab(id: id, label: label, source: src, published: pub, exists: FileManager.default.fileExists(atPath: src.path))
        }
        var t = [tab("raw", String(localized: "原始稿"), m.rawTextURL, m.outputDir?.appendingPathComponent("原始稿.txt")),
                 tab("corrected", String(localized: "纠错稿"), m.correctedURL, m.outputDir?.appendingPathComponent("纠错稿.txt"))]
        for k in NoteKind.allCases {
            t.append(tab(k.rawValue, k.uiKindName, m.folder.appendingPathComponent("\(k.rawValue).md"),
                         m.outputs[k.rawValue].map { URL(fileURLWithPath: $0) }))
        }
        // Once the notes exist, 原始稿 / 纠错稿 / 纠错还原稿 are hidden (设置 → 纪要默认 → 显示 can bring them back).
        if hidesTranscripts { t.removeAll { ["raw", "corrected", NoteKind.restored.rawValue].contains($0.id) } }
        return t
    }

    /// All three steps done and nothing running: the step cards fold away; re-running is in the 「⋯」 menu.
    private var stepsFolded: Bool {
        model.busy[m.id] == nil && model.runningStep(m.id) == nil && m.status != .reviewing && !model.autoChain.contains(m.id)
            && PipelineStep.allCases.allSatisfy { m.state(of: $0) == .done }
    }

    /// v1 / v2 / v3（当前） on 完整版 / 精要 when the chat created more than one version.
    @ViewBuilder private var versionMenu: some View {
        if let k = NoteKind(rawValue: tab), k != .restored {
            let cur = NoteVersions.current(m, k)
            if cur > 1 {
                Menu {
                    ForEach((1...cur).reversed(), id: \.self) { n in
                        Button { noteVersion = n == cur ? nil : n } label: {
                            let label = n == cur ? String(localized: "v\(n)（当前）") : "v\(n)"
                            if (noteVersion ?? cur) == n { Label(label, systemImage: "checkmark") } else { Text(label) }
                        }
                    }
                } label: { Label("v\(noteVersion ?? cur)", systemImage: "square.stack") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("这份纪要有 \(cur) 个版本，选一个查看；旧版本只读")
            }
        }
    }

    /// 中文 / English at the right end of the tab row (完整版 / 精要 only). Switching to the other language asks first.
    @ViewBuilder private var langSwitch: some View {
        if let k = NoteKind(rawValue: tab), k != .restored, FileManager.default.fileExists(atPath: model.noteURL(m, k).path) {
            let orig = model.originalLanguage(m)
            Picker("", selection: Binding(get: { noteLang ?? orig }, set: { l in
                if l == orig { noteLang = nil } else { confirmLang = l }
            })) {
                ForEach([orig, orig.other], id: \.self) { l in Text(l == orig ? String(localized: "\(l.label)（原文）") : l.label).tag(l) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .confirmationDialog("切换到\(confirmLang?.label ?? "")版本？", isPresented: Binding(get: { confirmLang != nil }, set: { if !$0 { confirmLang = nil } }),
                                titleVisibility: .visible) {
                Button("转为\(confirmLang?.label ?? "")版本") {
                    if let l = confirmLang {
                        noteLang = l
                        if !FileManager.default.fileExists(atPath: model.translationURL(m, k, l).path),
                           model.translating[model.translationKey(m, k, l)] == nil { model.translate(m, k, to: l) }
                    }
                    confirmLang = nil
                }
                Button("取消", role: .cancel) { confirmLang = nil }
            } message: {
                let l = confirmLang ?? .en
                Text(FileManager.default.fileExists(atPath: model.translationURL(m, k, l).path)
                     ? "已有\(l.label)译文，会直接显示。原文不会改动，随时可以切回。"
                     : "大模型会依据\(orig.label)原文生成「\(k.uiKindName)」的\(l.label)版本，需要一点时间。原文不会改动，随时可以切回。")
            }
        }
    }

    private var hidesTranscripts: Bool {
        !showTranscriptTabs && m.state(of: .notes) != .notDone
            && [NoteKind.full, .brief].contains { FileManager.default.fileExists(atPath: m.folder.appendingPathComponent("\($0.rawValue).md").path) }
    }

    /// Keep the selected tab valid when tabs are hidden (e.g. notes just generated).
    private func fixTab() {
        let ids = tabs.map(\.id)
        if tab != "qa", !ids.contains(tab) { tab = ids.first(where: { $0 == NoteKind.full.rawValue }) ?? ids.first ?? "raw" }
    }

    private var documentPane: some View {
        let t = tabs.first { $0.id == tab } ?? tabs[0]
        // Never read the file here (body runs often): AsyncDocumentPane loads it in the background with progress.
        let stamp = ((try? FileManager.default.attributesOfItem(atPath: t.source.path))?[.modificationDate] as? Date)
            .map { String($0.timeIntervalSince1970) } ?? "none"
        let busy = model.busy[m.id] != nil
        let (title, hint, action): (String, String, (String, () -> Void)?) = {
            switch t.id {
            case "raw":
                return (String(localized: "还没有转录稿"), String(localized: "录音结束后点「开始转录」，转录在本机完成。"),
                        m.projectPath != nil && !busy && m.id != model.recordingID ? (String(localized: "开始转录"), { model.transcribe(m) }) : nil)
            case "corrected":
                return (String(localized: "还没有纠错稿"), String(localized: "转录完成后检测纠错词，确认后生成纠错稿。"),
                        FileManager.default.fileExists(atPath: m.rawTextURL.path) && !busy ? (String(localized: "检测纠错词"), { model.detect(m) }) : nil)
            default:
                return (String(localized: "还没有生成「\(t.label)」"), String(localized: "完成纠错后，点「生成纪要」并勾选「\(t.label)」。"),
                        FileManager.default.fileExists(atPath: m.correctedURL.path) && !busy ? (String(localized: "生成纪要"), { showGenerate = true }) : nil)
            }
        }()
        let editable = NoteKind(rawValue: t.id).flatMap { $0 == .restored ? nil : $0 }
        // An older version: read-only, as it was (no edit / translation).
        if let k = editable, let n = noteVersion, n < NoteVersions.current(m, k) {
            let pub = m.outputs[k.rawValue].map { NoteVersions.publishedURL(URL(fileURLWithPath: $0), n) }
            return AnyView(VStack(spacing: 6) {
                Label("正在查看旧版本 v\(n)（只读）。当前版本是 v\(NoteVersions.current(m, k))。", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                AsyncDocumentPane(url: NoteVersions.snapshotURL(m, k, n), fileURL: pub, emptyTitle: String(localized: "找不到这个版本"), emptyHint: "", rich: true)
            }.id("v\(n)-" + m.id + t.id))
        }
        if let k = editable, model.isEditing(m, k) {
            return AnyView(NoteEditorPane(meeting: m, kind: k).id("edit-" + m.id + t.id))
        }
        let pane = AsyncDocumentPane(url: t.source, fileURL: t.published, emptyTitle: title, emptyHint: hint,
                                emptyAction: action.map { (title: $0.0, run: $0.1) }, rich: NoteKind(rawValue: t.id) != nil,
                                onEdit: editable.flatMap { k in busy ? nil : { model.beginEditing(m, k) } })
        // 完整版 / 精要: 中文 ⇄ English on top (the other language is translated on demand).
        if let k = NoteKind(rawValue: t.id), k != .restored {
            return AnyView(BilingualNotePane(meeting: m, kind: k, original: pane, lang: noteLang).id(t.id + stamp + (noteLang?.rawValue ?? "")))
        }
        return AnyView(pane.id(m.id + t.id + stamp))
    }
}

/// One pipeline step with its completion state and a (re-)run button. While the step runs the card
/// is highlighted: a light sweeping around its border, a spinner, the live label and a progress bar.
struct StepCard: View {
    struct Live { var label: String; var progress: Double?; var showPercent = true; var paused = false; var canPause = false }
    /// 暂停 / 继续 (transcription only: the local whisper process can be frozen) and 中断 (every step).
    struct Controls { var canStop = false; var stop: () -> Void = {}; var pause: () -> Void = {}; var resume: () -> Void = {} }
    let index: Int
    let step: PipelineStep
    let state: StepState
    let actionTitle: LocalizedStringKey
    let enabled: Bool
    var waiting = false
    var live: Live?
    var controls = Controls()
    let action: () -> Void
    @State private var confirmStop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var badge: (String, String, Color) {
        if waiting { return ("hourglass", String(localized: "等你确认"), .orange) }
        switch state {
        case .done: return ("checkmark.circle.fill", String(localized: "已完成"), .green)
        case .stale: return ("exclamationmark.arrow.circlepath", String(localized: "需更新（前一步已重新执行）"), .orange)
        case .notDone: return ("circle", String(localized: "未完成"), .secondary)
        }
    }

    var body: some View {
        let (icon, text, color) = badge
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(index). \(step.title)").font(.headline)
                Spacer()
                if let live {
                    HStack(spacing: 5) {
                        if live.paused { Image(systemName: "pause.circle.fill").foregroundStyle(.orange) }
                        else { ProgressView().controlSize(.small) }
                        Text(live.paused ? String(localized: "已暂停") + (live.progress.map { " \(Int($0 * 100))%" } ?? "") : live.showPercent ? (live.progress.map { "\(uiBusyLabel(live.label)) \(Int($0 * 100))%" } ?? uiBusyLabel(live.label)) : String(localized: "运行中"))
                            .font(.caption.bold()).foregroundStyle(live.paused ? Color.orange : Color.accentColor).lineLimit(1)
                    }
                } else {
                    Label(text, systemImage: icon).labelStyle(.iconOnly).font(.caption).foregroundStyle(color).help(text)
                    Button(actionTitle, action: action).disabled(!enabled).controlSize(.small).lineLimit(1)
                }
            }
            if let live {
                if !live.showPercent { Text(uiBusyLabel(live.label)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if let p = live.progress { ProgressView(value: p).tint(live.paused ? .orange : .accentColor) }
                else { ProgressView().progressViewStyle(.linear).tint(.accentColor) }   // indeterminate, animates
                if controls.canStop {
                    HStack(spacing: 8) {
                        if live.canPause {
                            if live.paused {
                                Button { controls.resume() } label: { Label("继续", systemImage: "play.fill") }
                            } else {
                                Button { controls.pause() } label: { Label("暂停", systemImage: "pause.fill") }
                                    .help("暂停转录，随时可以继续；暂停期间转录引擎仍占用内存")
                            }
                        }
                        Button(role: .destructive) { confirmStop = true } label: { Label("中断", systemImage: "stop.fill") }
                            .help("停止这一步。之前的结果保留不变，可以随时重新执行")
                    }.controlSize(.small)
                }
            } else if waiting || state == .stale {
                Label(text, systemImage: icon).font(.caption).foregroundStyle(color).lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(live != nil ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor)))
        .overlay {
            if let live, live.paused {
                RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.7), lineWidth: 2)
            } else if live != nil {
                RunningBorder(cornerRadius: 8, lineWidth: 2.5)
            } else {
                RoundedRectangle(cornerRadius: 8).stroke(state == .done && !waiting ? Color.green.opacity(0.5) : Color.clear)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: live != nil)
        .confirmationDialog("中断「\(step.title)」？", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("中断", role: .destructive) { controls.stop() }
            Button("继续运行", role: .cancel) {}
        } message: {
            Text(step == .notes ? "正在写的那份纪要会放弃，已经写完的会保留。之后可以随时点「重新生成」。"
                 : "这一步会停止，之前的结果保留不变。之后可以随时重新执行。")
        }
    }
}

struct GenerateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    @AppStorage("lastKinds") private var lastKinds = NoteKind.brief.rawValue
    @AppStorage("lastFormat") private var savedFormat = ExportFormat.md
    @AppStorage("rememberNoteChoice") private var remember = false
    @State private var format = ExportFormat.md
    @State private var kinds: Set<NoteKind> = []

    var body: some View {
        Form {
            Text("默认勾选来自 设置 →「纪要默认」，这里的修改只对本次生效\(remember ? String(localized: "，并会记为下次的默认") : "")。")
                .font(.caption).foregroundStyle(.secondary)
            Section("信息类型（可多选，每种是一份独立文件）") {
                ForEach(NoteKind.allCases) { k in
                    Toggle(k.uiKindName, isOn: Binding(get: { kinds.contains(k) }, set: { on in if on { kinds.insert(k) } else { kinds.remove(k) } }))
                }
            }
            Section("文件格式") {
                Picker("", selection: $format) {
                    Text("Markdown（推荐）").tag(ExportFormat.md); Text("纯文本 txt").tag(ExportFormat.txt); Text("Word docx").tag(ExportFormat.docx)
                }.pickerStyle(.radioGroup).labelsHidden()
            }
            Section("输出位置（会议所属项目，可在左侧右键「移动到项目」）") {
                Text(meeting.outputDir?.path ?? String(localized: "未绑定项目")).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                if let k = kinds.sorted(by: { $0.rawValue < $1.rawValue }).first {
                    Text("文件名示例：\(Exporter.fileName(meeting: meeting, kind: k, format: format))").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
        .onAppear { kinds = Set(lastKinds.split(separator: ",").compactMap { NoteKind(rawValue: String($0)) }); format = savedFormat }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("生成") {
                    if remember { lastKinds = kinds.map(\.rawValue).joined(separator: ","); savedFormat = format }
                    let order = NoteKind.allCases.filter { kinds.contains($0) }
                    model.generate(meeting, kinds: order, format: format)
                    dismiss()
                }.disabled(kinds.isEmpty || meeting.outputDir == nil)
            }
        }
    }
}

/// 参会人名单 (from the Teams invite), one per line, with copy and 从日历重新读取.
struct AttendeeList: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    @State private var copied = false
    var body: some View {
        let people = model.meetings.first { $0.id == meeting.id }?.attendees ?? meeting.attendees ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("参会人 \(people.count) 人").font(.headline)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(people.joined(separator: "\n"), forType: .string)
                    copied = true
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }.buttonStyle(.borderless).help("复制名单")
            }
            Text("来自 Teams 会议邀请；被邀请不代表一定到会。纠错和生成纪要时，人名按这份名单的写法统一。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(people.enumerated()), id: \.offset) { i, p in
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 22, alignment: .trailing)
                            Text(p).textSelection(.enabled)
                            if i == 0 { Text("组织者").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 320)
            if CalendarReader.authorized {
                Divider()
                Button { model.fillAttendeesFromCalendar(meeting) } label: { Label("从日历重新读取", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderless).font(.caption)
            }
        }
        .padding(14).frame(width: 300)
    }
}

extension NoteKind {
    /// The raw value is the stored name (file names, JSON keys); this is the localized name shown in the UI.
    var uiKindName: String { String(localized: String.LocalizationValue(rawValue)) }
}

/// Busy labels are stored / compared as Chinese; localize only for display (unknown keys show as-is).
/// Busy phrases are stored and compared in Chinese; translate them only for display, including the ones with numbers.
func uiBusyLabel(_ b: String) -> String {
    func ints(_ s: String) -> [Int] { s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
    if b.hasPrefix("合并第 "), b.hasSuffix(" 段录音"), let n = ints(b).first { return String(localized: "合并第 \(n) 段录音") }
    if b.hasPrefix("生成纪要 "), b.contains("已完成") {
        let n = ints(String(b.prefix(while: { $0 != "已" })))
        guard n.count >= 2 else { return b }
        var out = String(localized: "生成纪要 \(n[0])/\(n[1]) 已完成")
        if let r = b.range(of: "正在写「"), let e = b.range(of: "」", range: r.upperBound..<b.endIndex) {
            let kind = String(b[r.upperBound..<e.lowerBound])
            let shown = NoteKind(rawValue: kind)?.uiKindName ?? kind
            out += " · " + String(localized: "正在写「\(shown)」")
        }
        return out
    }
    for (pre, copy) in [("正在复制到「", true), ("正在移动到「", false)] where b.hasPrefix(pre) && b.hasSuffix("」") {
        let name = String(b.dropFirst(pre.count).dropLast())
        return copy ? String(localized: "正在复制到「\(name)」") : String(localized: "正在移动到「\(name)」")
    }
    return String(localized: String.LocalizationValue(b))
}
