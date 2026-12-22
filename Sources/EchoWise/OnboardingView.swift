import AppKit
import EchoWiseCore
import SwiftUI
import AVFoundation

/// First-run setup: welcome (the transcription model starts downloading right away), permissions + 自动模式,
/// pick and configure a model service (one page; an enterprise custom service is set up inline), test it. A model service is optional: 「跳过，先只用录音和转录」 finishes
/// without one. Quitting before finishing restarts from step 0 next launch.
struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @State private var step = 0
    @State private var key = ""
    @State private var testing = false
    @State private var testOK = false
    @State private var testMessage = ""
    @State private var diagnosis: ConnectionDiagnosis?
    @State private var micGranted: Bool?
    @State private var askingCalendar = false
    @State private var permRevision = 0
    @State private var showGuide = true
    @State private var warnPermissions = false

    private let titles = [String(localized: "欢迎"), String(localized: "权限与自动模式"), String(localized: "选择大模型"), String(localized: "测试连接")]
    private var preset: ProviderPreset? { model.currentPreset }

    var body: some View {
        VStack(spacing: 0) {
            progress.padding(.top, 28).padding(.bottom, 12)
            Divider()
            ScrollView {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: permissions
                    case 2: choose
                    default: test
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer.padding(16)
        }
        .frame(minWidth: 1000, minHeight: 640)
        // The transcription model (~1.6 GB) starts downloading on the first screen, so it is ready by the end.
        .onAppear { model.startDefaultModelDownload() }
    }

    // MARK: header / footer
    private var progress: some View {
        HStack(spacing: 8) {
            ForEach(titles.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(i <= step ? Color.accentColor : Color(nsColor: .separatorColor)).frame(width: 22, height: 22)
                        if i < step { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                        else { Text("\(i + 1)").font(.caption.bold()).foregroundStyle(i <= step ? .white : .secondary) }
                    }
                    Text(titles[i]).foregroundStyle(i == step ? .primary : .secondary)
                }
                if i < titles.count - 1 { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 32, height: 1) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("EchoWise \(AppModel.appVersion)").font(.caption).foregroundStyle(.secondary)
            // Settings must be reachable before onboarding is finished (e.g. to fix a value the test rejected).
            SettingsLink { Label("设置", systemImage: "gearshape") }.help("打开设置（⌘,）")
            DownloadChip()
            Spacer()
            if step >= 2 && !testOK {
                Button("跳过，先只用录音和转录") { model.completeOnboarding(skipModel: true) }
                    .help("先不配置大模型：录音和本机转录照常可用；纠错和生成纪要等配置好大模型再用（设置 → 模型）。")
            }
            if step > 0 { Button("上一步") { step -= 1; testOK = false; testMessage = ""; diagnosis = nil } }
            switch step {
            case 0: Button("开始设置") { step = 1 }.keyboardShortcut(.defaultAction)
            case 1: Button("下一步") {
                        if missingPermissions.isEmpty { key = model.apiKey; step = 2 } else { warnPermissions = true }
                    }.keyboardShortcut(.defaultAction)
            case 2: Button("下一步：测试连接") { model.apiKey = key; step = 3; Task { await runTest() } }
                    .keyboardShortcut(.defaultAction).disabled(!configComplete)
            default:
                if testOK { Button("进入 EchoWise") { model.completeOnboarding() }.keyboardShortcut(.defaultAction) }
                else { Button("重新测试") { Task { await runTest() } }.disabled(testing) }
            }
        }
        .alert("还有权限没有允许", isPresented: $warnPermissions) {
            Button("返回允许权限", role: .cancel) {}
            Button("仍然继续") { key = model.apiKey; step = 2 }
        } message: {
            Text("还没有允许：\(missingPermissions.joined(separator: "、"))。\n\n没有麦克风权限就无法录音；没有日历权限，自动模式不能在 Teams 会议开始时自动录音。建议先点页面上的「允许」按钮。")
        }
    }

    /// Permissions still missing on step 2 (麦克风 always; 日历 only when 自动模式 is on).
    private var missingPermissions: [String] {
        let _ = permRevision
        var out: [String] = []
        if !(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized || micGranted == true) { out.append(String(localized: "麦克风")) }
        if model.onboardingAutoMode && !CalendarReader.authorized { out.append(String(localized: "日历")) }
        return out
    }

    // MARK: steps
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("欢迎使用 EchoWise").font(.largeTitle.bold())
                Spacer()
                LanguagePicker()
            }
            Text(Brand.slogan).font(.title3).foregroundStyle(.secondary)
            Text("录音 → 本机离线转录 → 纠错词库 → 会议纪要").font(.callout).foregroundStyle(.secondary)
            HStack {
                MeetingLanguagePicker().fixedSize()
                Text("以后可在 设置 → 转录 修改").font(.caption).foregroundStyle(.secondary)
            }
            privacyHighlight
            VStack(alignment: .leading, spacing: 10) {
                feature("waveform", "转录在这台 Mac 上完成", "录音和转写文字不会离开本机。")
                feature("calendar.badge.clock", "自动模式", "读取这台 Mac 自带的「日历」App 里的会议（Outlook / Exchange 会议会同步到这里），进入 Teams 会议时自动录音，会后自动转录、整理纪要。")
                feature("character.book.closed", "纠错词库越用越准", "你确认过的词会被记住，下次不再询问。")
                feature("doc.richtext", "纪要由你选择的大模型整理", "只发送转录后的文字，不发送音频；用哪个服务由你决定。")
            }
            if !model.hasTranscriptionModel {
                Label("转录模型（约 1.6 GB）已开始在后台下载，你可以继续设置，不用等它。", systemImage: "arrow.down.circle")
                    .font(.callout).foregroundStyle(.blue)
            }
            Text("设置只需一两分钟。大模型可以稍后再配置；中途退出的话，下次打开会重新开始设置。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// 企业隐私数据保护: the point of EchoWise for company meetings.
    private var privacyHighlight: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield.fill").font(.largeTitle).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(RoundedRectangle(cornerRadius: 12).fill(Color.green.gradient))
            VStack(alignment: .leading, spacing: 4) {
                Text("企业隐私数据保护").font(.title3.bold())
                Text("录音和转录全程在本机离线完成，原始音频永远不出这台 Mac。")
                Text("企业用户可以在「选择大模型」一步添加自定义服务，填写企业认证过的大模型服务地址（企业网关 / 私有部署），会议内容只会发送到这个地址，不会发送到未经企业认证的外部服务商。")
                Text("也可以选用本机 Ollama，让会议内容完全不出本机。").foregroundStyle(.secondary)
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.green.opacity(0.45), lineWidth: 1.5))
    }

    private func feature(_ icon: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(detail).foregroundStyle(.secondary) }
        }
    }

    // 麦克风 / 日历 / 电脑声音 / 自动模式 in one place, so nothing pops up unexpectedly in the first meeting.
    private var permissions: some View {
        let _ = permRevision
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        return VStack(alignment: .leading, spacing: 14) {
            Text("权限与自动模式").font(.title.bold())
            Text("EchoWise 需要下面几项权限。现在一次设置好，第一场会议就不会被系统弹框打断。").foregroundStyle(.secondary)
            if !missingPermissions.isEmpty {
                Label("请先点下面的按钮允许：\(missingPermissions.joined(separator: "、"))", systemImage: "hand.point.down.fill")
                    .font(.headline).foregroundStyle(.orange)
            }

            permRow(icon: "mic.fill", title: "麦克风（必需）", detail: "录下你这边的声音。没有这个权限就无法录音。",
                    ok: micStatus == .authorized || micGranted == true,
                    denied: micStatus == .denied || micStatus == .restricted || micGranted == false) {
                Button { Task { micGranted = await Recorder.requestPermission(); permRevision += 1 } } label: {
                    Label("允许使用麦克风", systemImage: "mic.fill").font(.headline).padding(.horizontal, 6).padding(.vertical, 2)
                }.buttonStyle(.borderedProminent).controlSize(.large)
            } fix: {
                Button("打开系统设置 → 麦克风") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }

            if SystemAudioCapture.isSupported {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $model.captureSystemAudio) {
                        Label("同时录制电脑播放的声音（Teams 会议里其他人的声音）", systemImage: "speaker.wave.2").font(.headline)
                    }
                    Text("第一次录音时系统会询问一次「录制系统音频」，选「允许」即可。不开的话只录得到你自己。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $model.onboardingAutoMode) {
                    Label("打开自动模式（推荐）", systemImage: "calendar.badge.clock").font(.headline)
                }
                Text("需要允许 EchoWise 读取 Mac 的「日历」（系统隐私权限，不是 Outlook 账户权限，也不需要登录 Outlook）。EchoWise 从 Mac 日历里找到同步过来的 Outlook / Teams 会议：进入 Teams 会议并打开音频时自动录音，离开会议自动结束，然后自动转录、纠错、生成纪要。随时可在 设置 →「录音与自动模式」关闭。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.onboardingAutoMode {
                    if CalendarReader.authorized && model.calendar.hasWorkCalendar() == true {
                        Label("已允许读取 Mac 日历，并且日历里已有公司（Exchange）会议", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        CalendarGuide()
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(model.onboardingAutoMode && !CalendarReader.authorized
                                                                 ? Color.orange.opacity(0.10) : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.onboardingAutoMode && !CalendarReader.authorized
                                                               ? Color.orange.opacity(0.6) : .clear, lineWidth: 2))
            Text("这些权限都可以之后在 系统设置 → 隐私与安全性 中修改。").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { permRevision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permRevision += 1 }
    }

    private func permRow<A: View, F: View>(icon: String, title: LocalizedStringKey, detail: LocalizedStringKey, ok: Bool, denied: Bool,
                                           @ViewBuilder ask: () -> A, @ViewBuilder fix: () -> F) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if ok { Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else if denied { Text("未允许").foregroundStyle(.orange); fix() }
            else { ask() }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(ok ? Color.green.opacity(0.08) : Color.orange.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ok ? Color.green.opacity(0.4) : Color.orange.opacity(0.6), lineWidth: 2))
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择大模型服务").font(.title.bold())
            Text("用于纠错词检测和生成会议纪要。之后可在 设置 → 模型 中更换或添加多个；暂时没有的话，可以点下方「跳过，先只用录音和转录」。").foregroundStyle(.secondary)
            ForEach(ProviderPreset.builtins) { p in presetCard(p) }
            enterpriseButton
            if preset != nil { configure.padding(.top, 8) }
        }
        .onAppear { if key.isEmpty { key = model.apiKey } }   // pick up a key entered in Settings meanwhile
    }

    /// 企业用户，添加自定义服务: highlighted; the form opens right below (no separate step).
    private var enterpriseButton: some View {
        let selected = preset?.isCustom == true
        return Button {
            if !selected { model.addCustomProvider(); key = model.apiKey }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "building.2.crop.circle.fill").font(.title).foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 3) {
                    Text("企业用户，添加自定义服务（OpenAI 兼容）").font(.headline)
                    Text("填写企业认证过的大模型服务地址（企业网关、私有部署、Azure OpenAI 等），会议内容只发送到这个地址。也支持通义千问、Kimi、智谱、OpenRouter、LM Studio 等。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle.fill").font(.title2).foregroundStyle(.purple)
            }
            .padding(14)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.purple.opacity(selected ? 1 : 0.55), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func presetCard(_ p: ProviderPreset) -> some View {
        let selected = model.provider.presetID == p.id
        return Button {
            model.switchProvider(to: p.id)
            key = model.apiKey
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(p.name).font(.headline)
                        Text(p.badge).font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(p.isCustom ? Color.purple : (p.isLocal ? Color.green : Color.blue)))
                    }
                    Text(p.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(12)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private var configComplete: Bool {
        guard let p = preset else { return false }
        let urlOK = URL(string: model.provider.baseURL)?.scheme != nil
        let keyOK = !p.needsKey || p.isCustom || !key.trimmingCharacters(in: .whitespaces).isEmpty
        return urlOK && !model.provider.model.isEmpty && keyOK
    }

    private var configure: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("配置「\(preset?.name ?? "")」").font(.title2.bold())
            if let p = preset {
                DisclosureGroup("分步说明", isExpanded: $showGuide) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(guide(for: p).enumerated()), id: \.offset) { i, g in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).frame(width: 20, height: 20)
                                    .background(Circle().fill(Color.accentColor))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(g.text).fixedSize(horizontal: false, vertical: true)
                                    if let cmd = g.command { CommandBox(command: cmd) }
                                    if let link = g.link { Link(link.title, destination: link.url) }
                                }
                            }
                        }
                    }.padding(.top, 6)
                }
                Form {
                    if p.isCustom { CustomProviderNameField(id: p.id) }
                    TextField("服务地址（Base URL）", text: $model.provider.baseURL)
                    if p.needsKey { SecureField(p.isCustom ? "API Key（不需要时留空）" : "API Key", text: $key) }
                    ModelNameField(saveKey: { model.apiKey = key })
                }
                .formStyle(.grouped)
                Text("Key 只保存在本机钥匙串中。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var test: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("测试连接").font(.title.bold())
            HStack(spacing: 10) {
                if testing { ProgressView().controlSize(.small); Text("正在连接「\(preset?.name ?? "")」…（最长等待 45 秒）") }
                else if testOK { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title); Text("连接成功，可以开始使用了。").font(.title3) }
                else if let d = diagnosis { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).font(.title); Text(d.title).font(.title3.bold()) }
                else if !testMessage.isEmpty { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).font(.title); Text(testMessage).font(.title3) }
            }
            if testOK { Text(testMessage).foregroundStyle(.secondary) }
            if let d = diagnosis, !testing {
                DiagnosisView(diagnosis: d) { step = 2; diagnosis = nil; testMessage = "" } retry: { Task { await runTest() } }
                Text("一时解决不了？可以先点「跳过，先只用录音和转录」，之后在 设置 → 模型 里再配置。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("转录（本机）").font(.headline)
            let t = model.transcriber
            if !t.isInstalled {
                Label("转录引擎缺失，请重新安装 EchoWise", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if model.hasTranscriptionModel {
                Label("转录模型已就绪：\(t.pickModel()?.0.rawValue ?? "")", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else if let s = model.downloads[.turbo] ?? model.downloads.values.first {
                HStack {
                    Text(s.phase == "校验中" ? "正在校验转录模型…" : "转录模型下载中 \(Int(s.fraction * 100))%")
                    ProgressView(value: s.phase == "校验中" ? nil : s.fraction).frame(width: 240)
                }
                Text("进入主界面后会在后台继续下载，不影响完成设置。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text((model.downloadMessage.map { "\($0) " } ?? "") + String(localized: "转录模型还没有下载。")).foregroundStyle(.secondary)
                Button("重新下载转录模型") { model.startDefaultModelDownload() }
            }
        }
    }

    private func runTest() async {
        testing = true; testOK = false; testMessage = ""; diagnosis = nil
        let r = await model.runConnectionTest()
        testing = false
        testOK = r.ok
        testMessage = r.message
        diagnosis = r.diagnosis
    }

    // MARK: per-provider instructions
    struct GuideStep { var text: String; var command: String? = nil; var link: (title: String, url: URL)? = nil }

    private func guide(for p: ProviderPreset) -> [GuideStep] {
        switch p.id {
        case "ollama":
            return [
                GuideStep(text: String(localized: "安装并打开 Ollama。"), link: (String(localized: "下载 Ollama"), URL(string: "https://ollama.com/download")!)),
                GuideStep(text: String(localized: "在终端拉取模型（中文建议 qwen2.5 系列，内存 16GB 选 7b）："), command: "ollama pull qwen2.5:7b"),
                GuideStep(text: String(localized: "下方模型名要与拉取的模型一致。Ollama 不需要 Key。")),
            ]
        case "deepseek":
            return [
                GuideStep(text: String(localized: "登录 DeepSeek 开放平台，在「API keys」页面创建一个 Key。"),
                          link: (String(localized: "打开 DeepSeek 开放平台"), URL(string: "https://platform.deepseek.com/api_keys")!)),
                GuideStep(text: String(localized: "把 Key 粘贴到下方，然后点「获取可用模型」从你的账号可用的模型里选一个（默认 deepseek-flash：速度快、价格低；deepseek-v4-pro 质量更高但更慢）。")),
                GuideStep(text: String(localized: "注意：会议文字会发送到 DeepSeek 的云端服务处理。")),
            ]
        case "openai":
            return [
                GuideStep(text: String(localized: "登录 OpenAI 平台创建 API Key。"), link: (String(localized: "打开 OpenAI API Keys"), URL(string: "https://platform.openai.com/api-keys")!)),
                GuideStep(text: String(localized: "把 Key 粘贴到下方，按需修改模型名。")),
                GuideStep(text: String(localized: "注意：会议文字会发送到 OpenAI 的云端服务处理。")),
            ]
        default:
            return [
                GuideStep(text: String(localized: "给这个服务起个名字（会写在纪要开头的来源行里），例如「公司网关」「通义千问」。")),
                GuideStep(text: String(localized: "填写任意兼容 OpenAI Chat Completions 接口的服务地址，填到 /v1 为止，例如 https://example.com/v1。")),
                GuideStep(text: String(localized: "填写 Key（本机服务不需要时留空），再点「获取可用模型」选一个，或手动填写模型名。")),
                GuideStep(text: String(localized: "本机的命令行 AI 工具如果自带或另装了 OpenAI 兼容的本机服务，也可以在这里接入。")),
            ]
        }
    }
}

/// Name of a custom service, editable in place (also renames it in the picker and on new notes).
struct CustomProviderNameField: View {
    @EnvironmentObject var model: AppModel
    let id: String
    var body: some View {
        TextField("服务名称", text: Binding(
            get: { model.customProviders.first { $0.id == id }?.name ?? "" },
            set: { model.renameCustomProvider(id, to: $0) }))
    }
}

/// Model name field with "获取可用模型": lists what this key can actually use, so nobody has to guess names.
struct ModelNameField: View {
    @EnvironmentObject var model: AppModel
    /// Called before fetching so a Key typed but not yet saved is used.
    var saveKey: () -> Void = {}
    @State private var fetching = false
    @State private var models: [ModelInfo] = []
    @State private var problem: ConnectionDiagnosis?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                do {
                    TextField("模型名", text: $model.provider.model)
                    if !models.isEmpty {
                        Menu("选择") {
                            // Gateway ids look like "bedrock:global.anthropic.claude-opus-5-5": group by the part before ":".
                            let groups = Dictionary(grouping: models) { m in m.id.contains(":") ? String(m.id.split(separator: ":")[0]) : "" }
                            if groups.count > 1 {
                                ForEach(groups.keys.sorted(), id: \.self) { g in
                                    Menu(g.isEmpty ? String(localized: "其他") : g) { ForEach(groups[g] ?? [], id: \.id) { m in Button(m.label) { model.provider.model = m.id } } }
                                }
                            } else {
                                ForEach(models, id: \.id) { m in Button(m.label) { model.provider.model = m.id } }
                            }
                        }
                            .fixedSize()
                    }
                }
                Button { refresh() } label: {
                    fetching ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("获取可用模型"))
                }
                .disabled(fetching)
            }
            if !models.isEmpty {
                Text(models.count > 12 ? "这个账号可用 \(models.count) 个模型，点「选择」挑一个" : "这个账号可用：\(models.map(\.id).joined(separator: "、"))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let p = problem {
                Text("获取模型列表失败：\(p.title)。\(p.suggestions.first ?? "")").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: model.provider.presetID) { _, _ in models = [] }
    }

    private func refresh() {
        saveKey(); fetching = true; problem = nil
        Task {
            switch await model.fetchModels() {
            case .success(let list):
                models = list
                let ids = list.map(\.id)
                if !ids.contains(model.provider.model), let first = ids.first { model.provider.model = first }
            case .failure(let d): problem = d
            }
            fetching = false
        }
    }
}
/// "What went wrong + what to do" for a failed model-connection test.
struct DiagnosisView: View {
    let diagnosis: ConnectionDiagnosis
    var edit: (() -> Void)?
    var retry: (() -> Void)?
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("可以这样处理：").font(.headline)
            ForEach(Array(diagnosis.suggestions.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).frame(width: 18, height: 18)
                        .background(Circle().fill(Color.orange))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if i == 0, let cmd = diagnosis.command { CommandBox(command: cmd) }
                    }
                }
            }
            DisclosureGroup("错误详情", isExpanded: $showDetail) {
                Text(diagnosis.detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout)
            HStack {
                if let edit { Button("返回修改配置", action: edit) }
                SettingsLink { Text("打开设置") }
                if let retry { Button("重新测试", action: retry).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.35)))
    }
}

