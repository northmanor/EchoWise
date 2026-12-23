import EchoWiseCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ProviderSettingsView().tabItem { Label("模型", systemImage: "cpu") }
            TranscriptionSettingsView().tabItem { Label("转录", systemImage: "waveform") }
            NoteDefaultsView().tabItem { Label("纪要默认", systemImage: "checklist") }
            GlossaryView().tabItem { Label("纠错词库", systemImage: "character.book.closed") }
            AutoRecordSettingsView().tabItem { Label("录音与自动模式", systemImage: "calendar.badge.clock") }
            DataTransferSettingsView().tabItem { Label("导出与导入", systemImage: "externaldrive") }
            CleanupSettingsView().tabItem { Label("清除历史", systemImage: "trash") }
            AboutView().tabItem { Label("关于", systemImage: "info.circle") }
            if AppModel.showVersionHistory {
                ChangelogView().tabItem { Label("版本历史", systemImage: "clock.arrow.circlepath") }
            }
        }.padding()
    }
}

struct ProviderSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var key = ""
    @State private var result: AppModel.ConnectionTest?
    @State private var testing = false

    var preset: ProviderPreset? { model.currentPreset }
    @State private var confirmRemove = false

    var body: some View {
        Form {
            Picker("服务", selection: Binding(get: { model.provider.presetID }, set: { id in
                model.switchProvider(to: id)
                key = model.apiKey; result = nil
            })) {
                if preset == nil { Text("未选择").tag(model.provider.presetID) }
                ForEach(ProviderPreset.builtins) { Text($0.name).tag($0.id) }
                if !model.customProviders.isEmpty {
                    Divider()
                    ForEach(model.customProviders) { Text($0.preset.name).tag($0.id) }
                }
            }
            HStack {
                Button { model.addCustomProvider(); key = model.apiKey; result = nil } label: { Label("添加自定义服务", systemImage: "plus") }
                    .help("任意兼容 OpenAI 接口的服务：企业网关、通义千问、Kimi、智谱、OpenRouter、LM Studio…可以添加多个")
                if preset?.isCustom == true {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("删除这个服务", systemImage: "trash") }
                }
            }
            .confirmationDialog("删除「\(preset?.name ?? "")」？", isPresented: $confirmRemove) {
                Button("删除", role: .destructive) { model.removeCustomProvider(model.provider.presetID); key = ""; result = nil }
            } message: { Text("会同时删除它保存在钥匙串里的 Key。已生成的纪要不受影响。") }
            if let p = preset { Text(p.note).font(.callout).foregroundStyle(.secondary) }
            if let p = preset, p.isCustom { CustomProviderNameField(id: p.id) }
            TextField("服务地址（Base URL）", text: $model.provider.baseURL)
            ModelNameField(saveKey: { model.apiKey = key })
            SecureField("API Key", text: $key)
                .onSubmit { model.apiKey = key }
            HStack {
                Button("保存 Key") { model.apiKey = key }
                Button("测试连接") {
                    model.apiKey = key; testing = true; result = nil
                    Task { result = await model.runConnectionTest(); testing = false }
                }.disabled(testing)
                if testing { ProgressView().controlSize(.small); Text("最长等待 45 秒").font(.caption).foregroundStyle(.secondary) }
            }
            if let r = result {
                if r.ok { Label(r.message, systemImage: "checkmark.seal.fill").foregroundStyle(.green).textSelection(.enabled) }
                else if let d = r.diagnosis {
                    Label(d.title, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.headline)
                    DiagnosisView(diagnosis: d, retry: {
                        testing = true; result = nil
                        Task { result = await model.runConnectionTest(); testing = false }
                    })
                } else { Text(r.message).foregroundStyle(.orange) }
                if r.ok && !model.onboardingDone {
                    Text("连接已正常。回到 EchoWise 主窗口，在「测试连接」页点「重新测试」即可完成设置。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Text("API Key 只保存在本机钥匙串。是否把会议内容发给某个云端服务、是否符合所在组织的数据政策，由你自行判断；首次发送前 EchoWise 会再次确认。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("撤回所有已允许的外部服务") { model.revokeConsents() }
            }
        }
        .formStyle(.grouped)
        .onAppear { key = model.apiKey }
    }
}

