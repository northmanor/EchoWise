import AppKit
import EchoWiseCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct EchoWiseApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Developer check: ECHOWISE_RENDER_MD=<in.md> ECHOWISE_RENDER_PNG=<out.png> renders the note preview
        // (both themes stacked) to a PNG and exits, so Markdown styling can be reviewed without the UI.
        let env = ProcessInfo.processInfo.environment
        if let src = env["ECHOWISE_RENDER_MD"], let dst = env["ECHOWISE_RENDER_PNG"] {
            MainActor.assumeIsolated {
                let md = (try? String(contentsOfFile: src, encoding: .utf8)) ?? ""
                let page = { (s: ColorScheme) in
                    MarkdownView(text: md).padding(24).frame(width: 760)
                        .background(Color(nsColor: .textBackgroundColor)).environment(\.colorScheme, s)
                }
                let r = ImageRenderer(content: HStack(spacing: 0) { page(.light); page(.dark) })
                r.scale = 1
                if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dst))
                }
            }
            exit(0)
        }
        // Always open with the suggested layout: drop the window frame / split widths macOS saved last time.
        // (Users can still resize freely during a session.)
        let d = UserDefaults.standard
        for key in d.dictionaryRepresentation().keys
        where key.hasPrefix("NSSplitView Subview Frames") || (key.hasPrefix("NSWindow Frame") && !key.contains("Settings")) {
            d.removeObject(forKey: key)
        }
    }

    /// 设置窗口：屏幕可用区域（去掉菜单栏和程序坞）的 80%，不小于原来的 640×520。
    static var settingsSize: CGSize {
        let f = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGSize(width: max(640, (f.width * 0.8).rounded()), height: max(520, (f.height * 0.8).rounded()))
    }

    var body: some Scene {
        WindowGroup("EchoWise") {
            RootView().environmentObject(model).frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 EchoWise") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationName: "EchoWise",
                        .credits: NSAttributedString(string: Brand.slogan + "\n" + Brand.pipeline + "\n\n" + AboutView.creditsText,
                                                     attributes: [.font: NSFont.systemFont(ofSize: 11)]),
                    ])
                }
            }
            CommandGroup(after: .appInfo) {
                if AppModel.showVersionHistory { ChangelogMenuButton() }
                Button("检查更新…") { model.checkForUpdate() }
            }
            CommandMenu("录音") {
                Button(model.recordingPaused ? "继续录音" : "暂停录音") { model.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!model.isRecordingActive)
                Button("结束录音") { model.stopRecording() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.isRecordingActive)
                Divider()
                Button("显示正在录音的会议") { model.revealRecording() }
                    .disabled(!model.isRecordingActive)
            }
            CommandGroup(replacing: .newItem) {
                Button("导入音频…") { NotificationCenter.default.post(name: .importAudio, object: nil) }
                    .keyboardShortcut("o")
                Button("从语音备忘录导入…") { NotificationCenter.default.post(name: .importVoiceMemos, object: nil) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
        Window("版本历史", id: "changelog") { ChangelogView().frame(minWidth: 560, minHeight: 480) }
            .defaultSize(width: 680, height: 640)
        Settings { SettingsView().environmentObject(model).frame(width: Self.settingsSize.width, height: Self.settingsSize.height) }
        // Top-right status-bar icon while recording: stop / pause from anywhere, even with the window hidden.
        MenuBarExtra(isInserted: Binding(get: { model.isRecordingActive }, set: { _ in })) {
            Text(model.recordingTitle).lineLimit(1)
            Divider()
            Button(model.recordingPaused ? "继续录音" : "暂停录音") { model.togglePause() }
            Button("结束录音") { model.stopRecording() }
            Divider()
            Button("显示 EchoWise") { model.revealRecording() }
        } label: {
            Image(systemName: model.recordingPaused ? "pause.circle.fill" : "record.circle.fill")
        }
    }
}