/// A copyable shell command.
struct CommandBox: View {
    let command: String
    @State private var copied = false
    var body: some View {
        HStack {
            Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            Spacer()
            Button(copied ? "已复制" : "复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
    }
}

/// Shown in the main window until a transcription model is installed.
struct ModelMissingBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let m = WhisperModel.turbo
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle").foregroundStyle(.blue).font(.title3)
            if let s = model.downloads[m] {
                Text(s.phase == "校验中" ? "正在校验转录模型…" : "正在下载转录模型 \(Int(s.fraction * 100))%").font(.callout)
                ProgressView(value: s.phase == "校验中" ? nil : s.fraction).frame(width: 200)
                Spacer()
                Button("取消") { model.cancelDownload(m) }
            } else {
                Text((model.downloadMessage.map { "\($0) " } ?? "") + String(localized: "还没有转录模型，录音可以照常进行，但需要下载模型（约 1.6 GB，只需一次）才能转录。"))
                    .font(.callout).lineLimit(2)
                Spacer()
                Button("下载 \(m.displayName)") { model.downloadModel(m) }
                SettingsLink { Text("更多选项") }
            }
        }
        .padding(12)
        .background(Color.blue.opacity(0.10))
    }
}

/// Onboarding was finished with 「跳过」: recording and transcription work, 纠错 / 纪要 need a model service.
struct LLMMissingBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu").foregroundStyle(.purple).font(.title3)
            Text("还没有配置大模型：录音和转录可以照常使用，「纠错」和「生成纪要」需要先配置一个大模型服务（例如 DeepSeek，只需一个 API Key；想完全离线可以用 Ollama）。")
                .font(.callout).lineLimit(2)
            Spacer()
            SettingsLink { Text("配置大模型") }
        }
        .padding(12)
        .background(Color.purple.opacity(0.10))
    }
}