struct TranscriptionSettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            Section {
                MeetingLanguagePicker()
            } header: { Text("会议语言") } footer: {
                Text("每次转录（包括重新转录）前都会请你确认这场会议说中文还是英文：先在本机听几段录音自动识别，再按这里的设置预选。这里是默认值，不跟随系统语言；中文会议里夹杂的英文词照常识别。发给大模型的提示和生成的纪要跟随确认的语言。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("转录引擎") {
                let t = model.transcriber
                LabeledContent("whisper.cpp", value: t.isInstalled
                               ? (t.isBundled ? String(localized: "内置 \(t.bundledVersion ?? "")") : String(localized: "Homebrew：\(t.binary.path)"))
                               : String(localized: "缺失，请重新安装 EchoWise"))
                LabeledContent("当前空闲内存", value: String(format: "%.1f GB", SystemMemory.availableGB()))
                LabeledContent("将使用的模型", value: { _ = model.modelsRevision; return t.pickModel()?.0.rawValue ?? String(localized: "还没有模型") }())
            }
            ModelDownloadSection()
            Text("转录全程在本机完成，录音和文字不会离开这台 Mac。").font(.caption).foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}

/// Download / delete whisper models inside the app. Reused by Settings and onboarding.
struct ModelDownloadSection: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    var body: some View {
        Section {
            ForEach(WhisperModel.downloadable, id: \.self) { m in row(m) }
            if !compact {
                Picker("下载源", selection: Binding(get: { model.mirror }, set: { model.mirror = $0 })) {
                    ForEach(ModelMirror.allCases) { Text($0.displayName).tag($0) }
                }
                Text("在中国大陆下载慢或失败时，换成国内镜像。下载完成后会校验文件，损坏的文件不会被安装。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let msg = model.downloadMessage { Text(msg).font(.callout) }
        } header: { Text("转录模型") }
    }

    private func installedURL(_ m: WhisperModel) -> URL? {
        _ = model.modelsRevision
        return model.transcriber.availableModels().first { $0.0 == m }?.1
    }

    @ViewBuilder private func row(_ m: WhisperModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(m.displayName).font(.headline)
                Spacer()
                if let s = model.downloads[m] {
                    Text(s.phase == "校验中" ? String(localized: "校验中…") : String(format: String(localized: "%.0f%%（%.2f GB）"), s.fraction * 100, Double(s.bytes) / 1e9))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("取消") { model.cancelDownload(m) }
                } else if let u = installedURL(m) {
                    Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    if u.deletingLastPathComponent().standardizedFileURL == AppPaths.models.standardizedFileURL {
                        Button("删除") { model.deleteModel(m) }
                    }
                } else {
                    Button("下载") { model.downloadModel(m) }
                }
            }
            Text(m.detail).font(.caption).foregroundStyle(.secondary)
            if let s = model.downloads[m] { ProgressView(value: s.phase == "校验中" ? nil : s.fraction) }
        }
    }
}

