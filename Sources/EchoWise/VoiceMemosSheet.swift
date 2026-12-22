import AppKit
import EchoWiseCore
import SwiftUI

/// Pick recordings straight from Apple's 语音备忘录 (Voice Memos) library, with their real titles,
/// and import them into a project. Falls back to a file dialog when macOS has not granted access.
struct VoiceMemosSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var memos: [VoiceMemos.Memo] = []
    @State private var state: LoadState = .loading
    @State private var picked: Set<String> = []
    @State private var query = ""
    @State private var project: URL?
    @AppStorage("autoRunDefault") private var autoRun = true

    enum LoadState: Equatable { case loading, ready, noAccess, notFound }

    private var shown: [VoiceMemos.Memo] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? memos : memos.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.fileName.contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("从语音备忘录导入", systemImage: "waveform.circle.fill").font(.title2.bold())
                Spacer()
                if state == .ready {
                    TextField("搜索标题", text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.help("重新读取语音备忘录")
                }
            }
            content.frame(minHeight: 240, maxHeight: .infinity)
            if state == .ready {
                ProjectPicker(project: $project)
                AutoRunToggle(isOn: $autoRun, afterImport: true)
            }
            HStack {
                Button("从文件中选择…") { chooseFiles() }
                    .help("用文件对话框直接选择语音备忘录的录音文件（不需要额外权限）")
                Spacer()
                Button("取消") { dismiss() }
                Button(picked.isEmpty ? "导入" : "导入 \(picked.count) 条") {
                    guard let p = project else { return }
                    model.importVoiceMemos(memos.filter { picked.contains($0.id) }, project: p, autoRun: autoRun)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty || project == nil || state != .ready)
            }
        }
        .padding(24)
        .frame(width: 680, height: 640)
        .onAppear { load() }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            ProgressView("正在读取语音备忘录…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notFound:
            ContentUnavailableView("这台 Mac 上没有语音备忘录", systemImage: "waveform",
                                   description: Text("先在「语音备忘录」App 里录音，或用「从文件中选择…」导入其他音频。"))
        case .noAccess:
            VStack(alignment: .leading, spacing: 10) {
                Label("macOS 没有允许 EchoWise 读取语音备忘录", systemImage: "lock.shield").font(.headline).foregroundStyle(.orange)
                Text("语音备忘录的录音受系统保护。两种办法任选其一：").fixedSize(horizontal: false, vertical: true)
                step(1, "点下方「从文件中选择…」，在弹出的窗口里选中录音即可导入。不需要任何权限，但看不到录音标题。")
                step(2, "想在这里直接看到带标题的录音列表：打开 系统设置 → 隐私与安全性 → 完全磁盘访问权限，打开 EchoWise 的开关（列表里没有就点 + 添加），然后回来点「重新检测」。")
                HStack {
                    Button("打开完全磁盘访问权限设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                    Button("重新检测") { load() }
                }
                Text("EchoWise 只读取录音、不会修改语音备忘录里的任何内容；导入时会复制一份到 EchoWise 自己的应用数据里。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
        case .ready:
            list
        }
    }

    private func step(_ n: Int, _ s: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.caption.bold()).foregroundStyle(.white).frame(width: 18, height: 18).background(Circle().fill(Color.orange))
            Text(s).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var list: some View {
        let imported = model.importedVoiceMemos
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("共 \(memos.count) 条录音，勾选要导入的（可多选）").foregroundStyle(.secondary)
                Spacer()
                Button(picked.isEmpty ? "全选未导入" : "清除选择") {
                    picked = picked.isEmpty ? Set(shown.filter { $0.isLocal && !imported.contains($0.id) }.map(\.id)) : []
                }.buttonStyle(.borderless)
            }.font(.callout)
            List(shown) { m in
                let done = imported.contains(m.id)
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { picked.contains(m.id) }, set: { on in
                        if on { picked.insert(m.id) } else { picked.remove(m.id) }
                    })).labelsHidden().disabled(!m.isLocal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).lineLimit(1)
                        Text("\(Self.when.string(from: m.date)) · \(formatDuration(m.duration))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !m.isLocal {
                        Label("仅在 iCloud", systemImage: "icloud").font(.caption).foregroundStyle(.secondary)
                            .help("先在「语音备忘录」App 里点开这条录音让它下载到本机，再点刷新")
                    } else if done {
                        Text("已导入").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.green))
                            .help("这条录音之前已经导入过，仍可再导入一次")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { guard m.isLocal else { return }; if picked.contains(m.id) { picked.remove(m.id) } else { picked.insert(m.id) } }
                .opacity(m.isLocal ? 1 : 0.55)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
        }
    }

    static let when: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()

    private func load() {
        state = .loading
        Task.detached(priority: .userInitiated) {
            // Off the main thread: on first access macOS may hold the call while it asks the user.
            let r: Result<[VoiceMemos.Memo], Error> = Result { try VoiceMemos.list() }
            await MainActor.run {
                switch r {
                case .success(let ms): memos = ms; state = .ready
                case .failure(VoiceMemos.AccessError.notFound): state = .notFound
                case .failure: state = .noAccess
                }
            }
        }
    }

    /// Works without any permission: the user's own selection in the open panel grants access.
    private func chooseFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.audio]
        p.directoryURL = VoiceMemos.recordingsDir
        p.prompt = String(localized: "导入")
        p.message = String(localized: "选择语音备忘录的录音（文件名为「日期 时间.m4a」）")
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        let urls = p.urls
        dismiss()
        // Hand over to the normal import sheet (project + auto-run choice).
        DispatchQueue.main.async { NotificationCenter.default.post(name: .importFiles, object: urls) }
    }
}

extension Notification.Name {
    static let importFiles = Notification.Name("EchoWise.importFiles")
    static let importVoiceMemos = Notification.Name("EchoWise.importVoiceMemos")
}
