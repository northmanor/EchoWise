import AppKit
import EchoWiseCore
import SwiftUI
import UniformTypeIdentifiers

/// 「聊天」 tab (was 问答): conversations on the left, the open one on the right, a chat box at the bottom where you
/// load what the model should read (this meeting's 完整版 / 精要, other meetings' notes, files from the project folder)
/// and pick the model. Stored as before (qa.json): a conversation = its first message + follow-ups.
struct MeetingChatPanel: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    var onGenerate: (() -> Void)?
    @State private var selected: UUID?
    @State private var newChat = false

    private var all: [QAItem] { model.qa[meeting.id] ?? [] }
    private var conversations: [QAItem] {
        all.filter { $0.parentID == nil }.sorted { last($0) > last($1) }
    }
    private func turns(_ root: QAItem) -> [QAItem] { all.filter { $0.id == root.id || $0.parentID == root.id } }
    private func last(_ root: QAItem) -> Date { turns(root).map { $0.answeredAt ?? $0.askedAt }.max() ?? root.askedAt }
    private var current: QAItem? { newChat ? nil : (conversations.first { $0.id == selected } ?? conversations.first) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            VStack(spacing: 0) {
                if let c = current { ChatThreadView(meeting: meeting, root: c, turns: turns(c)) }
                else { emptyChat }
                Divider()
                ChatComposer(meeting: meeting, root: current) { id in selected = id; newChat = false }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onAppear { model.loadQA(meeting) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对话 \(conversations.count)").font(.subheadline.bold())
                Spacer()
                Button { newChat = true; selected = nil } label: { Label("新对话", systemImage: "square.and.pencil") }
                    .buttonStyle(.borderless).help("开始一个新对话")
            }.padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    if newChat || conversations.isEmpty {
                        row(title: String(localized: "新对话"), meta: String(localized: "在右下方输入第一条消息"), active: true, pending: false).onTapGesture {}
                    }
                    ForEach(conversations) { c in
                        let ts = turns(c)
                        row(title: c.question, meta: String(localized: "\(ts.count) 条 · \(Self.time.string(from: last(c)))"),
                            active: !newChat && c.id == current?.id, pending: ts.contains(where: \.isPending), failed: ts.last?.error != nil)
                            .onTapGesture { selected = c.id; newChat = false }
                            .contextMenu {
                                Button("删除这个对话", role: .destructive) { model.deleteQA(meeting, c) }
                            }
                    }
                }.padding(6)
            }
            if let u = meeting.outputDir?.appendingPathComponent("问答记录.md"), FileManager.default.fileExists(atPath: u.path) {
                Divider()
                Button { NSWorkspace.shared.open(u) } label: { Label("打开聊天记录.md", systemImage: "arrow.up.forward.app").font(.caption) }
                    .buttonStyle(.borderless).padding(8).help("项目文件夹里的全部聊天记录（文件名沿用「问答记录.md」）")
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    private func row(title: String, meta: String, active: Bool, pending: Bool, failed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).lineLimit(2).foregroundStyle(.primary)
            HStack(spacing: 4) {
                if pending { ProgressView().controlSize(.mini) }
                if failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                Text(meta)
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor.opacity(0.15) : Color.clear))
        .contentShape(Rectangle())
    }

    private var emptyChat: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 34)).foregroundStyle(.tertiary)
            Text("和大模型聊这场会议").font(.headline)
            Text("在下方「加载」要它阅读的内容：本会议的纪要完整版或精要、其他会议的纪要、项目文件夹里的文件，可以加载多份。\n例如：「这次会议有哪些待办，分别谁负责？」「附件里的报价和会上的决议一致吗？」\n也可以让 EchoWise 直接修改纪要：「把纪要里的 小王 都改成 王明」，改完可以撤销。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).font(.callout)
            if model.askableKinds(meeting).isEmpty, let onGenerate { Button("先生成纪要", action: onGenerate).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()
}

/// One conversation: your messages on a light grey background, answers below them. Long answers are folded
/// to a few lines (展开全文) and a 「跳到」 menu lists every question, so a long conversation can be skimmed.
struct ChatThreadView: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let root: QAItem
    let turns: [QAItem]
    @State private var expanded: Set<UUID> = []
    @State private var target: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(root.question).font(.subheadline.bold()).lineLimit(1)
                Spacer()
                if turns.count > 1 {
                    Menu {
                        ForEach(Array(turns.enumerated()), id: \.element.id) { i, t in
                            Button("\(i + 1). " + String(t.question.replacingOccurrences(of: "\n", with: " ").prefix(40))) { target = t.id }
                        }
                    } label: { Label("跳到", systemImage: "list.bullet") }
                        .menuStyle(.borderlessButton).fixedSize().help("跳到对话里的某个问题")
                }
                let longIDs = turns.filter { ($0.answer?.count ?? 0) > ChatMessageView.foldAt }.map(\.id)
                if !longIDs.isEmpty {
                    let allOpen = expanded.isSuperset(of: longIDs)
                    Button { expanded = allOpen ? [] : Set(longIDs) } label: {
                        Label(allOpen ? "收起长回答" : "展开全部", systemImage: allOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                    }.buttonStyle(.borderless)
                }
                Button { target = turns.first?.id } label: { Image(systemName: "arrow.up.to.line") }.buttonStyle(.borderless).help("回到开头")
                Button { target = turns.last?.id } label: { Image(systemName: "arrow.down.to.line") }.buttonStyle(.borderless).help("到最新")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(turns) { t in
                            ChatMessageView(meeting: meeting, item: t, isRoot: t.id == root.id,
                                            expanded: Binding(get: { expanded.contains(t.id) },
                                                              set: { if $0 { expanded.insert(t.id) } else { expanded.remove(t.id) } }))
                                .id(t.id)
                        }
                    }
                    .frame(maxWidth: 900, alignment: .leading).padding(16).frame(maxWidth: .infinity)
                }
                .onChange(of: target) { _, t in if let t { withAnimation { proxy.scrollTo(t, anchor: .top) }; target = nil } }
                .onChange(of: turns.count) { _, _ in if let l = turns.last { withAnimation { proxy.scrollTo(l.id, anchor: .top) } } }
                .onAppear { if let l = turns.last { proxy.scrollTo(l.id, anchor: .top) } }
            }
        }
        .id(root.id)
    }
}