struct GlossaryView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter = ""

    var rows: [TermEntry] {
        model.glossary.terms.filter { filter.isEmpty || $0.canonical.localizedCaseInsensitiveContains(filter)
            || $0.variants.contains { $0.localizedCaseInsensitiveContains(filter) } }
            .sorted { $0.updated > $1.updated }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("搜索词条", text: $filter).frame(width: 200)
                Spacer()
                Button("导入…") { model.importGlossary() }
                Button("导出…") { model.exportGlossary() }
            }
            HStack {
                Text("词库：")
                ForEach(model.glossary.packs.indices, id: \.self) { i in
                    Toggle(model.glossary.packs[i].name, isOn: Binding(get: { model.glossary.packs[i].enabled },
                                                                       set: { model.glossary.packs[i].enabled = $0; model.saveGlossary() }))
                }
            }
            if !(model.glossary.candidates ?? []).isEmpty { CandidatesBox() }
            Table(rows) {
                TableColumn("正确写法") { Text($0.canonical) }
                TableColumn("会被替换的写法") { Text($0.decision == .keep ? String(localized: "（保持原样，不再询问）") : $0.variants.joined(separator: "、")) }
                TableColumn("词库") { Text(StoredLabel.display($0.pack)) }.width(80)
                TableColumn("来源") { Text($0.source.map(StoredLabel.display) ?? "—").foregroundStyle(.secondary) }.width(90)
                TableColumn("次数") { Text("\($0.hits)") }.width(40)
                TableColumn("") { t in
                    Button(role: .destructive) { model.glossary.terms.removeAll { $0.id == t.id }; model.saveGlossary() } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                }.width(30)
            }
            Text("共 \(model.glossary.terms.count) 条。删除一条后，相关写法下次会重新询问。纠错弹框、自动纠错复核中你确认的结果，以及手动编辑纪要里确认加入的改正都会记在这里，并作为例子提供给模型。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let s = trend { Text(s).font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// 「越用越准」: how much of each meeting's correction needed a person, recent meetings vs. earlier ones.
    private var trend: String? {
        let all = (model.glossary.stats ?? [:]).values.sorted { $0.time < $1.time }
        guard all.count >= 2 else { return nil }
        let recent = Array(all.suffix(5))
        func avg(_ xs: [CorrectionStats], _ f: (CorrectionStats) -> Int) -> Double {
            xs.isEmpty ? 0 : Double(xs.map(f).reduce(0, +)) / Double(xs.count)
        }
        let fixes = avg(recent) { $0.glossaryFixes }
        let need = avg(recent) { max(0, $0.found - $0.autoApplied) }
        var s = String(format: String(localized: "最近 %d 场会议：词库平均每场直接改正 %.1f 处，平均每场需要人工确认 %.1f 处"), recent.count, fixes, need)
        let earlier = Array(all.dropLast(5).suffix(5))
        if !earlier.isEmpty {
            s += String(format: String(localized: "（之前 %d 场：%.1f 处）"), earlier.count,
                        avg(earlier) { max(0, $0.found - $0.autoApplied) })
        }
        return s + String(localized: "。")
    }
}

/// 待加入: spelling fixes found in hand-edited notes, waiting for one click.
struct CandidatesBox: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let cs = (model.glossary.candidates ?? []).sorted { $0.time > $1.time }
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("待加入：从你手动编辑纪要里发现的 \(cs.count) 处改正").font(.headline)
                    Spacer()
                    Button("全部加入") { model.acceptCandidates(cs.map(\.id)) }
                    Button("全部忽略") { model.dismissCandidates(cs.map(\.id)) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(cs) { c in
                            HStack {
                                Text("「\(c.original)」→「\(c.corrected)」").bold()
                                Text(model.meetings.first { $0.id == c.meetingID }?.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(c.context).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                                Spacer()
                                Button("加入") { model.acceptCandidates([c.id]) }.controlSize(.small)
                                Button("忽略") { model.dismissCandidates([c.id]) }.controlSize(.small)
                                    .help("不是识别错误（如改写了句子），以后不再提示")
                            }
                        }
                    }
                }.frame(maxHeight: 140)
            }
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var records: [DecisionRecord] = []

    var body: some View {
        VStack(alignment: .leading) {
            HStack { Text("纠错决策历史").font(.title2.bold()); Spacer(); Button("关闭") { dismiss() } }
            Table(records) {
                TableColumn("时间") { Text($0.time.formatted(date: .numeric, time: .shortened)) }.width(130)
                TableColumn("会议") { r in Text(model.meetings.first { $0.id == r.meetingID }?.title ?? r.meetingID) }
                TableColumn("原写法") { Text($0.original) }
                TableColumn("决定") { r in Text(label(r)) }
                TableColumn("记住") { Text($0.remember && $0.option != .skip ? "✓" : "") }.width(40)
                TableColumn("上下文") { Text($0.context).foregroundStyle(.secondary) }
            }
        }
        .padding().frame(minWidth: 860, minHeight: 480)
        .onAppear { records = model.store.decisions() }
    }

    func label(_ r: DecisionRecord) -> String {
        switch r.option {
        case .suggestion: return String(localized: "→ \(r.chosen ?? "")（AI 建议）")
        case .custom: return String(localized: "→ \(r.chosen ?? "")（自定义）")
        case .keep: return String(localized: "保持原样")
        case .skip: return String(localized: "本次跳过")
        }
    }
}