/// Onboarding until a model connection has been tested successfully; then the main window.
struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Group {
            if model.onboardingDone {
                ContentView().task { await model.startupCheck() }
            } else {
                OnboardingView()
            }
        }
        // Lives above BOTH onboarding and the main window: a consent request raised during the onboarding
        // connection test must be visible, or the test waits forever ("一直显示正在连接").
        .alert("发送内容到外部服务？", isPresented: Binding(get: { model.consentRequest != nil }, set: { _ in })) {
            Button("允许") { model.consentRequest?.continuation.resume(returning: true); model.consentRequest = nil }
            Button("取消", role: .cancel) { model.consentRequest?.continuation.resume(returning: false); model.consentRequest = nil }
        } message: {
            Text("EchoWise 将把会议文字发送至 \(model.consentRequest?.name ?? "")（\(model.consentRequest?.host ?? "")）进行处理。请确认这符合你所在组织的数据政策。允许后对该服务不再询问，可在设置中撤回。")
        }
    }
}

extension Notification.Name { static let importAudio = Notification.Name("EchoWise.importAudio") }

/// Sidebar group = one project folder.
struct ProjectGroup: Identifiable {
    let id: String            // project path, "" for meetings without a project
    var name: String
    var meetings: [Meeting]
    var sortDate: Date = .distantPast
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showRecorder = false
    @State private var showImporter = false
    @State private var showHistory = false
    @State private var showArchive = false
    @State private var showVoiceMemos = false
    @State private var importFiles: PendingImport?
    @State private var renaming: Meeting?
    @State private var newTitle = ""
    @AppStorage("collapsedProjects") private var collapsedRaw = ""

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }
    private func setExpanded(_ id: String, _ on: Bool) {
        var c = collapsed
        if on { c.remove(id) } else { c.insert(id) }
        collapsedRaw = c.sorted().joined(separator: "\n")
    }

    private var groups: [ProjectGroup] {
        // Pinned meetings show once, in 「Pinned Meetings」 (a List row can only appear once).
        var byPath = Dictionary(grouping: model.visibleMeetings.filter { $0.pinnedAt == nil && inDept($0) }) { $0.projectPath ?? "" }
        // empty 新建项目 still show (not while filtering by department: only projects with matching meetings)
        if departmentFilter.isEmpty { for e in model.projectEntries where byPath[e.path] == nil { byPath[e.path] = [] } }
        return byPath.map { path, ms in
            let sorted = ms.sorted { $0.date > $1.date }
            let created = model.projectEntries.first { $0.path == path }?.created ?? .distantPast
            return ProjectGroup(id: path, name: model.projectName(path), meetings: sorted,
                                sortDate: max(sorted.first?.date ?? .distantPast, created))
        }.sorted { $0.sortDate > $1.sortDate }
    }

    @State private var showNewProject = false
    @State private var showBatch = false
    @State private var searchText = ""
    @State private var searchQuery: SearchQuery?
    @State private var tagging: Meeting?
    @State private var showStats = false
    /// Sidebar filter by 标签 (stored as department): "" = all, "∅" = meetings with no department.
    @AppStorage("departmentFilter") private var departmentFilter = ""
    private func inDept(_ m: Meeting) -> Bool {
        departmentFilter.isEmpty || (departmentFilter == "∅" ? m.department == nil : m.department == departmentFilter)
    }
    @AppStorage("listFontSize") private var listFontSize = 11.0
    @AppStorage("pinnedCollapsed") private var pinnedCollapsed = false
    @AppStorage("recentMeetingLimit") private var recentLimit = 15
    @AppStorage("recentMeetingDays") private var recentDays = 30
    /// Projects whose 过往会议 are shown (newline-separated paths).
    @AppStorage("pastExpanded") private var pastExpandedRaw = ""
    private var pastExpanded: Set<String> { Set(pastExpandedRaw.split(separator: "\n").map(String.init)) }
    private func togglePast(_ id: String) {
        var s = pastExpanded
        if s.contains(id) { s.remove(id) } else { s.insert(id) }
        pastExpandedRaw = s.sorted().joined(separator: "\n")
    }


    var body: some View {
        NavigationSplitView {
            // The footer sits below the list (not in a transparent safe-area inset), so meeting rows never scroll
            // underneath the tag filter, the counts and 新建项目.
            VStack(spacing: 0) {
            List(selection: $model.selection) {
                let pinned = model.pinnedMeetings.filter(inDept)
                if !pinned.isEmpty {
                    DisclosureGroup(isExpanded: Binding(get: { !pinnedCollapsed }, set: { pinnedCollapsed = !$0 })) {
                        ForEach(pinned) { m in row(m) }
                    } label: {
                        HStack {
                            Image(systemName: "pin.fill").foregroundStyle(.orange)
                            Text("Pinned Meetings").fontWeight(.semibold)
                            Spacer()
                            Text("\(pinned.count)/\(model.pinLimit)").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { pinnedCollapsed.toggle() } }
                        .help("置顶的会议（最多 \(model.pinLimit) 场，可在 设置 →「纪要默认」里修改）")
                    }
                }
                ForEach(groups) { g in
                    DisclosureGroup(isExpanded: Binding(get: { !collapsed.contains(g.id) }, set: { setExpanded(g.id, $0) })) {
                        let split = RecentSplit.split(g.meetings, limit: recentLimit, days: recentDays)
                        ForEach(split.recent) { m in row(m) }
                        if !split.past.isEmpty {
                            let open = pastExpanded.contains(g.id)
                            Button { withAnimation(.easeInOut(duration: 0.2)) { togglePast(g.id) } } label: {
                                Label(open ? "收起过往会议" : "展开过往会议（\(split.past.count)）",
                                      systemImage: open ? "chevron.up" : "clock.arrow.circlepath")
                                    .font(.caption).foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("早于 \(recentDays) 天或排在第 \(recentLimit) 场之后的会议（可在 设置 →「纪要默认」→「左侧列表」修改）")
                            if open { ForEach(split.past) { m in row(m) } }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            Text(g.name).fontWeight(.semibold).lineLimit(1)
                            Spacer()
                            Text("\(g.meetings.count)").font(.caption).foregroundStyle(.secondary)
                        }
                        // The whole header row toggles, not only the small disclosure arrow.
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { setExpanded(g.id, collapsed.contains(g.id)) } }
                        .help(g.id.isEmpty ? String(localized: "改版前创建、尚未指定项目的会议") : g.id)
                        .contextMenu { projectMenu(g) }
                    }
                }
            }
            .listStyle(.sidebar)
                Divider().padding(.top, 8)
                VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Menu {
                        Button("标签列表") { departmentFilter = "" }
                        Divider()
                        ForEach(model.departments, id: \.self) { d in
                            Button { departmentFilter = d } label: { if departmentFilter == d { Label(d, systemImage: "checkmark") } else { Text(d) } }
                        }
                        Button("未指定标签") { departmentFilter = "∅" }
                    } label: {
                        Label(departmentFilter.isEmpty ? String(localized: "标签列表") : departmentFilter == "∅" ? String(localized: "未指定标签") : departmentFilter,
                              systemImage: departmentFilter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .font(.caption).foregroundStyle(departmentFilter.isEmpty ? Color.secondary : Color.teal)
                    }
                    .menuStyle(.borderlessButton).fixedSize().help("按标签筛选左侧会议")
                    if !departmentFilter.isEmpty {
                        Button { departmentFilter = "" } label: { Image(systemName: "xmark.circle.fill").font(.caption) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("清除筛选")
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.top, 4)
                RecordingCountsBar(showCalendar: $showStats)
                HStack {
                    Button { showNewProject = true } label: { Label("新建项目", systemImage: "folder.badge.plus").foregroundStyle(.purple) }
                        .buttonStyle(.borderless).font(.caption).help("新建一个项目：起个名字，指定本地文件夹")
                    Text(AppModel.appVersion).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    let n = model.archivedMeetings.count
                    Button { showArchive = true } label: { Label("已归档 \(n)", systemImage: "archivebox") }
                        .buttonStyle(.borderless).font(.caption).disabled(n == 0)
                        .help("归档的会议不在列表里显示，文件都还在；可在这里恢复或删除")
                    Circle().fill(model.connectivityIssue == nil ? Color.green : Color.orange).frame(width: 7, height: 7)
                        .help(model.connectivityIssue == nil ? "大模型服务连接正常" : "大模型服务连接异常")
                }.padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 340, max: 560)
            .overlay { if model.visibleMeetings.isEmpty { ContentUnavailableView("还没有会议", systemImage: "waveform", description: Text("点击「录音」开始，或点「语音备忘录」直接选择已有录音导入")) } }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let url { Task { @MainActor in importFiles = (importFiles ?? PendingImport(files: [])).adding(url) } }
                    }
                }
                return true
            }
        } detail: {
            VStack(spacing: 0) {
                BatchBanner()
                if model.autoMode && !CalendarReader.authorized {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(.orange)
                        Text("自动模式已打开，但 EchoWise 现在读不到日历，不会自动录音。").lineLimit(1)
                        Spacer()
                        Button("重新允许") { Task { _ = await model.calendar.requestAccess(); await model.autoTick(); model.objectWillChange.send() } }
                        SettingsLink { Text("打开设置") }
                    }
                    .font(.callout).padding(.horizontal, 12).padding(.vertical, 7).background(Color.orange.opacity(0.12))
                }
                if let issue = model.connectivityIssue { ConnectivityBanner(message: issue) }
                if !model.hasTranscriptionModel { ModelMissingBanner() }
                if !model.llmConfigured { LLMMissingBanner() }
                if model.firstRunTip && model.hasTranscriptionModel { FirstRecordingTip() }
                if let m = model.selected { MeetingDetailView(meeting: m).id(m.id) }
                else {
                    ContentUnavailableView {
                        Label("选择一场会议，或开始新的录音", systemImage: "doc.text")
                    } description: {
                        Text("左侧列表里点一场会议查看详情。")
                    } actions: {
                        Button { showRecorder = true } label: {
                            Label("开始新录音", systemImage: "record.circle.fill").font(.title3.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent).tint(.purple).controlSize(.large)
                        .disabled(model.isRecordingActive)
                        .help(model.isRecordingActive ? "已有一场录音正在进行" : "新录音")
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .toolbar {
            // Always present (empty when not recording): adding / removing a toolbar item when a recording starts or
            // ends made macOS drop the window's top safe area, so the content slid up under the toolbar.
            ToolbarItem(placement: .navigation) {
                if model.isRecordingActive { RecordingToolbarControl() } else { Color.clear.frame(width: 1, height: 1) }
            }
            ToolbarItem(placement: .navigation) { AutoModeBadge() }
            ToolbarItemGroup {
                Button { showRecorder = true } label: {
                    Label("新录音", systemImage: "record.circle.fill").labelStyle(.titleAndIcon)
                        .foregroundStyle(model.isRecordingActive ? Color.secondary : Color.purple).fontWeight(.semibold)
                }
                    .disabled(model.isRecordingActive).help(model.isRecordingActive ? "已有一场录音正在进行" : "新录音")
                Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    .help("EchoWise 里累计的会议（含已归档）\(model.meetings.count) 场，共占用 \(formatBytes(model.storageTotal.total))：录音 \(formatBytes(model.storageTotal.audio))，文字文件（原始稿、纠错稿、纪要等）\(formatBytes(model.storageTotal.text))。可在 设置 →「清除历史」清理。")
                // 导入 / 批量处理 / 纠错历史 / 设置: icon-only so they stay visible instead of folding into »;
                // the names are in each tooltip.
                Menu {
                    Button("从语音备忘录导入…（⇧⌘O）") { showVoiceMemos = true }
                    Button("导入音频文件…（⌘O）") { showImporter = true }
                } label: { Label("导入", systemImage: "square.and.arrow.down") }
                    .labelStyle(.iconOnly).help("导入：从「语音备忘录」或音频文件导入")
                Button { showBatch = true } label: { Label("批量处理", systemImage: "square.stack.3d.down.right") }
                    .labelStyle(.iconOnly)
                    .help(model.batch == nil ? "批量处理：批量转录 / 纠错 / 生成纪要" : "已有批量任务在进行").disabled(model.batch != nil)
                Button { showHistory = true } label: { Label("纠错历史", systemImage: "clock.arrow.circlepath") }
                    .labelStyle(.iconOnly).help("纠错历史")
                SettingsLink { Label("设置", systemImage: "gearshape") }
                    .labelStyle(.iconOnly).help("设置（⌘,）")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r, !urls.isEmpty { importFiles = PendingImport(files: urls) }
        }
        .sheet(item: $importFiles) { p in ImportSheet(files: p.files).environmentObject(model) }
        .onReceive(NotificationCenter.default.publisher(for: .importAudio)) { _ in showImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .importVoiceMemos)) { _ in showVoiceMemos = true }
        .onReceive(NotificationCenter.default.publisher(for: .importFiles)) { n in
            if let urls = n.object as? [URL], !urls.isEmpty { importFiles = PendingImport(files: urls) }
        }
        .sheet(isPresented: $showVoiceMemos) { VoiceMemosSheet().environmentObject(model) }
        .sheet(isPresented: $showRecorder) { RecordingSheet().environmentObject(model) }
        .sheet(isPresented: $showHistory) { HistoryView().environmentObject(model) }
        .sheet(isPresented: $showArchive) { ArchiveView().environmentObject(model) }
        .sheet(isPresented: $showNewProject) { NewProjectSheet().environmentObject(model) }
        .sheet(isPresented: $showBatch) { BatchSheet().environmentObject(model) }
        .inspector(isPresented: $showStats) {
            RecordingStatsDrawer(isPresented: $showStats).environmentObject(model)
                .inspectorColumnWidth(min: 380, ideal: 420, max: 560)
        }
        .sheet(item: $tagging) { m in TagAssignSheet(meeting: m).environmentObject(model) }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索会议纪要（中英文）")
        .onSubmit(of: .search) {
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { searchQuery = SearchQuery(text: q) }
        }
        .sheet(item: $searchQuery) { q in SearchResultsSheet(query: q.text).environmentObject(model) }
        .modifier(MoveConfirmation(model: model))
        .modifier(UpdateAlert(model: model))
        .modifier(HideWindowTitle())
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { model.deleteRequest != nil && !showArchive }, set: { if !$0 { model.deleteRequest = nil } }),
                            titleVisibility: .visible, presenting: model.deleteRequest) { t in
            Button("移到废纸篓", role: .destructive) { model.remove(t); model.deleteRequest = nil }
            if t.meetings.contains(where: { !$0.isArchived }) {
                Button("改为归档（不删除文件）") { model.setArchived(t.meetings, true); model.deleteRequest = nil }
            }
            Button("取消", role: .cancel) { model.deleteRequest = nil }
        } message: { t in Text(deleteMessage(t)) }
        .alert("重命名会议", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("会议标题", text: $newTitle)
            Button("保存") { if let m = renaming { model.rename(m, to: newTitle) }; renaming = nil }
            Button("取消", role: .cancel) { renaming = nil }
        } message: { Text("只改显示标题和之后生成的纪要文件名；已保存的会议文件夹位置不变。") }
        .sheet(item: Binding(get: { model.pendingSuspects.map { PendingWrap(id: $0.meetingID, items: $0.items) } },
                             set: { if $0 == nil { model.pendingSuspects = nil } })) { p in
            if let m = model.meetings.first(where: { $0.id == p.id }) {
                CorrectionSheet(meeting: m, items: p.items).environmentObject(model)
            }
        }
        .modifier(ReviewSheetModifier())
        .modifier(TranscriptLanguageSheetModifier())
        .alert("出错了", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("好") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

/// Always visible in the window's top bar while recording: which meeting, how long, and 暂停 / 结束 buttons,
/// each asking for confirmation first. No need to find the meeting in the list.
struct RecordingToolbarControl: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmPause = false
    @State private var confirmStop = false

    var body: some View {
        let paused = model.recordingPaused
        let title = model.recordingID.flatMap { id in model.meetings.first { $0.id == id } }?.title ?? ""
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 5) {
                    Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill").foregroundStyle(paused ? Color.orange : Color.red)
                    Text(formatDuration(model.recordedSoFar)).monospacedDigit()
                    Text(title).lineLimit(1).frame(maxWidth: 200, alignment: .leading).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.revealRecording() }
            .help("正在录音：\(title)（点一下在列表中显示这场会议）")
            if paused {
                Button { model.togglePause() } label: { Image(systemName: "play.fill") }.help("继续录音")
            } else {
                Button { confirmPause = true } label: { Image(systemName: "pause.fill") }.help("暂停录音")
            }
            Button { confirmStop = true } label: { Image(systemName: "stop.fill").foregroundStyle(.red) }.help("结束录音")
        }
        .padding(.horizontal, 6)
        .confirmationDialog("暂停录音？", isPresented: $confirmPause, titleVisibility: .visible) {
            Button("暂停") { if !model.recordingPaused { model.togglePause() } }
            Button("取消", role: .cancel) {}
        } message: { Text("「\(title)」会暂停录音，暂停期间的声音不会录下，之后可以点 ▶ 继续。") }
        .confirmationDialog("结束录音？", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("结束录音", role: .destructive) { model.stopRecording() }
            Button("取消", role: .cancel) {}
        } message: { Text("「\(title)」会结束录音并保存，之后照常执行你设置的后续步骤。") }
    }
}