/// First run: a 10-second test recording walks the whole flow once (录音 → 转录 → 纠错 → 纪要).
struct FirstRecordingTip: View {
    @EnvironmentObject var model: AppModel
    @State private var countdown: Int?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(.green).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(countdown.map { String(localized: "正在试录，请随便说几句话…… \($0) 秒") } ?? String(localized: "设置完成！先来一次 10 秒试录，走一遍完整流程")).font(.callout.weight(.medium))
                Text(model.autoMode
                     ? "录音 → 本机转录 → \(model.llmConfigured ? String(localized: "纠错 → 生成纪要") : String(localized: "（配置大模型后可纠错、生成纪要）"))。之后自动模式会在下一场 Teams 会议自动录音，不用手动点。"
                     : "录音 → 本机转录 → \(model.llmConfigured ? String(localized: "纠错 → 生成纪要") : String(localized: "（配置大模型后可纠错、生成纪要）"))。自动模式没有打开，可在 设置 →「录音与自动模式」开启。")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if countdown == nil {
                Button("开始 10 秒试录") { start() }.disabled(model.isRecordingActive)
                Button { model.firstRunTip = false } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("不用了")
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.10))
    }

    private func start() {
        Task {
            await model.startRecording(title: String(localized: "试录"), project: nil, autoRun: true)
            guard model.isRecordingActive else { return }
            for s in stride(from: 10, to: 0, by: -1) {
                countdown = s
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard model.isRecordingActive else { break }
            }
            if model.isRecordingActive { model.stopRecording() }
            countdown = nil
            model.firstRunTip = false
        }
    }
}

