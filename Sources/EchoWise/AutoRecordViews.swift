import EchoWiseCore
import SwiftUI

/// 设置 → 录音与自动模式
struct AutoRecordSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var checking = false
    @State private var loading = false
    @State private var newDate = Date()
    @State private var whiteCounts: [String: Int] = [:]
    @State private var blackCounts: [String: Int] = [:]

    private func suggest() {
        loading = true
        Task {
            let (w, b) = await model.keywordSuggestions()
            for (k, n) in w { whiteCounts[KeywordItem(k).id] = n; model.autoConfig.whitelist.append(KeywordItem(k)) }
            for (k, n) in b { blackCounts[KeywordItem(k).id] = n; model.autoConfig.blacklist.append(KeywordItem(k)) }
            loading = false
        }
    }

    var body: some View {
        Form {
            Section("录音") {
                Toggle("同时录制电脑播放的声音（Teams 会议里其他人的声音）", isOn: $model.captureSystemAudio)
                Text("戴耳机开会时，麦克风只能录到你自己。打开后会同时录下电脑播放的声音，录音结束时与麦克风合成一条录音。第一次使用时 macOS 会请你允许 EchoWise「录制系统音频」。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("自动模式") {
                CalendarGuide()
                Toggle("自动录制 Teams 会议", isOn: Binding(get: { model.autoMode }, set: { on in Task { await model.setAutoMode(on) } }))
                Toggle("自动开始录音时弹出通知", isOn: Binding(get: { model.autoNotify }, set: { on in Task { await model.setAutoNotify(on) } }))
                    .disabled(!model.autoMode)
                Picker("录音结束后", selection: $model.autoConfig.followUp) {
                    ForEach(AutoFollowUp.allCases) { Text($0.title).tag($0) }
                }
                Text("用于自动录音和「一键开始录音」（一键录音至少会本机转录）。转录前确认语言的弹窗无人操作时，\(Int(languageAutoStartDelay)) 秒后按预选语言自动开始。纠错和生成纪要是自动还是手动，见下方「自动执行方式」；生成纪要沿用你上次选的类型和格式。").font(.caption).foregroundStyle(.secondary)
                Text("正在录一场会议时，下一场会议到点不会打断它：只有检测到你已在 Teams 里进入下一场会议（出现以它命名的会议窗口），才会结束当前录音并开始录下一场。读不到窗口标题时，到点也不会切换。").font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("同时满足以下条件时自动开始录音，录音以会议标题命名，存入「主页」项目：")
                    Text("· 日历上有一个你已接受的 Teams 会议正在进行（开始前 \(fmt(model.autoConfig.earlyJoinMinutes)) 分钟起）")
                    Text("· 屏幕没有锁定")
                    Text("· 你已进入这场会议并开启了音频：Teams 正在使用麦克风，并且有一个以这场会议标题命名的 Teams 窗口（允许读取窗口标题时）；连续 \(AutoRecordRules.joinChecks) 次检查都满足才开始，Teams 只是短暂打开麦克风不会触发。入会时选「不使用音频」不会开始")
                    Text("会议中关闭音频：录音自动暂停，每 \(fmt(model.autoConfig.checkIntervalSeconds)) 秒检查一次，重新开启音频后自动继续。")
                    Text("自动停止：离开会议（会议窗口关闭 \(fmt(model.autoConfig.leaveDebounceSeconds)) 秒后）；录满 \(fmt(model.autoConfig.maxMinutes)) 分钟（暂停的时间不算，几段一起算）；或会议时间结束时音频仍是关闭的。")
                    Text("离开后在会议结束前重新入会：自动接着录新的一段，结束后合并到同一场会议，左侧只显示一条；录音结束后的后续步骤在会议结束后才执行。")
                }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("自动执行方式（录音结束、导入、自动模式后的 转录 → 纠错 → 生成纪要）") {
                Picker("第 2 步 纠错", selection: $model.autoCorrect) {
                    Text("自动：采纳把握高的建议，不弹框").tag(true)
                    Text("手动：弹框逐条确认").tag(false)
                }
                if model.autoCorrect {
                    Toggle("自动纠错后，把握低的词留给我复核（不阻塞后续步骤）", isOn: $model.reviewAfterAuto)
                        .padding(.leading, 16)
                }
                Picker("第 3 步 生成纪要", selection: $model.autoNotes) {
                    Text("自动：纠错完成后接着生成").tag(true)
                    Text("手动：停在纠错，纪要自己点「生成纪要」").tag(false)
                }
                Toggle("从我手动编辑纪要时改的错字中学习（列入纠错词库「待加入」）", isOn: $model.learnFromEdits)
                Text(model.autoCorrect && model.reviewAfterAuto
                     ? "自动纠错只改模型把握高的词；把握低的保持原样，会议上会出现「复核纠错」提示（开了通知还会提醒你）。你确认或改正的结果、以及纠错弹框里的选择，都会写进纠错词库：同样的识别错误以后直接改正，模型检测时也会参考这些人工确认过的例子，需要你手动改的会越来越少。手动点「从转录开始全部重新执行」时总会走完三步。"
                     : "自动纠错只改模型把握高的词，其余保持原样，也不会写进纠错词库；想逐条确认可在会议里点「重新纠错」。纠错弹框里你的选择会写进纠错词库，以后自动改正。手动点「从转录开始全部重新执行」时总会走完三步。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("白名单：只自动录制这些主题的会议") {
                Toggle("只自动录制标题含有白名单关键词的会议", isOn: $model.autoConfig.whitelistOn)
                if model.autoConfig.whitelistOn && !model.autoConfig.whitelist.contains(where: \.on) {
                    Label("还没有勾选任何关键词，自动模式不会录制任何会议。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
                KeywordListEditor(items: $model.autoConfig.whitelist, counts: whiteCounts,
                                  placeholder: "添加关键词，如 项目名、Sprint")
                HStack {
                    Button(loading ? "正在读取日历…" : "根据日历推荐关键词") { suggest() }.disabled(loading || !CalendarReader.authorized)
                    Text("推荐的关键词默认不勾选，勾选后才生效。不区分大小写和空格（Room 3 = Room3）。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("黑名单：一律不自动录制（优先于白名单）") {
                KeywordListEditor(items: $model.autoConfig.blacklist, counts: blackCounts, placeholder: "添加关键词，如 OOO、Canceled")
                Toggle("周末不自动录制", isOn: $model.autoConfig.skipWeekends)
                Toggle("调休上班日（周末补班）照常录制", isOn: $model.autoConfig.recordOnMakeupWorkdays)
                    .disabled(!model.autoConfig.skipWeekends).padding(.leading, 18)
                Toggle("法定节假日不自动录制", isOn: $model.autoConfig.skipHolidays)
                Text("节假日和调休按日历里的节假日日历（如订阅的「中国大陆节假日」）里标着「（休）」「（班）」的日期判断。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    DatePicker("指定日期不录制", selection: $newDate, displayedComponents: .date)
                    Button("添加") {
                        let k = AutoRecordRules.dayKey(newDate)
                        if !model.autoConfig.blockedDates.contains(k) { model.autoConfig.blockedDates = (model.autoConfig.blockedDates + [k]).sorted() }
                    }
                }
                ForEach(model.autoConfig.blockedDates, id: \.self) { d in
                    HStack {
                        Image(systemName: "calendar.badge.minus").foregroundStyle(.secondary)
                        Text(d).monospacedDigit()
                        Spacer()
                        Button { model.autoConfig.blockedDates.removeAll { $0 == d } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
            }
            Section("时间设置") {
                NumberRow(title: "最长录音时长", unit: "分钟", value: $model.autoConfig.maxMinutes, range: 5...480, step: 5)
                NumberRow(title: "判定离开会议前等待", unit: "秒", value: $model.autoConfig.leaveDebounceSeconds, range: 10...600, step: 10)
                NumberRow(title: "检查间隔", unit: "秒", value: $model.autoConfig.checkIntervalSeconds, range: 5...120, step: 5)
                NumberRow(title: "入会检测间隔（会议进行中、还没开始录音时）", unit: "秒", value: $model.autoConfig.joinCheckSeconds, range: 1...30, step: 1)
                NumberRow(title: "连续确认入会次数（1 = 一检测到就开始）", unit: "次", value: $model.autoConfig.joinConfirmChecks, range: 1...5, step: 1)
                Text("开始录音大约在入会后「入会检测间隔 × 连续确认次数」秒内，默认约 3–6 秒。确认次数越少越灵敏，但短暂打开麦克风（如试音）也可能触发。")
                    .font(.caption).foregroundStyle(.secondary)
                NumberRow(title: "会议开始前可提前录音", unit: "分钟", value: $model.autoConfig.earlyJoinMinutes, range: 0...30, step: 1)
                Button("恢复默认值") { let f = model.autoConfig.followUp; model.autoConfig = AutoRecordConfig(); model.autoConfig.followUp = f }
            }
            Section("区分「关闭音频」和「离开会议」") {
                if AudioProcesses.canReadWindowTitles {
                    Label("已允许：EchoWise 会读取 Teams 的窗口标题，会议窗口关掉就判定为离开会议。", systemImage: "checkmark.circle").foregroundStyle(.green)
                } else {
                    Text("关闭音频和离开会议时，Teams 都会关掉麦克风。允许 EchoWise 读取 Teams 的窗口标题后，就能分清两者：会议窗口还在 = 只是关了音频（暂停），会议窗口没了 = 已离开（停止）。不允许时，两种情况都先暂停，到会议预定的结束时间再停止。EchoWise 只读取窗口标题，不录屏、不截图。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("允许读取窗口标题…") { AudioProcesses.requestWindowTitles() }
                }
            }
            if CalendarReader.authorized {
                Section(model.autoMode ? "当前状态" : "当前状态（自动模式未打开，仅供核对）") {
                    LabeledContent("日历权限", value: CalendarReader.authorized ? String(localized: "已允许") : String(localized: "未允许"))
                    LabeledContent("屏幕", value: model.autoStatus.locked ? String(localized: "已锁定") : String(localized: "未锁定"))
                    if let n = model.autoStatus.dayNote { LabeledContent("日期", value: n) }
                    LabeledContent("Teams 麦克风", value: model.autoStatus.teamsMic ? String(localized: "正在使用") : String(localized: "未使用"))
                    LabeledContent("已入会的会议", value: model.autoStatus.joinedTitle ?? String(localized: "无"))
                    if let p = model.autoPending { LabeledContent("等待重新入会", value: p.event.title) }
                    if let s = model.autoSession {
                        LabeledContent("正在自动录制", value: s.event.title)
                    }
                    if model.autoStatus.today.isEmpty {
                        Text("今天日历上没有会议。").foregroundStyle(.secondary)
                    } else {
                        ForEach(model.autoStatus.today) { m in
                            HStack {
                                Text(m.start.formatted(date: .omitted, time: .shortened) + "–" + m.end.formatted(date: .omitted, time: .shortened))
                                    .monospacedDigit().foregroundStyle(.secondary)
                                Text(m.title).lineLimit(1)
                                Spacer()
                                if let why = model.autoStatus.blocked[m.id] {
                                    Text("不录：\(why)").font(.caption).foregroundStyle(.orange)
                                }
                                if model.autoStatus.blocked[m.id] == nil {
                                    Text(model.autoSession?.event.id == m.id ? "正在录制" : "会自动录制").font(.caption.bold()).foregroundStyle(.green)
                                }
                                Text(m.reply).font(.caption).foregroundStyle(m.accepted ? Color.green : Color.secondary)
                                if model.autoConfig.overrides[m.id] != nil {
                                    Button { model.setAutoOverride(m, nil) } label: {
                                        Label("手动", systemImage: "arrow.uturn.backward").font(.caption2)
                                    }
                                    .buttonStyle(.borderless).foregroundStyle(.purple)
                                    .help("这场会议是你手动设置的，不受黑白名单等规则限制。点一下恢复按规则判断")
                                }
                                Toggle("", isOn: Binding(get: { model.autoStatus.blocked[m.id] == nil },
                                                         set: { model.setAutoOverride(m, $0) }))
                                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                                    .disabled(m.allDay || m.end < Date() || model.autoSession?.event.id == m.id)
                                    .help("手动设置这场会议要不要自动录。设置后不再受接受状态、Teams、白名单、黑名单和日期规则限制")
                            }
                        }
                    }
                    HStack {
                        if let t = model.autoStatus.checked { Text("上次检查 \(t.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("立即检查") { checking = true; Task { await model.autoTick(); checking = false } }.disabled(checking)
                    }
                }
            }
            Section("日历来源") {
                Text("EchoWise 读取 macOS「日历」里的会议。请先在 系统设置 → 互联网账户 添加公司的 Exchange / Microsoft 365 账号并打开「日历」。EchoWise 只读取，不会修改日历。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
        .task { if CalendarReader.authorized { await model.autoTick() } }
    }
}

/// 设置 → 关于
struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 80, height: 80)
                Text("EchoWise").font(.title.bold())
                Text(AppModel.appVersion).font(.title3).foregroundStyle(.secondary)
                Text(Brand.slogan).font(.headline)
                Text(Brand.pipeline).foregroundStyle(.secondary)
                LanguagePicker().padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 8) {
                    Label("产品愿景", systemImage: "sparkles").font(.headline)
                    ForEach(AboutView.visionLines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                    Label("企业隐私数据保护", systemImage: "lock.shield.fill").font(.headline).foregroundStyle(.green).padding(.top, 4)
                    ForEach(AboutView.privacyLines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.callout)
                .padding(14).frame(maxWidth: 560, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.35)))
                VStack(alignment: .leading, spacing: 6) {
                    Text("数据与风险说明").font(.headline)
                    ForEach(AboutView.riskLines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.callout)
                .padding(14).frame(maxWidth: 560, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                UpdateSettingsRow()
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }

    static let visionLines = [
        String(localized: "让每一场会议都被准确记录、被真正理解：EchoWise 把录音、转录、纠错和纪要整理连成一条线，开完会纪要就已经在手边。"),
        String(localized: "越用越懂你：你确认过的人名、专有名词和术语会进入本机纠错词库，用得越久，识别越准，需要你动手改的越少。"),
    ]
    static let privacyLines = [
        String(localized: "· 录音与转录全程在本机离线完成，原始音频永远不离开这台 Mac。"),
        String(localized: "· 企业用户可以在 设置 →「模型」里添加自定义服务，填写企业认证过的大模型服务地址（企业网关 / 私有部署），会议内容只会发送到这个地址，不会发送到未经企业认证的外部服务商。"),
        String(localized: "· 也可以选用本机 Ollama，让会议内容完全不出本机；首次向任何外部服务发送内容前，EchoWise 都会先征得你的同意。"),
    ]
    static let riskLines = [
        String(localized: "EchoWise 是开源的本地会议助手（MIT 许可），不收集任何使用数据。"),
        String(localized: "· 录音：原始音频只保存在这台 Mac 上（EchoWise 的应用数据目录），不会上传或发送到这台设备以外。"),
        String(localized: "· 转录：由 App 内置的 whisper.cpp 引擎在本机离线完成，全程不联网，转录稿同样只保存在本机。"),
        String(localized: "· 纠错与纪要：只把转录后的文字发送给你在设置里配置的大模型服务，不发送任何音频。想完全不出本机，可以选用本机 Ollama；使用云端服务时，请确认它符合你所在组织的数据政策。"),
        String(localized: "· 自动模式：只在你已接受的 Teams 会议进行中、电脑处于使用状态且你已入会并开启音频时才开始录音；关闭音频时暂停，离开会议后停止，最长时长可在设置里调整。录音结束后是否自动转录、纠错、生成纪要由你在设置里选择，默认只录音。日历只读取，不做修改。"),
        String(localized: "· 请遵守当地法律和所在组织关于会议录音的规定，需要时提前告知参会人。"),
    ]
    static var riskText: String { riskLines.joined(separator: "\n") }
    static var creditsText: String {
        String(localized: "产品愿景") + "\n" + visionLines.joined(separator: "\n") + "\n\n" + String(localized: "企业隐私数据保护") + "\n" + privacyLines.joined(separator: "\n")
            + "\n\n" + String(localized: "数据与风险说明") + "\n" + riskText
    }
}

func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

/// A number field + stepper with a unit, e.g. 最长录音时长 [ 60 ] 分钟 ±.
struct NumberRow: View {
    let title: LocalizedStringKey
    let unit: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number.precision(.fractionLength(0...1)))
                    .multilineTextAlignment(.trailing).frame(width: 64).textFieldStyle(.roundedBorder)
                Text(unit).foregroundStyle(.secondary)
                Stepper("", value: $value, in: range, step: step).labelsHidden()
            }
        }
    }
}

/// 批量处理: pick meetings, then 转录 / 纠错 / 生成纪要 them one after another.
struct BatchSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var action: AppModel.BatchAction = .transcribe
    @State private var picked: Set<String> = []
    @State private var onlyPending = true
    @AppStorage("lastKinds") private var lastKinds = NoteKind.brief.rawValue
    @AppStorage("lastFormat") private var savedFormat = ExportFormat.md
    @AppStorage("rememberNoteChoice") private var remember = false
    @State private var format = ExportFormat.md
    @State private var kinds: Set<NoteKind> = []

    private var rows: [Meeting] {
        model.visibleMeetings.filter { m in
            guard onlyPending else { return true }
            return m.state(of: action.step) != .done   // not done yet, or stale after an earlier step was redone
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量处理").font(.title2.bold())
            Picker("", selection: $action) { ForEach(AppModel.BatchAction.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: action) { _, _ in picked = [] }
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("只显示这一步还没完成的", isOn: $onlyPending)
                Spacer()
                Button("全选可处理") { picked = Set(rows.filter { model.batchBlocker($0, action) == nil }.map(\.id)) }
                Button("全不选") { picked = [] }
            }
            List {
                ForEach(rows) { m in
                    let blocker = model.batchBlocker(m, action)
                    Toggle(isOn: Binding(get: { picked.contains(m.id) }, set: { on in if on { picked.insert(m.id) } else { picked.remove(m.id) } })) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.title).lineLimit(1)
                                Text("\(model.projectName(m.projectPath ?? "")) · \(m.minuteString) · 时长 \(formatDurationCN(m.duration))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let blocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                            else { StatusBadge(meeting: m, busy: nil) }
                        }
                    }.disabled(blocker != nil)
                }
            }.frame(minHeight: 280)
            if action == .notes {
                HStack {
                    ForEach(NoteKind.allCases) { k in
                        Toggle(k.uiKindName, isOn: Binding(get: { kinds.contains(k) }, set: { on in if on { kinds.insert(k) } else { kinds.remove(k) } }))
                    }
                    Spacer()
                    Picker("格式", selection: $format) { ForEach(ExportFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.frame(width: 160)
                }
            }
            HStack {
                Text("已选 \(picked.count) 场").foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始\(action.title)") { start() }.keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty || (action == .notes && kinds.isEmpty) || model.batch != nil)
            }
        }
        .padding(20).frame(width: 760, height: 620)
        .onAppear { kinds = Set(lastKinds.split(separator: ",").compactMap { NoteKind(rawValue: String($0)) }); if kinds.isEmpty { kinds = [.brief] }; format = savedFormat }
    }

    private var hint: String {
        switch action {
        case .transcribe: return String(localized: "按顺序一场接一场在本机转录（转录很占内存，所以不会同时进行），不需要联网。")
        case .correct: return String(localized: "一场一场检测纠错词。有需要确认的词时会弹框等你确认，确认后自动进行下一场；点「稍后再处理」会跳过这一场。")
        case .notes: return String(localized: "一场接一场生成纪要，类型和格式按下面的选择。只能选已经完成纠错的会议。")
        }
    }

    private func start() {
        let order = model.visibleMeetings.filter { picked.contains($0.id) }.sorted { $0.date < $1.date }.map(\.id)
        let ks = NoteKind.allCases.filter { kinds.contains($0) }
        if action == .notes, remember { lastKinds = ks.map(\.rawValue).joined(separator: ","); savedFormat = format }
        model.runBatch(action, ids: order, kinds: ks, format: format)
        dismiss()
    }
}

/// Shown above the detail while a batch runs.
struct BatchBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let b = model.batch {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: "\(b.action) \(b.index)/\(b.total)" + (b.current.isEmpty ? "" : String(localized: " · 当前「\(b.current)」"))
                     + (b.skipped > 0 ? String(localized: " · 已跳过 \(b.skipped)") : ""))
                    .lineLimit(1)
                Spacer()
                Button("停止批量") { model.cancelBatch() }.help("不再处理后面的会议；正在进行的这一场可在卡片上「中断」")
            }
            .font(.callout).padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.12)).foregroundStyle(Color.primary)
        }
    }
}

/// Tick / add / remove keywords. Ticked ones take effect; ticked first, then the rest by name.
struct KeywordListEditor: View {
    @Binding var items: [KeywordItem]
    var counts: [String: Int]
    let placeholder: LocalizedStringKey
    @State private var draft = ""

    var body: some View {
        let sorted = items.indices.sorted { a, b in
            items[a].on != items[b].on ? items[a].on : items[a].text.localizedStandardCompare(items[b].text) == .orderedAscending
        }
        if items.isEmpty {
            Text("还没有关键词。").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(sorted, id: \.self) { i in
            HStack {
                Toggle(isOn: $items[i].on) { Text(items[i].text) }
                if let n = counts[items[i].id], n > 0 {
                    Text("日历中 \(n) 场").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { items.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("移除")
            }
        }
        HStack {
            TextField(placeholder, text: $draft).textFieldStyle(.roundedBorder).onSubmit(add)
            Button("添加并勾选", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        let k = KeywordItem(draft, on: true)
        guard !k.id.isEmpty else { return }
        if let i = items.firstIndex(where: { $0.id == k.id }) { items[i].on = true } else { items.append(k) }
        draft = ""
    }
}

/// 人 = recording started by you (or imported), 自 = started by 自动模式.
struct OriginTag: View {
    let auto: Bool
    var body: some View {
        Text(auto ? "自" : "人")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: 16, height: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(auto ? Color.purple : Color.gray))
            .help(auto ? "系统自动开启的录音（自动模式）" : "手动开启的录音或导入的音频")
    }
}

/// Top-bar line: 手动模式 / 自动模式 · 下一场「…」还有 25 分钟 / 自动模式 · 未检测到符合条件的会议.
struct AutoModeBadge: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let (icon, text, color, tip) = content(at: ctx.date)
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(text).lineLimit(1).truncationMode(.tail)
            }
            // Fixed width so the toolbar does not shift whenever the countdown text changes length.
            .frame(width: 320, alignment: .leading)
            .font(.callout).help(tip)
        }
    }

    private func content(at now: Date) -> (String, String, Color, String) {
        guard model.autoMode else { return ("hand.raised", String(localized: "手动模式"), .secondary, String(localized: "自动模式未打开，可在 设置 →「录音与自动模式」打开")) }
        if let s = model.autoSession { return ("record.circle", String(localized: "自动 · 正在录制「\(s.event.title)」"), .red, String(localized: "自动模式已开启，正在录制「\(s.event.title)」")) }
        guard CalendarReader.authorized else { return ("calendar.badge.exclamationmark", String(localized: "自动 · 需要允许读取日历"), .orange, String(localized: "自动模式要读取 Mac 的「日历」才知道什么时候开会。请到 设置 →「录音与自动模式」点「允许读取日历」，按提示操作即可")) }
        if model.calendar.hasWorkCalendar() == false {
            return ("calendar.badge.exclamationmark", String(localized: "自动 · Mac 日历里还没有公司会议"), .orange, String(localized: "Mac 日历里没有找到公司 Exchange（Outlook）日历。请到 设置 →「录音与自动模式」查看添加方法"))
        }
        guard let n = model.autoNext else { return ("calendar", String(localized: "自动 · 未检测到符合条件的会议"), .secondary, String(localized: "未来 14 天内没有符合自动录音条件的 Teams 会议")) }
        return ("calendar.badge.clock", String(localized: "自动 · \(Self.whenText(n.start, now: now))「\(n.title)」"), .purple,
                String(localized: "自动模式已开启。下一场会自动录制的会议：\(n.title)，\(Self.beijing(n.start, withDate: true))（北京时间）开始"))
    }

    static let bj = TimeZone(identifier: "Asia/Shanghai")!

    /// < 1 h: 还有 25 分钟；same day (Beijing time): 还有 2 小时 05 分钟；other day: 11月13日 09:30 开始（北京时间）.
    static func whenText(_ start: Date, now: Date) -> String {
        let mins = max(1, Int(ceil(start.timeIntervalSince(now) / 60)))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = bj
        if mins < 60 { return String(localized: "\(mins) 分钟后") }
        if cal.isDate(start, inSameDayAs: now) { return String(format: String(localized: "%d 小时 %02d 分钟后"), mins / 60, mins % 60) }
        return String(localized: "\(beijing(start, withDate: true)) 开始（北京时间）")
    }

    static func beijing(_ d: Date, withDate: Bool) -> String {
        let f = DateFormatter(); f.timeZone = bj; f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = withDate ? "M月d日 HH:mm" : "HH:mm"
        return f.string(from: d)
    }
}

/// Friendly, step-by-step help when 自动模式 cannot read the Outlook calendar:
/// no permission yet, permission denied, or no Outlook / Exchange account in macOS 日历. Shows nothing when all is well.
struct CalendarGuide: View {
    @EnvironmentObject var model: AppModel
    @State private var asking = false

    var body: some View {
        if !CalendarReader.authorized {
            box(title: CalendarReader.denied ? String(localized: "EchoWise 还不能读取 Mac 的「日历」") : String(localized: "允许 EchoWise 读取 Mac 的「日历」，自动模式才能工作"),
                lines: CalendarReader.denied
                    ? [String(localized: "之前选了「不允许」，或升级后需要重新允许一次。"),
                       String(localized: "1. 点下面「打开系统设置 → 日历」"),
                       String(localized: "2. 找到 EchoWise，把开关打开（已经打开的话，先关掉再打开一次）"),
                       String(localized: "3. 回到这里，状态会自动更新")]
                    : [String(localized: "EchoWise 只读取会议的标题、时间和参会人，用来判断什么时候自动录音，不会修改你的日历。"),
                       String(localized: "点「允许读取日历」，在系统弹框里选「允许完全访问」即可。")]) {
                if !CalendarReader.denied {
                    Button(asking ? "请在系统弹框里选择…" : "允许读取日历") {
                        asking = true
                        Task { _ = await model.calendar.requestAccess(); asking = false; await model.autoTick(); model.objectWillChange.send() }
                    }.disabled(asking)
                }
                Button("打开系统设置 → 日历") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
            }
        } else if model.calendar.hasWorkCalendar() == false {
            box(title: String(localized: "Mac 日历里还没有公司会议"),
                lines: [String(localized: "EchoWise 读取的是 Mac 自带的「日历」App，不直接连接 Outlook。把公司账户加到 Mac 日历一次即可（这一步不是给 EchoWise 授权）："),
                        String(localized: "1. 点下面「打开 互联网账户」"),
                        String(localized: "2. 选「Microsoft Exchange」（或「Outlook.com」），用公司邮箱登录"),
                        String(localized: "3. 只需勾选「日历」，几分钟后 Teams 会议就会出现在这里"),
                        String(localized: "已经添加过但看不到会议：打开「日历」App，确认左侧公司日历已勾选。")]) {
                Button("打开 互联网账户") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!)
                }
                Button("打开 日历 App") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")) }
                Button("重新检测") { Task { await model.autoTick(); model.objectWillChange.send() } }
            }
        }
    }

    private func box<B: View>(title: String, lines: [String], @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "calendar.badge.exclamationmark").font(.headline).foregroundStyle(.orange)
            ForEach(lines, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack { buttons() }.padding(.top, 2)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
