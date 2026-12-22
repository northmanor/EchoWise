import EchoWiseCore
import SwiftUI

/// 设置 → 清除历史: what EchoWise keeps on this Mac, and a filtered, project-grouped list to clean up.
struct CleanupSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var from = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var allDates = true
    @State private var selected: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var mode: CleanupMode = .audio
    @State private var confirming = false
    @State private var running = false
    @State private var result: AppModel.CleanupResult?

    private struct Group: Identifiable { let id: String; let name: String; let meetings: [Meeting] }

    private var inRange: [Meeting] {
        let ms = model.meetings.sorted { $0.date > $1.date }
        return allDates ? ms : Cleanup.filter(ms, from: from, to: to)
    }

    private var groups: [Group] {
        Dictionary(grouping: inRange) { $0.projectPath ?? "" }
            .map { Group(id: $0.key, name: $0.key.isEmpty ? String(localized: "未归属项目") : model.projectName($0.key), meetings: $0.value) }
            .sorted { ($0.meetings.first?.date ?? .distantPast) > ($1.meetings.first?.date ?? .distantPast) }
    }

    private func use(_ ms: [Meeting]) -> MeetingUsage { ms.reduce(MeetingUsage()) { $0 + (model.usage[$1.id] ?? .init()) } }
    private var selectable: [Meeting] { inRange.filter { model.cleanupBlocker($0) == nil } }
    private var chosen: [Meeting] { inRange.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            dashboard
            Divider()
            filterBar
            list
            actionBar
        }
        .frame(minWidth: 760, minHeight: 640)
        .onAppear { model.refreshStorage(includeProjects: true); expanded = Set(groups.map(\.id)) }
        .onChange(of: allDates) { _, _ in prune() }
        .onChange(of: from) { _, _ in prune() }
        .onChange(of: to) { _, _ in prune() }
        .confirmationDialog("确认删除？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) { run() }
            Button("取消", role: .cancel) {}
        } message: { Text(confirmMessage) }
        .alert(resultTitle, isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("好") { result = nil }
        } message: { Text(resultMessage) }
    }

    // MARK: dashboard

    private var dashboard: some View {
        let all = model.meetings
        let total = model.storageTotal
        let archived = all.filter(\.isArchived).count
        let notedWithAudio = all.filter { !$0.outputs.isEmpty && $0.audioCleared != true }
        let reclaim = notedWithAudio.reduce(Int64(0)) { $0 + (model.usage[$1.id]?.audio ?? 0) }
        let dates = all.map(\.date)
        let span = dates.min().map { a in "\(Self.day.string(from: a)) — \(Self.day.string(from: dates.max() ?? a))" } ?? "—"
        let byProject = Dictionary(grouping: all) { $0.projectPath ?? "" }
            .map { (name: $0.key.isEmpty ? String(localized: "未归属项目") : model.projectName($0.key), count: $0.value.count, bytes: use($0.value).total) }
            .sorted { $0.bytes > $1.bytes }.prefix(3)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                card("会议总数", String(localized: "\(all.count) 场"), archived > 0 ? String(localized: "其中已归档 \(archived) 场") : String(localized: "含手动和自动录音、导入"))
                card("占用空间", formatBytes(total.total), String(localized: "录音 \(formatBytes(total.audio)) · 文字 \(formatBytes(total.text))"))
                card("时间跨度", span, String(localized: "最早 — 最近一场会议"))
                card("可释放的录音", formatBytes(reclaim), String(localized: "\(notedWithAudio.count) 场已生成纪要但仍保留录音"))
            }
            if !byProject.isEmpty {
                HStack(spacing: 14) {
                    Text("占用最多的项目").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(byProject.enumerated()), id: \.offset) { _, p in
                        Text("\(p.name)：\(p.count) 场 · \(formatBytes(p.bytes))").font(.caption)
                    }
                }
            }
        }
    }

    private func card(_ title: LocalizedStringKey, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: filter

    private var filterBar: some View {
        HStack(spacing: 10) {
            Toggle("全部日期", isOn: $allDates).toggleStyle(.checkbox)
            DatePicker("从", selection: $from, displayedComponents: .date).disabled(allDates).fixedSize()
            DatePicker("到", selection: $to, displayedComponents: .date).disabled(allDates).fixedSize()
            Menu("快速选择") {
                Button("近 7 天") { range(days: 7) }
                Button("近 30 天") { range(days: 30) }
                Button("近 90 天") { range(days: 90) }
                Button("30 天以前") { older(than: 30) }
                Button("90 天以前") { older(than: 90) }
            }.fixedSize()
            Spacer()
            Text("筛选出 \(inRange.count) 场 · \(formatBytes(use(inRange).total))").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func range(days: Int) {
        allDates = false; to = Date()
        from = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date()) ?? Date()
    }

    private func older(than days: Int) {
        allDates = false
        from = model.meetings.map(\.date).min() ?? Date()
        to = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
    }

    /// Keep the selection to meetings still shown by the filter.
    private func prune() { selected.formIntersection(Set(inRange.map(\.id))) }

    // MARK: list

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { selected = Set(selectable.map(\.id)) } label: { Label("全选", systemImage: "checkmark.square") }
                    .disabled(selectable.isEmpty)
                Button { selected = [] } label: { Label("全不选", systemImage: "square") }.disabled(selected.isEmpty)
                Button(expanded.count == groups.count ? "全部收起" : "全部展开") {
                    expanded = expanded.count == groups.count ? [] : Set(groups.map(\.id))
                }
                Spacer()
                Text("已选 \(chosen.count) 场 · 录音 \(formatBytes(use(chosen).audio)) · 文字 \(formatBytes(use(chosen).text))")
                    .font(.caption.monospacedDigit())
            }
            if inRange.isEmpty {
                ContentUnavailableView("这个日期范围内没有会议", systemImage: "calendar.badge.exclamationmark").frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups) { g in
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(g.id) },
                                                            set: { if $0 { expanded.insert(g.id) } else { expanded.remove(g.id) } })) {
                            ForEach(g.meetings) { m in row(m) }
                        } label: { groupRow(g) }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minHeight: 260)
            }
        }
    }

    private func groupRow(_ g: Group) -> some View {
        let ids = g.meetings.filter { model.cleanupBlocker($0) == nil }.map(\.id)
        let n = ids.filter(selected.contains).count
        let icon = n == 0 ? "square" : n == ids.count ? "checkmark.square.fill" : "minus.square.fill"
        return HStack {
            Button {
                if n == ids.count { selected.subtract(ids) } else { selected.formUnion(ids) }
            } label: { Image(systemName: icon).foregroundStyle(n > 0 ? Color.accentColor : .secondary) }
                .buttonStyle(.borderless).disabled(ids.isEmpty)
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text(g.name).fontWeight(.semibold).lineLimit(1)
            Text(g.id.isEmpty ? "" : g.id).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text("\(g.meetings.count) 场 · \(formatBytes(use(g.meetings).total))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func row(_ m: Meeting) -> some View {
        let blocker = model.cleanupBlocker(m)
        let on = selected.contains(m.id)
        let u = model.usage[m.id] ?? .init()
        return HStack(spacing: 8) {
            Button { if on { selected.remove(m.id) } else { selected.insert(m.id) } } label: {
                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Color.accentColor : .secondary)
            }.buttonStyle(.borderless).disabled(blocker != nil)
            OriginTag(auto: m.autoRecorded == true)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.title).lineLimit(1)
                HStack(spacing: 6) {
                    Text(m.minuteString).monospacedDigit()
                    if m.duration > 0 { Text("时长 \(formatDurationCN(m.duration))") }
                    Text(m.status.label)
                    if m.isArchived { Text("已归档").foregroundStyle(.orange) }
                    if m.audioCleared == true { Text("录音已删除").foregroundStyle(.orange) }
                    if m.transcriptsCleared == true { Text("转译已删除").foregroundStyle(.orange) }
                    if let b = blocker { Text("不能删除：\(b)").foregroundStyle(.red) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("录音 \(formatBytes(u.audio))")
                Text("文字 \(formatBytes(u.text))")
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { guard blocker == nil else { return }; if on { selected.remove(m.id) } else { selected.insert(m.id) } }
        .opacity(blocker == nil ? 1 : 0.55)
    }

    // MARK: action

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("删除内容", selection: $mode) {
                ForEach(CleanupMode.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            Text(mode.detail + String(localized: "所有文件都移到废纸篓，清空废纸篓后才会真正释放空间。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消选择") { selected = [] }.disabled(selected.isEmpty || running)
                Button(role: .destructive) { confirming = true } label: {
                    if running { ProgressView().controlSize(.small) } else { Text("删除所选（\(chosen.count) 场）…") }
                }
                .disabled(chosen.isEmpty || running)
            }
        }
    }

    private var estimate: Int64 {
        let u = use(chosen)
        switch mode {
        case .audio: return u.audio
        case .audioAndTranscripts: return u.audio + chosen.reduce(Int64(0)) { $0 + Cleanup.transcriptFiles($1).reduce(0) { $0 + Cleanup.size($1) } }
        case .all: return u.total
        }
    }

    private var confirmMessage: String {
        String(localized: "将对 \(chosen.count) 场会议执行「\(mode.title)」，约 \(formatBytes(estimate))。\n\(mode.detail)\n文件会移到废纸篓。")
    }

    private func run() {
        let ids = chosen.map(\.id), m = mode
        running = true
        Task {
            let r = await model.cleanup(ids, mode: m)
            selected.subtract(r.mode == .all ? Set(ids) : [])
            running = false
            result = r
        }
    }

    private var resultTitle: String {
        guard let r = result else { return "" }
        return r.failed.isEmpty && r.skipped.isEmpty ? String(localized: "清除完成") : r.done.isEmpty ? String(localized: "没有完成清除") : String(localized: "部分完成")
    }

    private var resultMessage: String {
        guard let r = result else { return "" }
        var s = String(localized: "「\(r.mode.title)」：成功 \(r.done.count) 场，移到废纸篓 \(formatBytes(r.freed))。")
        if !r.skipped.isEmpty { s += "\n\n" + String(localized: "跳过 \(r.skipped.count) 场：") + "\n" + r.skipped.joined(separator: "\n") }
        if !r.failed.isEmpty { s += "\n\n" + String(localized: "失败 \(r.failed.count) 场：") + "\n" + r.failed.joined(separator: "\n") }
        if r.freed > 0 { s += "\n\n" + String(localized: "清空废纸篓后才会真正释放空间；在清空之前，可以从废纸篓把文件放回原处。") }
        return s
    }

    static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
}