struct PendingWrap: Identifiable { let id: String; let items: [Suspect] }
struct ReviewWrap: Identifiable { let id: String; let queue: ReviewQueue }

/// The 复核纠错 sheet (after 自动纠错).
struct ReviewSheetModifier: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { model.pendingReview.map { ReviewWrap(id: $0.meetingID, queue: $0.queue) } },
                                    set: { if $0 == nil { model.pendingReview = nil } })) { p in
            if let m = model.meetings.first(where: { $0.id == p.id }) {
                CorrectionSheet(meeting: m, items: p.queue.items.map(\.suspect), review: p.queue).environmentObject(model)
            }
        }
    }
}

extension ContentView {
    func row(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                OriginTag(auto: m.autoRecorded == true)
                Text(m.title).font(.system(size: listFontSize)).lineLimit(1)
                Spacer(minLength: 4)
                // Only the most recently assigned tag, right-aligned, ~6 letters wide.
                if let t = model.tags(of: m).last {
                    TagChip(tag: t, small: true).frame(width: 52, alignment: .trailing)
                        .help(String(localized: "标签：\(model.tags(of: m).map(\.name).joined(separator: "、"))"))
                }
            }
            HStack {
                Text(m.minuteString).monospacedDigit()
                Text("时长 \(formatDurationCN(m.duration))")
                Spacer()
                if let n = m.pendingReview, n > 0, model.busy[m.id] == nil {
                    Label("\(n)", systemImage: "checkmark.bubble").foregroundStyle(.orange)
                        .help("自动纠错留下 \(n) 个把握低的词等你复核")
                }
                StatusBadge(meeting: m, busy: model.busy[m.id])
            }.font(.caption).foregroundStyle(.secondary)
        }
        .tag(m.id)
        .contextMenu {
            if (m.pendingReview ?? 0) > 0 {
                Button("复核纠错（\(m.pendingReview!) 个把握低的词）") { model.openReview(m) }
                Divider()
            }
            if let n = m.number {
                Button("复制会议编号（\(n)）") { model.copyMeetingNumber(m) }
            } else {
                Button("生成会议编号") { model.generateMeetingNumber(m) }
            }
            Divider()
            Button("复制会议文件夹路径（访达「前往文件夹」用）") { model.copyFolderPath(m) }.disabled(m.outputDir == nil)
            Button("复制终端 cd 命令（路径已加引号）") { model.copyCdCommand(m) }.disabled(m.outputDir == nil)
            Button("打开会议纪要文件夹") { model.openNotesFolder(m) }.disabled(m.outputDir == nil)
            Button("打开项目文件夹") { model.openProjectFolder(m) }.disabled(m.projectPath == nil)
            Divider()
            Menu(m.department.map { String(localized: "标签（\($0)）") } ?? String(localized: "标签")) { DepartmentMenuItems(meeting: m) }
            Button("彩色标签…") { tagging = m }
            if m.pinnedAt != nil {
                Button("取消 Pin") { model.unpin(m) }
            } else {
                Button("Pin 到最前面") { model.pin(m) }
            }
            Divider()
            Button("重命名…") { newTitle = m.title; renaming = m }
            Divider()
            relocateMenus(m)
            Divider()
            Button("归档（不删除文件）") { model.setArchived([m], true) }
            Button("删除会议…", role: .destructive) { model.deleteRequest = .meeting(m) }
        }
    }

    /// 复制到 / 移动到 another project already in the sidebar.
    @ViewBuilder func relocateMenus(_ m: Meeting) -> some View {
        let targets = groups.filter { !$0.id.isEmpty && $0.id != m.projectPath }
        let disabled = m.projectPath == nil || targets.isEmpty || model.busy[m.id] != nil || m.id == model.recordingID
        Menu("移动到项目") {
            ForEach(targets) { g in Button(g.name) { model.moveRequest = .init(meeting: m, project: g.id) } }
        }.disabled(disabled)
        Menu("复制到项目") {
            ForEach(targets) { g in Button(g.name) { model.relocate(m, to: g.id, copy: true) } }
        }.disabled(disabled)
    }

    @ViewBuilder func projectMenu(_ g: ProjectGroup) -> some View {
        if !g.id.isEmpty {
            Button("在访达中显示项目") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: g.id)]) }
            Button("重新指定项目文件夹…") { model.chooseNewProjectFolder(g.id) }
                .disabled(g.id == model.homeProjectPath || g.meetings.contains { model.busy[$0.id] != nil || $0.id == model.recordingID })
            Divider()
        }
        if !g.id.isEmpty && model.meetings(inProject: g.id).isEmpty {
            Button("删除项目（仅从 EchoWise 移除，不删除文件夹）", role: .destructive) { model.removeEmptyProject(g.id) }
        } else {
            projectRemovalMenu(g)
        }
    }

    @ViewBuilder func projectRemovalMenu(_ g: ProjectGroup) -> some View {
        Button("归档整个项目（\(g.meetings.count) 场会议，不删除文件）") { model.setArchived(g.meetings, true) }
        Button("删除整个项目…", role: .destructive) {
            model.deleteRequest = .project(path: g.id, name: g.name, meetings: model.meetings(inProject: g.id))
        }
    }

    var deleteTitle: String {
        switch model.deleteRequest {
        case .meeting(let m): return String(localized: "删除会议「\(m.title)」？")
        case .project(_, let name, let ms): return String(localized: "删除项目「\(name)」下的全部 \(ms.count) 场会议？")
        case nil: return ""
        }
    }

    func deleteMessage(_ t: AppModel.RemovalTarget) -> String {
        var s = String(localized: "会把原始录音、EchoWise 内部文件，以及项目里「\(Meeting.projectNotesDir)」下对应的会议文件夹（转录稿、纠错稿、纪要）移到废纸篓，需要时可以从废纸篓恢复。")
        if case .project = t { s += "\n" + String(localized: "项目文件夹本身和其中的其他文件不会被删除。已归档的会议也会一起删除。") }
        return s + "\n" + String(localized: "只想不在 EchoWise 里显示？选「改为归档」，文件都会保留。")
    }
}