struct ChatMessageView: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let item: QAItem
    let isRoot: Bool
    @Binding var expanded: Bool
    @State private var copied = false
    @State private var questionCopied = false
    @State private var confirmDelete = false
    @AppStorage("chatFontSize") private var chatFontSize = 12.0
    static let foldAt = 900

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Your message: right-aligned, light grey.
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(item.question).font(.system(size: chatFontSize)).textSelection(.enabled).multilineTextAlignment(.leading)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.14)))
                        .overlay(alignment: .bottomLeading) {
                            Button {
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.question, forType: .string)
                                questionCopied = true
                                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); questionCopied = false }
                            } label: { Image(systemName: questionCopied ? "checkmark" : "doc.on.doc").font(.caption2) }
                                .buttonStyle(.borderless).foregroundStyle(questionCopied ? Color.green : Color.secondary)
                                .help("复制这条消息").offset(x: -20)
                        }
                    loaded
                }
            }
            answer
        }
        .confirmationDialog(isRoot ? "删除整个对话？" : "删除这条消息？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { model.deleteQA(meeting, item) }
        } message: { Text(isRoot ? "这个对话的全部消息和附件都会删除。" : "这条消息、它的回答和附件会删除。") }
    }

    private func chipLabel(_ o: QANoteRef) -> String {
        let k = o.kind == .full ? String(localized: "完整版") : String(localized: "精要")
        let v = o.version.map { " v\($0)" } ?? ""
        return o.meetingID == meeting.id ? String(localized: "本会议·\(k)\(v)") : String(localized: "《\(o.title)》\(k)\(v)")
    }

    /// What this message loaded (notes, other meetings, files), as small chips under it.
    private var loaded: some View {
        let chips = item.scope.map { ($0 == .full ? String(localized: "本会议·完整版") : String(localized: "本会议·精要"), "doc.text") }
            + (item.otherNotes ?? []).map { o in
                (chipLabel(o), "doc.on.doc")
            }
            + (item.goal.map { $0 == .chat ? [] : [($0.title, "target")] } ?? [])
            + item.attachments.map { ($0.truncated ? String(localized: "\($0.fileName)（已截取）") : $0.fileName, $0.symbol) }
        return FlowRow(chips.map { "\($0.1)|\($0.0)" }) { c in
            let parts = c.split(separator: "|", maxSplits: 1).map(String.init)
            Label(parts.count > 1 ? parts[1] : c, systemImage: parts[0]).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.secondary.opacity(0.08)))
        }
    }

    @ViewBuilder private var answer: some View {
        if item.isPending {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(alignment: .leading, spacing: 6) {
                    ThinkingPlaceholder(phase: model.qaPhase[item.id] ?? String(localized: "正在回答…"))
                    Text("\(item.model) · 已等待 \(Int(ctx.date.timeIntervalSince(item.askedAt))) 秒").font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                }
            }
        } else if let e = item.error {
            VStack(alignment: .leading, spacing: 6) {
                Text(e).foregroundStyle(.red).textSelection(.enabled).font(.callout)
                HStack {
                    Button { model.retryQA(meeting, item) } label: { Label("重试", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("删除", systemImage: "trash") }
                }.buttonStyle(.borderless).font(.caption)
            }
        } else if let a = item.answer {
            VStack(alignment: .leading, spacing: 6) {
                let long = a.count > Self.foldAt
                MarkdownView(text: a, baseSize: chatFontSize)
                    .frame(maxHeight: long && !expanded ? 220 : nil, alignment: .top)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if long && !expanded {
                            LinearGradient(colors: [Color(nsColor: .textBackgroundColor).opacity(0), Color(nsColor: .textBackgroundColor)],
                                           startPoint: .top, endPoint: .bottom).frame(height: 50).allowsHitTesting(false)
                        }
                    }
                if long {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                        Label(expanded ? "收起" : "展开全文（\(a.count) 字）", systemImage: expanded ? "chevron.up" : "chevron.down")
                    }.buttonStyle(.borderless).font(.caption)
                }
                if let cs = item.noteChanges, !cs.isEmpty { NoteChangeList(meeting: meeting, item: item, changes: cs) }
                if let vs = item.newVersions, !vs.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(vs, id: \.self) { v in
                            Button { model.openNoteVersion(meeting, v.kind, v.version) } label: {
                                Label("查看「\(v.kind.uiKindName)」v\(v.version)", systemImage: "doc.badge.plus")
                            }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    Text("旧版本已保留，可在纪要标签右侧的版本菜单里切换查看，或在「加载 → 本会议 · 历史版本」里加载。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Text(meta).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                    Spacer()
                    Button {
                        RichClipboard.copy(markdown: a); copied = true
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.help("复制这条回答（带格式）")
                    Button { model.retryQA(meeting, item) } label: { Label("重新回答", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }.help(isRoot ? "删除整个对话" : "删除这条")
                }.buttonStyle(.borderless).font(.caption)
            }
        }
    }

    /// 「DeepSeek · deepseek-flash · 用时 12.4 秒 · 11-16 16:40」
    private var meta: String {
        var parts: [String] = []
        let m = item.model == "auto" ? String(localized: "自动（auto）") : item.model
        parts.append([item.vendor, m.isEmpty ? nil : m].compactMap { $0 }.joined(separator: " · "))
        if let e = item.elapsed { parts.append(e < 60 ? String(format: String(localized: "用时 %.1f 秒"), e) : String(localized: "用时 \(Int(e) / 60) 分 \(Int(e) % 60) 秒")) }
        if let d = item.answeredAt { parts.append(MeetingChatPanel.time.string(from: d)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The chat box: loaded content (chips), 「加载」 menu, model picker, text, send.
struct ChatComposer: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let root: QAItem?
    let sent: (UUID) -> Void
    @State private var text = ""
    @State private var kinds: [NoteKind] = []
    @State private var others: [QANoteRef] = []
    @State private var files: [URL] = []
    @State private var chosenModel = ""
    @State private var goal: ChatGoal = .chat
    @State private var dropHover = false
    @State private var rejected: String?
    @State private var loadingModels = false

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !(kinds.isEmpty && others.isEmpty && files.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("目标").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $goal) { ForEach(ChatGoal.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Text(goal.hint).font(.caption).foregroundStyle(goal == .chat ? Color.secondary : Color.purple).lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                loadMenu
                ForEach(kinds, id: \.self) { k in chip(currentLabel(k), "doc.text") { kinds.removeAll { $0 == k } } }
                ForEach(others, id: \.self) { o in
                    chip(refLabel(o), "doc.on.doc") { others.removeAll { $0 == o } }
                }
                ForEach(files, id: \.self) { u in chip(u.lastPathComponent, "paperclip") { files.removeAll { $0 == u } } }
                Spacer(minLength: 0)
            }
            if kinds.isEmpty && others.isEmpty && files.isEmpty {
                Text("还没有加载任何内容：点「加载」选择本会议的纪要、其他会议的纪要或项目文件夹里的文件。").font(.caption).foregroundStyle(.orange)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text).font(.system(size: 14)).scrollContentBackground(.hidden).frame(minHeight: 44, maxHeight: 110)
                if text.isEmpty {
                    Text(root == nil ? "开始新对话…（⌘↩ 发送）" : "继续这个对话…（⌘↩ 发送，会带上本对话之前的内容）")
                        .font(.system(size: 14)).foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 1).allowsHitTesting(false)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropHover ? Color.accentColor : Color(nsColor: .separatorColor),
                                                              style: StrokeStyle(lineWidth: dropHover ? 2 : 1, dash: dropHover ? [5] : [])))
            if let rejected { Text(rejected).font(.caption).foregroundStyle(.orange) }
            HStack(spacing: 10) {
                modelMenu
                Text("文件只发送文字；图片先在本机识别文字。可直接把文件拖进来。").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Button { send() } label: { Label("发送", systemImage: "paperplane.fill") }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(!canSend)
            }
        }
        .padding(12)
        .dropDestination(for: URL.self) { urls, _ in add(urls); return true } isTargeted: { dropHover = $0 }
        .onAppear { reset() }
        .onChange(of: root?.id) { _, _ in reset() }
    }

    /// A new conversation loads this meeting's 完整版 (else 精要); a reply keeps what the conversation started with.
    private func reset() {
        if let r = root {
            kinds = r.scope.filter { FileManager.default.fileExists(atPath: model.noteURL(meeting, $0).path) }
            others = r.otherNotes ?? []
            chosenModel = r.model
        } else {
            let av = model.askableKinds(meeting)
            kinds = av.contains(.full) ? [.full] : Array(av.prefix(1))
            others = []
            chosenModel = ""
        }
        goal = .chat
        files = []; rejected = nil
    }

    private func send() {
        guard canSend else { return }
        let id = model.ask(meeting, question: text, scope: kinds, files: files, parent: root?.id, others: others, model: chosenModel, goal: goal)
        text = ""; files = []; rejected = nil
        sent(root?.id ?? id)
    }

    private func currentLabel(_ k: NoteKind) -> String {
        let base = k == .full ? String(localized: "本会议·完整版") : String(localized: "本会议·精要")
        let n = NoteVersions.current(meeting, k)
        return n > 1 ? String(localized: "\(base) v\(n)（当前）") : base
    }

    private func refLabel(_ o: QANoteRef) -> String {
        let k = o.kind == .full ? String(localized: "完整版") : String(localized: "精要")
        let v = o.version.map { " v\($0)" } ?? ""
        return o.meetingID == meeting.id ? String(localized: "本会议·\(k)\(v)") : String(localized: "《\(o.title)》\(k)\(v)")
    }

    private func chip(_ title: String, _ icon: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(title).lineLimit(1).frame(maxWidth: 180)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).help("移除")
        }
        .font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
    }

    private var loadMenu: some View {
        let av = model.askableKinds(meeting)
        let mates = model.visibleMeetings.filter { $0.id != meeting.id && !model.askableKinds($0).isEmpty }
            .sorted { ($0.projectPath == meeting.projectPath ? 0 : 1, -$0.date.timeIntervalSince1970) < ($1.projectPath == meeting.projectPath ? 0 : 1, -$1.date.timeIntervalSince1970) }
        return Menu {
            Button("本会议 · 会议纪要完整版") { if !kinds.contains(.full) { kinds.append(.full) } }
                .disabled(!av.contains(.full) || kinds.contains(.full))
            Button("本会议 · 会议纪要精要") { if !kinds.contains(.brief) { kinds.append(.brief) } }
                .disabled(!av.contains(.brief) || kinds.contains(.brief))
            let older = av.filter { NoteVersions.current(meeting, $0) > 1 }
            if !older.isEmpty {
                Menu("本会议 · 历史版本") {
                    ForEach(older, id: \.self) { k in
                        ForEach(1..<NoteVersions.current(meeting, k), id: \.self) { n in
                            let ref = QANoteRef(meetingID: meeting.id, title: meeting.title, kind: k, version: n)
                            Button("\(k.uiKindName) v\(n)") { if !others.contains(ref) { others.append(ref) } }.disabled(others.contains(ref))
                        }
                    }
                }
            }
            Divider()
            Menu("其他会议的纪要") {
                ForEach(mates.prefix(40)) { o in
                    Menu("\(o.dateString) \(o.title)") {
                        ForEach(model.askableKinds(o).sorted { $0 == .full && $1 != .full }, id: \.self) { k in
                            let ref = QANoteRef(meetingID: o.id, title: o.title, kind: k)
                            Button(k.uiKindName) { if !others.contains(ref) { others.append(ref) } }.disabled(others.contains(ref))
                        }
                    }
                }
            }.disabled(mates.isEmpty)
            Divider()
            Button("项目文件夹里的文件…") { pick(at: meeting.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) }) }
                .disabled(meeting.projectPath == nil)
            Button("其他文件…") { pick(at: nil) }
        } label: { Label("加载", systemImage: "plus.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .help("选择大模型要阅读的内容，可以加载多份")
    }

    private var modelMenu: some View {
        let def = model.provider.model
        let label = chosenModel.isEmpty || chosenModel == def ? String(localized: "\(model.vendorName) · \(display(def))（默认）") : "\(model.vendorName) · \(display(chosenModel))"
        return Menu {
            Button("使用设置里的模型：\(display(def))") { chosenModel = "" }
            if !model.chatModels.isEmpty {
                Divider()
                ForEach(model.chatModels, id: \.id) { mi in
                    Button { chosenModel = mi.id } label: {
                        if mi.id == (chosenModel.isEmpty ? def : chosenModel) { Label(mi.label, systemImage: "checkmark") } else { Text(mi.label) }
                    }
                }
            }
            Divider()
            Button(loadingModels ? "正在读取模型列表…" : "刷新模型列表") { refreshModels() }.disabled(loadingModels)
        } label: { Label(label, systemImage: "cpu").font(.caption) }
            .menuStyle(.borderlessButton).fixedSize()
            .help("这条消息用哪个模型回答（只影响聊天，不改设置）")
            .onAppear { if model.chatModels.isEmpty { refreshModels() } }
    }

    private func display(_ m: String) -> String { m == "auto" ? String(localized: "自动（auto）") : m }

    private func refreshModels() {
        loadingModels = true
        Task {
            if case .success(let ms) = await model.fetchModels() { model.chatModels = ms }
            loadingModels = false
        }
    }

    private func add(_ urls: [URL]) {
        let ok = urls.filter { AttachmentReader.kind(of: $0) != nil }
        let bad = urls.filter { AttachmentReader.kind(of: $0) == nil }.map(\.lastPathComponent)
        for u in ok where !files.contains(u) { files.append(u) }
        rejected = bad.isEmpty ? nil : String(localized: "不支持这些文件：\(bad.joined(separator: "、"))（支持文本、Markdown、Word、PDF、图片）")
    }

    private func pick(at dir: URL?) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = false
        p.allowedContentTypes = AttachmentReader.supportedExts.compactMap { UTType(filenameExtension: $0) }
        if let dir { p.directoryURL = dir }
        p.prompt = String(localized: "加载")
        if p.runModal() == .OK { add(p.urls) }
    }
}