/// Bundled CHANGELOG.md (newest first), rendered with the app's Markdown view.
struct ChangelogView: View {
    static var text: String {
        (AppLanguage.isEnglishUI ? Bundle.main.url(forResource: "CHANGELOG.en", withExtension: "md") : nil)
            .flatMap { readTextLossy($0) }
            ?? Bundle.main.url(forResource: "CHANGELOG", withExtension: "md").flatMap { readTextLossy($0) }
            ?? String(localized: "# 版本历史\n\n当前版本 \(AppModel.appVersion)。（开发运行时未找到版本历史文件）")
    }
    var body: some View {
        ScrollView {
            // Drop the GitHub language-switch line ("English | 中文"): its links point at repo files.
            MarkdownView(text: Self.text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.contains("(CHANGELOG") }.joined(separator: "\n")).padding(24).frame(maxWidth: 760, alignment: .leading)
        }
    }
}

/// Help → 版本历史… opens the history in its own window.
struct ChangelogMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Button("版本历史…") { openWindow(id: "changelog") } }
}

/// 设置 → 纪要默认: what 「生成纪要」, 批量生成纪要 and automatic runs tick by default.
struct NoteDefaultsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("lastKinds") private var kindsRaw = NoteKind.brief.rawValue
    @AppStorage("lastFormat") private var format = ExportFormat.md
    @AppStorage("rememberNoteChoice") private var remember = false
    @AppStorage("pinLimit") private var pinLimit = PinRules.defaultLimit
    @AppStorage("listFontSize") private var listFontSize = 11.0
    @AppStorage("recentMeetingLimit") private var recentLimit = 15
    @AppStorage("recentMeetingDays") private var recentDays = 30
    @AppStorage("chatFontSize") private var chatFontSize = 12.0
    @AppStorage("showTranscriptTabs") private var showTranscriptTabs = false
    @AppStorage("selfName") private var selfName = ""
    @AppStorage("selfAliases") private var selfAliases = SelfName.defaultAliases.joined(separator: ", ")

    private var kinds: Set<NoteKind> { Set(kindsRaw.split(separator: ",").compactMap { NoteKind(rawValue: String($0)) }) }
    private func set(_ k: NoteKind, _ on: Bool) {
        var s = kinds
        if on { s.insert(k) } else if s.count > 1 { s.remove(k) }   // keep at least one
        kindsRaw = NoteKind.allCases.filter { s.contains($0) }.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        Form {
            Section("默认生成的会议内容（每种是一份独立文件，至少选一种）") {
                ForEach(NoteKind.allCases) { k in
                    Toggle(isOn: Binding(get: { kinds.contains(k) }, set: { set(k, $0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(NSLocalizedString(k.rawValue, comment: ""))   // rawValue is a stored/file value; localize at display
                            Text(hint(k)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("默认文件格式") {
                Picker("", selection: $format) {
                    Text("Markdown（推荐，保留彩色卡片和表格）").tag(ExportFormat.md)
                    Text("纯文本 txt").tag(ExportFormat.txt)
                    Text("Word docx").tag(ExportFormat.docx)
                }.pickerStyle(.radioGroup).labelsHidden()
            }
            Section("生成时") {
                Toggle("把每次「生成纪要」时的选择记为新的默认", isOn: $remember)
                Text("关闭（推荐）时，生成窗口里的修改只对那一次有效，默认值只在这里改。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("人名识别") {
                TextField("我的名字", text: $selfName)
                TextField("录音里常被识别成的写法（逗号分开）", text: $selfAliases)
                Text("纠错和生成纪要时，录音里的这些写法都按「\(selfName.isEmpty ? String(localized: "你") : selfName)」本人处理。自动录制的 Teams 会议还会读取邀请里的参会人名单，人名按名单写法统一；手动录的会议可在详情页点「从日历读取参会人」。如果名单里确实有一位同名或发音相近的同事，会提示大模型结合上下文判断。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            afterNotesSection(auto: true, title: "生成纪要后自动删除 · 自动模式录的会议")
            afterNotesSection(auto: false, title: "生成纪要后自动删除 · 手动录音或导入的会议")
            Section("显示") {
                Stepper("左侧会议列表的会议名字号：\(Int(listFontSize))", value: $listFontSize, in: 9...16, step: 1)
                Stepper("聊天记录的字号：\(Int(chatFontSize))", value: $chatFontSize, in: 10...18, step: 1)
                Toggle("生成纪要后仍显示「原始稿 / 纠错稿 / 纠错还原稿」标签", isOn: $showTranscriptTabs)
                Text("默认关闭：会议生成纪要后，详情页只显示纪要完整版、精要和聊天，原始稿等文件仍保存在会议文件夹里。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DepartmentSettingsSection()
            Section("左侧列表") {
                Stepper("每个项目最多直接显示 \(recentLimit) 场会议", value: $recentLimit, in: 3...100)
                Stepper("早于 \(recentDays) 天的会议收进「展开过往会议」", value: $recentDays, in: 1...365)
                Text("超过任意一个标准的会议会自动折叠，点项目下的「展开过往会议」查看，再点「收起过往会议」折叠。")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("最多 Pin \(pinLimit) 场会议到「Pinned Meetings」", value: $pinLimit, in: 1...50)
                Text("左侧会议右键「Pin 到最前面」；已 Pin 的会议右键「取消 Pin」。调小上限不会自动取消已有的 Pin。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("这些默认值用在") {
                Text("· 会议详情的「生成纪要」窗口（默认勾选）\n· 批量处理里的「批量生成纪要」\n· 录音结束后自动执行到「生成纪要」时（新录音的自动执行、自动模式）")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    /// Four separate switches; all off by default. Files go to the Trash.
    @ViewBuilder private func afterNotesSection(auto: Bool, title: LocalizedStringKey) -> some View {
        let o = model.afterNotesDeletion(auto: auto)
        Section(title) {
            ForEach([(\AfterNotesDeletion.audio, String(localized: "录音文件")), (\.raw, String(localized: "原始稿")), (\.corrected, String(localized: "纠错稿")), (\.restored, String(localized: "纠错还原稿"))], id: \.1) { kp, name in
                Toggle(name, isOn: Binding(get: { o[keyPath: kp] }, set: { v in var n = o; n[keyPath: kp] = v; model.setAfterNotesDeletion(n, auto: auto) }))
            }
            Text("默认都不删除。打开后，这类会议每次生成纪要成功（有完整版或精要）时，就把勾选的文件移到废纸篓，需要时可以从废纸篓恢复。纪要完整版、精要、译文和聊天记录不会删除。删除录音后不能再重新转录；删除纠错稿后不能再重新生成纪要。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func hint(_ k: NoteKind) -> String {
        switch k {
        case .restored: return String(localized: "按原话顺序整理的纠错后全文，不做归纳")
        case .full: return String(localized: "按议题完整记录讨论、决议、风险和待办")
        case .brief: return String(localized: "只保留结论、决议和待办，一页看完")
        }
    }
}