/// Archived meetings, grouped by project: restore or delete.
struct ArchiveView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = Dictionary(grouping: model.archivedMeetings) { $0.projectPath ?? "" }
            .sorted { $0.key < $1.key }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已归档").font(.title2.bold())
                    Text("归档只是不在列表里显示，录音和项目里的文件都还在。").foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(16)
            Divider()
            if groups.isEmpty {
                ContentUnavailableView("没有归档的会议", systemImage: "archivebox").frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups, id: \.key) { path, ms in
                        Section {
                            ForEach(ms.sorted { $0.date > $1.date }) { m in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(m.title)
                                        Text("\(m.minuteString) · 时长 \(formatDurationCN(m.duration)) · \(m.status.label)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("恢复") { model.setArchived([m], false) }
                                    Button("删除…", role: .destructive) { model.deleteRequest = .meeting(m) }
                                }
                            }
                        } header: {
                            HStack {
                                Label(path.isEmpty ? String(localized: "未指定项目") : (path as NSString).lastPathComponent, systemImage: "folder")
                                Spacer()
                                Button("全部恢复") { model.setArchived(ms, false) }.buttonStyle(.borderless)
                            }.help(path)
                        }
                    }
                }
            }
        }
        .frame(width: 620, height: 480)
        // The delete confirmation lives on the main window; show it here too while this sheet is up.
        .confirmationDialog("删除这场会议？", isPresented: Binding(get: { model.deleteRequest != nil }, set: { if !$0 { model.deleteRequest = nil } }),
                            presenting: model.deleteRequest) { t in
            Button("移到废纸篓", role: .destructive) { model.remove(t); model.deleteRequest = nil }
            Button("取消", role: .cancel) { model.deleteRequest = nil }
        } message: { _ in Text("原始录音、内部文件和项目里对应的会议文件夹会移到废纸篓，可从废纸篓恢复。") }
    }
}