/// Small footer progress for the background transcription-model download during onboarding.
struct DownloadChip: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let s = model.downloads[.turbo] ?? model.downloads.values.first {
            HStack(spacing: 6) {
                ProgressView(value: s.phase == "校验中" ? nil : s.fraction).frame(width: 80)
                Text(s.phase == "校验中" ? "转录模型校验中" : "转录模型 \(Int(s.fraction * 100))%").font(.caption).foregroundStyle(.secondary)
            }
            .help("转录模型在后台下载，不用等它完成")
        } else if model.hasTranscriptionModel {
            Label("转录模型已就绪", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        }
    }
}

/// Shown on top of the main window when the launch-time connectivity check fails.
/// Banner text uses lineLimit, NOT fixedSize(vertical:): inside the detail column a fixed-size multi-line Text made
/// the NavigationSplitView grow taller than the window (1904 pt in an 860 pt window), so the sidebar and detail
/// slid up under the toolbar as soon as this banner appeared (~5-45 s after launch, when the check fails).
struct ConnectivityBanner: View {
    @EnvironmentObject var model: AppModel
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.callout.weight(.medium)).textSelection(.enabled).lineLimit(3)
                if let d = model.connectivityDiagnosis {
                    if let first = d.suggestions.first {
                        Text(first).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                    }
                    if let cmd = d.command { CommandBox(command: cmd).frame(maxWidth: 720) }
                }
            }
            Spacer()
            if model.checkingConnectivity { ProgressView().controlSize(.small) }
            Button("重试") { Task { await model.startupCheck() } }.disabled(model.checkingConnectivity)
            SettingsLink { Text("打开设置") }
            Button { model.connectivityIssue = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("关闭提示")
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}