/// Audio files waiting for the user to choose a project (drops arriving together are batched).
struct PendingImport: Identifiable {
    let id = UUID()
    var files: [URL]
    func adding(_ u: URL) -> PendingImport { var c = self; if !c.files.contains(u) { c.files.append(u) }; return c }
}

struct StatusBadge: View {
    let meeting: Meeting
    let busy: String?
    var body: some View {
        let (t, c): (String, Color) = {
            if let b = busy { return (b, .blue) }   // 转录中 / 检测纠错词 / 生成纪要（1/3）…
            let color: Color = switch meeting.status {
            case .recording: .red
            case .paused: .orange
            case .recorded, .transcribing: .gray
            case .transcribed, .reviewing: .orange
            case .corrected: .purple
            case .done: .green
            case .failed: .red
            }
            return (meeting.status.label, color)
        }()
        HStack(spacing: 4) {
            if busy != nil { ProgressView().controlSize(.mini) }
            else if meeting.status == .recording { Circle().fill(.red).frame(width: 7, height: 7) }
            // busy phrases (转录中 …) are stored/compared elsewhere: localize only at display; non-key values show as-is.
            Text(uiBusyLabel(t)).foregroundStyle(c).fontWeight(busy != nil ? .semibold : .regular)
        }
    }
}

/// 「1小时05分」「12分30秒」「45秒」 -- a duration that cannot be mistaken for a clock time.
func formatDurationCN(_ s: Double) -> String {
    let t = Int(s.rounded())
    if t >= 3600 { return String(format: String(localized: "%d小时%02d分"), t / 3600, t / 60 % 60) }
    if t >= 60 { return String(format: String(localized: "%d分%02d秒"), t / 60, t % 60) }
    return String(localized: "\(t)秒")
}

func formatDuration(_ s: Double) -> String {
    let t = Int(s.rounded())
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

/// The window title 「EchoWise」 sat in the middle of the toolbar and took the room the buttons need.
struct HideWindowTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.toolbar(removing: .title) } else { content }
    }
}
