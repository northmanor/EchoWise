import AppKit
import AVFoundation
import EchoWiseCore
import SwiftUI

/// Provider settings persisted in UserDefaults; the key itself lives in the Keychain.
struct ProviderSettings: Codable, Equatable {
    var presetID = ""
    var baseURL = ""
    var model = ""
}

/// Run file I/O and text crunching away from the main thread. The project folder usually lives in
/// OneDrive / iCloud, where a single write can block for seconds while the sync client coordinates it;
/// on the main thread that froze the whole app (spinning cursor) during long meetings.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) { try work() }.value
}

@MainActor
final class AppModel: ObservableObject {
    @Published var meetings: [Meeting] = []
    @Published var selection: Meeting.ID?
    @Published var glossary = Glossary()
    @Published var provider = ProviderSettings() { didSet { saveSettings() } }
    @Published var busy: [String: String] = [:]          // meeting id -> what is running
    @Published var progress: [String: Double] = [:]
    @Published var errorMessage: String?
    @Published var pendingSuspects: (meetingID: String, items: [Suspect])?
    @Published var consentRequest: ConsentRequest?
    /// The 转录语言 confirmation on screen (TranscriptLanguageSheet), and the meetings waiting for theirs.
    @Published var languageAsk: LanguageAsk?
    var languageQueue: [LanguageAsk] = []
    var languageDetectTask: Task<Void, Never>?
    /// Automatic chains: starts the transcription by itself when nobody answers the 转录语言 sheet.
    var languageAutoTask: Task<Void, Never>?
    /// Q&A over the notes, loaded lazily per meeting (meeting id -> pairs, oldest first).
    @Published var qa: [String: [QAItem]] = [:]
    /// Live phase of a pair being answered: 「正在读取附件…」/「正在回答…」.
    @Published var qaPhase: [UUID: String] = [:]
    /// Named OpenAI-compatible services the user added (设置 → 模型 →「添加自定义服务」).
    @Published var customProviders: [CustomProvider] = AppModel.loadCustomProviders() {
        didSet { if let d = try? JSONEncoder().encode(customProviders) { UserDefaults.standard.set(d, forKey: "customProviders") } }
    }
    static func loadCustomProviders() -> [CustomProvider] {
        UserDefaults.standard.data(forKey: "customProviders").flatMap { try? JSONDecoder().decode([CustomProvider].self, from: $0) } ?? []
    }
    /// Built-in services followed by the user's own.
    var allPresets: [ProviderPreset] { ProviderPreset.builtins + customProviders.map(\.preset) }
    var currentPreset: ProviderPreset? { allPresets.first { $0.id == provider.presetID } }
    var isCustom: Bool { CustomProvider.isCustomID(provider.presetID) }
    /// Translations being made ("meeting|kind|lang" -> start time) and their last errors.
    @Published var translating: [String: Date] = [:]
    @Published var translationErrors: [String: String] = [:]

    let store = MeetingStore()
    let transcriber = WhisperCLITranscriber()
    /// 会议主要语言 (设置 → 转录, onboarding): whisper's `-l` and the language of the prompts sent to the model.
    @Published var meetingLanguage = MeetingLanguage.current {
        didSet { MeetingLanguage.current = meetingLanguage; transcriber.language = meetingLanguage.whisperCode }
    }
    private var consented: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "consentedHosts") ?? []) }

    struct ConsentRequest: Identifiable { let id = UUID(); let host: String; let name: String; let continuation: CheckedContinuation<Bool, Never> }

    init() {
        Self.migrateLegacyDefaults()
        transcriber.language = meetingLanguage.whisperCode
        if let d = UserDefaults.standard.data(forKey: "provider"), let p = try? JSONDecoder().decode(ProviderSettings.self, from: d) { provider = p }
        UserDefaults.standard.removeObject(forKey: "accountTypes")   // 账号类型 was dropped in 0.01
        migrateLegacyProviders()
        if !onboardingDone { resetOnboarding() }   // unfinished onboarding always restarts from step 0
        reload()
        recoverInterruptedRecordings()
        if let why = Updater.takeFailure() {
            updatePrompt = .info(String(localized: "自动更新没有完成"), String(localized: "\(why)\n\n已为你打开新版本的安装包：把 EchoWise 拖到「应用程序」，选「替换」即可。详细记录在 ~/Library/Logs/EchoWise/update.log。"))
        }
        else if onboardingDone { autoCheckForUpdateIfDue() }   // quiet daily check against GitHub Releases
        // Disk use for the toolbar: now, then once a minute (recordings grow, steps write files).
        Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshStorage()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        // Quitting mid-recording: finalize the file so nothing captured so far is lost.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording(runPipeline: false); self?.stopAllProcesses() }
        }
    }

    /// A recording left in 录音中/录音暂停 means the app quit mid-recording. Keep what was captured.
    private func recoverInterruptedRecordings() {
        for var m in meetings where m.status == .recording || m.status == .paused {
            if let n = m.parts, n > 1 {   // quit while recording part n: join what was captured onto the earlier parts
                try? m.appendPart(n)
                m.status = .recorded; m.duration = AudioConverter.duration(of: m.audioURL)
                m.error = String(localized: "上次录音被意外中断，已保留中断前录下的 \(n) 段。")
                update(m); continue
            }
            let d = AudioConverter.duration(of: m.audioURL)
            if d > 0 { m.status = .recorded; m.duration = d; m.error = String(localized: "上次录音被意外中断，已保留中断前的 \(formatDuration(d))。") }
            else { m.status = .failed; m.error = String(localized: "上次录音被意外中断，录音文件无法读取。") }
            update(m)
        }
    }

    // MARK: - recording (one at a time; the meeting is visible in the list while recording)
    let recorder = Recorder()
    let systemCapture = SystemAudioCapture()
    @Published var recordingID: String?
    /// Record the computer's sound (the other side of a Teams call) together with the microphone.
    @Published var captureSystemAudio = UserDefaults.standard.object(forKey: "captureSystemAudio") as? Bool ?? true {
        didSet { UserDefaults.standard.set(captureSystemAudio, forKey: "captureSystemAudio") }
    }

    // 自动模式 (see AutoRecordModel.swift)
    @Published var autoMode = UserDefaults.standard.bool(forKey: "autoMode") {
        didSet { UserDefaults.standard.set(autoMode, forKey: "autoMode"); restartAutoLoop() }
    }
    @Published var autoNotify = UserDefaults.standard.bool(forKey: "autoNotify") {
        didSet { UserDefaults.standard.set(autoNotify, forKey: "autoNotify") }
    }
    /// 第 2 步「纠错」在自动执行时：true = 自动采纳把握高的建议、不弹框；false = 弹框逐条确认。新用户默认自动。
    @Published var autoCorrect = UserDefaults.standard.object(forKey: "autoCorrect") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCorrect, forKey: "autoCorrect") }
    }
    /// 第 3 步「生成纪要」在自动执行时：true = 纠错完成后自动生成；false = 停在纠错，纪要手动生成。新用户默认自动。
    @Published var autoNotes = UserDefaults.standard.object(forKey: "autoNotes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoNotes, forKey: "autoNotes") }
    }
    /// 自动纠错后，把握低的词留给你复核（不阻塞后续步骤）。默认开。
    @Published var reviewAfterAuto = UserDefaults.standard.object(forKey: "reviewAfterAuto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(reviewAfterAuto, forKey: "reviewAfterAuto") }
    }
    /// 手动编辑纪要时，识别出的错字改正（如「阿斯特拉」→「Astra」）列入纠错词库「待加入」。默认开。
    @Published var learnFromEdits = UserDefaults.standard.object(forKey: "learnFromEdits") as? Bool ?? true {
        didSet { UserDefaults.standard.set(learnFromEdits, forKey: "learnFromEdits") }
    }
    /// The 复核纠错 sheet that is open (after 自动纠错).
    @Published var pendingReview: (meetingID: String, queue: ReviewQueue)?
    /// 「版本历史」入口（菜单、设置页签）。默认隐藏；内容和打包检查都保留，需要时
    /// `defaults write app.echowise.EchoWise showVersionHistory -bool true` 或把默认值改为 true 即可恢复。
    static var showVersionHistory: Bool { UserDefaults.standard.bool(forKey: "showVersionHistory") }
    struct AutoSession {
        let meetingID: String; let event: CalendarMeeting; let startedAt: Date
        var micOffSince: Date?; var windowGoneSince: Date?; var autoPaused = false
    }
    /// An automatic recording stopped because you left the Teams meeting. Rejoining the same meeting before it
    /// ends records another part into the same meeting; the follow-up steps run once the meeting is over.
    struct AutoPending { let meetingID: String; let event: CalendarMeeting; let leftAt: Date }
    var autoPending: AutoPending?
    /// Calendar meeting id -> consecutive checks the join signal held (a recording starts at AutoRecordRules.joinChecks).
    var joinStreak: [String: Int] = [:]
    /// Meetings whose recording you (or a max-length stop) ended while still in them: event id -> you have left since.
    /// Once you leave and rejoin, the meeting is recorded again (a new recording).
    var rejoinWatch: [String: Bool] = [:]
    /// Faster checks while a meeting you could join is on (set by autoTick, read by the loop).
    var autoFast = false
    var calendarCache: (at: Date, events: [CalendarMeeting], days: HolidayDays)?
    /// Meetings in the next 14 days (refreshed with the calendar cache), for 「下一场会议」 in the toolbar.
    var autoUpcoming: [CalendarMeeting] = []
    /// The next meeting 自动模式 would record (starting later than now), nil = none found.
    @Published var autoNext: CalendarMeeting?
    /// The numbers and the follow-up of 自动模式, editable in 设置 → 录音与自动模式.
    @Published var autoConfig: AutoRecordConfig = {
        guard let d = UserDefaults.standard.data(forKey: "autoConfig") else { return AutoRecordConfig() }
        return (try? JSONDecoder().decode(AutoRecordConfig.self, from: d)) ?? AutoRecordConfig()
    }() {
        didSet {
            if let d = try? JSONEncoder().encode(autoConfig) { UserDefaults.standard.set(d, forKey: "autoConfig") }
            if oldValue.interval != autoConfig.interval { restartAutoLoop() }
        }
    }
    @Published var autoSession: AutoSession?
    struct AutoStatus {
        var checked: Date?; var teamsMic = false; var locked = false; var today: [CalendarMeeting] = []
        /// meeting id -> why 白名单 / 黑名单 keeps it from being recorded automatically
        var blocked: [String: String] = [:]
        var dayNote: String?
        /// The calendar meeting you are in with audio right now (join signal), if any.
        var joinedTitle: String?
    }
    @Published var autoStatus = AutoStatus()
    var autoLoop: Task<Void, Never>?
    let calendar = CalendarReader()
    var autoHandled: [String] = UserDefaults.standard.stringArray(forKey: "autoHandled") ?? []
    struct BatchState { var action: String; var total: Int; var index = 0; var current = ""; var skipped = 0 }
    @Published var batch: BatchState?
    @Published var updatePrompt: UpdatePrompt?
    /// 0...1 while a new version downloads from GitHub; nil otherwise.
    @Published var updateProgress: Double?
    var batchTask: Task<Void, Never>?

    var isRecordingActive: Bool { recordingID != nil }

    /// Meeting id -> bytes of its recording and of its text files (toolbar total, 设置 → 清除历史).
    @Published var usage: [String: MeetingUsage] = [:]
    var storageTask: Task<Void, Never>?
    /// 清除历史 was opened this session: storage totals include the project folders too.
    var storageIncludesProjects = false

    /// Part being recorded for `recordingID` (2… = you rejoined a Teams meeting; appended to the same meeting).
    var recordingPart = 1
    /// Length of the parts of the recording meeting that are already finished.
    var partBase: TimeInterval = 0
    /// Recorded time of the live meeting, all parts together.
    var recordedSoFar: TimeInterval { partBase + recorder.currentTime }
    /// Meetings whose new part is being joined onto their recording.
    @Published var joiningParts: Set<String> = []

    /// Record another part of an existing meeting (自动模式: you rejoined the same Teams meeting).
    /// The part is recorded next to the meeting's audio and joined onto it when it ends, so the list keeps one meeting.
    func startPart(of id: String) async {
        guard recordingID == nil, var m = meetings.first(where: { $0.id == id }) else { return }
        guard await Recorder.requestPermission() else { return }
        let n = (m.parts ?? 1) + 1
        do {
            try recorder.start(to: m.partMicURL(n))
            if captureSystemAudio && SystemAudioCapture.isSupported { try? systemCapture.start(to: m.partSystemURL(n)) }
            m.parts = n
            m.status = .recording
            m.error = rejoinNote(n)
            if m.stepTimes?.isEmpty == false {   // transcribed in between: the old results miss the new part
                m.error! += String(localized: "之前的转录 / 纪要不包含这一段，请在合并后重新转录。")
            }
            partBase = m.duration
            recordingPart = n
            recordingID = id
            update(m)
        } catch {
            recorder.stop(); systemCapture.stop()
            edit(id) { $0.error = String(localized: "提示：重新入会后没能继续录音（\(error.localizedDescription)）。") }
        }
    }

    /// Notice shown while part `n` records; joinPart replaces it once the part is joined (matched by prefix).
    func rejoinNote(_ n: Int) -> String {
        String(localized: "提示：你重新加入了会议，正在录制第 \(n) 段，结束后会自动合并到这场会议的录音里。")
    }

    /// Join part `n` onto the meeting's recording (off the main thread), then continue.
    private func joinPart(_ id: String, _ n: Int, then next: (() -> Void)?) {
        joiningParts.insert(id)
        busy[id] = "合并第 \(n) 段录音"
        Task {
            while mixingIDs.contains(id) { try? await Task.sleep(nanoseconds: 300_000_000) }   // part 1 still mixing
            if let m = meetings.first(where: { $0.id == id }) {
                do { try await offMain { try m.appendPart(n) } }
                catch { edit(id) { $0.error = String(localized: "提示：第 \(n) 段录音没能合并，已单独保存在会议文件夹里（\(error.localizedDescription)）。") } }
                let d = AudioConverter.duration(of: m.audioURL)
                edit(id) {
                    if d > 0 { $0.duration = d }
                    // Chinese prefix: notices stored by earlier versions; rejoinNote: the (localized) notice set by startPart.
                    if let e = $0.error, e.hasPrefix("提示：你重新加入了会议") || e.hasPrefix(self.rejoinNote(n)) {
                        $0.error = String(localized: "提示：这场会议分 \(n) 段录制，已合并为一条录音。")
                    }
                }
            }
            busy[id] = nil
            joiningParts.remove(id)
            next?()
        }
    }

    /// `transcribeOnly` = 一键录音: no project needed (falls back to 主页), only transcription runs afterwards.
    func startRecording(title: String, project: URL?, autoRun: Bool, transcribeOnly: Bool = false, auto: Bool = false) async {
        guard recordingID == nil else { return }
        guard await Recorder.requestPermission() else {
            errorMessage = String(localized: "没有麦克风权限：系统设置 → 隐私与安全性 → 麦克风 → 打开 EchoWise"); return
        }
        var m = Meeting.new(title: "")
        m.title = title.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "会议 \(m.id)") : title
        m.autoRun = transcribeOnly ? false : autoRun
        m.transcribeOnly = transcribeOnly ? true : nil
        m.autoRecorded = auto ? true : nil
        if auto { m.autoFollowUp = autoConfig.followUp.rawValue }
        let target = project ?? AppPaths.homeProject
        m.bindProject(target)
        if project != nil { rememberProject(target) }
        do {
            try FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true)
            try recorder.start(to: m.audioURL)
            if captureSystemAudio && SystemAudioCapture.isSupported {
                do { try systemCapture.start(to: m.systemAudioURL); m.hasSystemAudio = true }
                catch { m.error = String(localized: "提示：这次只录了麦克风，没能同时录电脑播放的声音（\(error.localizedDescription)）。") }
            }
            m.status = .recording
            update(m)
            meetings.sort { $0.date > $1.date }
            recordingPart = 1; partBase = 0
            recordingID = m.id
            if !auto { selection = m.id }   // an automatic start must not yank you away from what you are reading
        } catch {
            try? FileManager.default.removeItem(at: m.folder)
            errorMessage = error.localizedDescription
        }
    }

    var recordingPaused: Bool { recordingID.flatMap { id in meetings.first { $0.id == id } }?.status == .paused }
    var recordingTitle: String {
        guard let id = recordingID, let m = meetings.first(where: { $0.id == id }) else { return "" }
        return m.status == .paused ? String(localized: "已暂停：\(m.title)") : String(localized: "正在录音：\(m.title)")
    }

    /// Bring EchoWise to the front with the recording meeting selected (its project group expanded),
    /// so the 暂停 / 结束录音 bar is in view.
    func revealRecording() {
        guard let id = recordingID, let m = meetings.first(where: { $0.id == id }) else { return }
        let d = UserDefaults.standard
        let collapsed = (d.string(forKey: "collapsedProjects") ?? "").split(separator: "\n").map(String.init)
        d.set(collapsed.filter { $0 != (m.projectPath ?? "") }.joined(separator: "\n"), forKey: "collapsedProjects")
        if m.isArchived { edit(id) { $0.archived = nil } }
        selection = id
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.title == "EchoWise" || $0.identifier?.rawValue.hasPrefix("EchoWise") == true }?.makeKeyAndOrderFront(nil)
    }

    func togglePause() {
        guard let id = recordingID, var m = meetings.first(where: { $0.id == id }) else { return }
        if m.status == .recording { recorder.pause(); systemCapture.paused = true; m.status = .paused }
        else { recorder.resume(); systemCapture.paused = false; m.status = .recording }
        update(m)
    }

    func stopRecording(runPipeline: Bool = true) {
        guard let id = recordingID, var m = meetings.first(where: { $0.id == id }) else { return }
        recorder.stop()
        let part = recordingPart
        if m.hasSystemAudio == true || part > 1 { systemCapture.stop(); systemCapture.paused = false }
        recordingID = nil
        // An automatic recording stopped while its meeting is still on: leaving and rejoining records it again.
        // (Stops that 自动模式 makes itself clear this again right after.)
        if let s = autoSession, s.meetingID == id, Date() < s.event.end { rejoinWatch[s.event.id] = false }
        autoSession = nil
        recordingPart = 1; partBase = 0
        if part == 1 { m.duration = AudioConverter.duration(of: m.audioURL) }
        m.status = .recorded
        update(m)
        let follow = m.autoFollowUp.flatMap(AutoFollowUp.init(rawValue:))?.lastStep
        let next: (() -> Void)? = !runPipeline ? nil
            : m.autoRecorded == true ? follow.map { last in { [weak self] in self?.runChain(m, until: last) } }
            // 一键录音: at least the offline transcription, and as far as 设置 →「录音与自动模式」→「录音结束后」 says
            // (纠错 / 纪要 are skipped by runChain when no model service is set up).
            : m.transcribeOnly == true ? { [weak self] in
                guard let self else { return }
                self.runChain(m, until: self.autoConfig.followUp.lastStep ?? .transcribe)
            }
            : m.autoRun == true ? { [weak self] in self?.runAll(m) } : nil
        if part > 1 { joinPart(id, part, then: next) }
        else if m.needsMix { mixRecording(m, then: next) } else { next?() }
    }

    /// Meetings whose computer sound is being mixed in right now.
    var mixingIDs: Set<String> = []

    /// Mix the computer sound into the microphone recording (off the main thread), then continue.
    func mixRecording(_ m: Meeting, then next: (() -> Void)? = nil) {
        let id = m.id
        busy[id] = "合成录音（麦克风 + 电脑声音）"
        mixingIDs.insert(id)
        Task {
            do { try await offMain { try m.mixSystemAudio() } }
            catch { edit(id) { $0.error = String(localized: "提示：电脑声音没能合并进录音，只保留了麦克风录音（\(error.localizedDescription)）。") } }
            let d = AudioConverter.duration(of: m.audioURL)
            edit(id) { if d > 0 { $0.duration = d } }
            mixingIDs.remove(id)
            if !joiningParts.contains(id) { busy[id] = nil }
            next?()
        }
    }

    func discardRecording() {
        guard let id = recordingID, let m = meetings.first(where: { $0.id == id }) else { return }
        recorder.stop()
        systemCapture.stop(); systemCapture.paused = false
        recordingID = nil
        autoSession = nil
        if recordingPart > 1 {   // only this part: the earlier parts of the meeting stay
            let n = recordingPart
            recordingPart = 1; partBase = 0
            try? FileManager.default.removeItem(at: m.partMicURL(n))
            try? FileManager.default.removeItem(at: m.partSystemURL(n))
            edit(id) { $0.status = .recorded; $0.parts = n - 1 > 1 ? n - 1 : nil; $0.error = String(localized: "提示：已放弃第 \(n) 段录音，之前录下的部分保留。") }
            return
        }
        recordingPart = 1; partBase = 0
        delete(m)
    }

    func reload() {
        meetings = store.list()
        glossary = store.loadGlossary()
    }

    private func saveSettings() {
        if let d = try? JSONEncoder().encode(provider) { UserDefaults.standard.set(d, forKey: "provider") }
        // A custom service remembers its own address and model.
        if let i = customProviders.firstIndex(where: { $0.id == provider.presetID }),
           customProviders[i].baseURL != provider.baseURL || customProviders[i].model != provider.model {
            customProviders[i].baseURL = provider.baseURL; customProviders[i].model = provider.model
        }
    }

    /// Services an earlier version stored under a preset id it no longer has become named custom services,
    /// keeping their address, model and Key (named after the host).
    /// Settings saved under the app's former bundle id (app.inotes.iNotes) are copied over once.
    static func migrateLegacyDefaults() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "legacyDefaultsMigrated") else { return }
        if let old = UserDefaults(suiteName: "app.inotes.iNotes")?.dictionaryRepresentation(),
           d.object(forKey: "onboardingDone") == nil {
            for (k, v) in old where !k.hasPrefix("NS") && !k.hasPrefix("Apple") && !k.hasPrefix("com.apple") { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "legacyDefaultsMigrated")
    }

    private func migrateLegacyProviders() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "legacyProvidersMigrated") else { return }
        d.set(true, forKey: "legacyProvidersMigrated")
        let known = Set(ProviderPreset.builtins.map(\.id))
        let urls = d.dictionary(forKey: "providerBaseURLs") as? [String: String] ?? [:]
        let models = d.dictionary(forKey: "providerModels") as? [String: String] ?? [:]
        var ids = Set(urls.keys)
        if !provider.presetID.isEmpty { ids.insert(provider.presetID) }
        var added = customProviders
        for old in ids.sorted() where !known.contains(old) && !old.hasPrefix("custom-") {
            let active = provider.presetID == old
            let url = active ? provider.baseURL : (urls[old] ?? "")
            guard !url.isEmpty else { continue }
            let name = URL(string: url)?.host.map { $0 == "127.0.0.1" || $0 == "localhost" ? String(localized: "本机服务") : $0 }
                ?? CustomProvider.suggestedName(existing: added)
            let c = CustomProvider(name: name, baseURL: url, model: active ? provider.model : (models[old] ?? ""))
            let key = Keychain.get(old)
            if !key.isEmpty { Keychain.set(key, for: c.id) }
            added.append(c)
            if active { provider = ProviderSettings(presetID: c.id, baseURL: c.baseURL, model: c.model) }
        }
        if added != customProviders { customProviders = added }
    }

    /// 「添加自定义服务」: a new named entry, selected right away.
    @discardableResult
    func addCustomProvider(name: String? = nil) -> CustomProvider {
        let c = CustomProvider(name: name ?? CustomProvider.suggestedName(existing: customProviders))
        customProviders.append(c)
        switchProvider(to: c.id)
        return c
    }

    func renameCustomProvider(_ id: String, to name: String) {
        guard let i = customProviders.firstIndex(where: { $0.id == id }) else { return }
        customProviders[i].name = name
    }

    /// Removes a custom service and its Key; falls back to no service when it was the active one.
    func removeCustomProvider(_ id: String) {
        customProviders.removeAll { $0.id == id }
        Keychain.set("", for: id); keyCache[id] = nil
        if provider.presetID == id { provider = ProviderSettings() }
    }

    /// Read the Keychain once per launch and cache it. With an ad-hoc/self-built signature macOS asks
    /// for the login password on every Keychain read by a new build, so reading on each request
    /// would prompt repeatedly.
    private var keyCache: [String: String] = [:]
    var apiKey: String {
        get {
            if let k = keyCache[provider.presetID] { return k }
            let k = Keychain.get(provider.presetID)
            keyCache[provider.presetID] = k
            return k
        }
        set {
            guard keyCache[provider.presetID] != newValue else { return }   // unchanged: don't touch the Keychain
            Keychain.set(newValue, for: provider.presetID); keyCache[provider.presetID] = newValue; objectWillChange.send()
        }
    }

    var selected: Meeting? { meetings.first { $0.id == selection } }

    func update(_ m: Meeting) {
        try? store.save(m)
        if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = m } else { meetings.insert(m, at: 0) }
    }

    /// Turn model-service errors into an actionable instruction for the provider the user picked.
    func friendly(_ error: Error) -> String {
        switch error {
        case PipelineError.network, PipelineError.notConnected, PipelineError.http, PipelineError.badModelOutput, PipelineError.missingConfig:
            let d = diagnose(error)
            var lines = [d.title] + d.suggestions.map { "· \($0)" }
            if let c = d.command { lines.append(String(localized: "终端运行：\(c)")) }
            if !d.detail.isEmpty { lines.append(String(localized: "原因：\(String(d.detail.prefix(300)))")) }
            return lines.joined(separator: "\n")
        default:
            return error.localizedDescription
        }
    }

    func makeProvider(for meetingID: String? = nil) throws -> OpenAICompatibleProvider {
        guard let url = URL(string: provider.baseURL), url.scheme != nil else { throw PipelineError.missingConfig(String(localized: "模型服务地址（设置 → 模型）")) }
        let name = currentPreset?.name ?? String(localized: "模型")
        var p = OpenAICompatibleProvider(displayName: name, baseURL: url, apiKey: apiKey, model: provider.model)
        // Long meetings: one note can take ~15 min on a large model.
        p.timeout = 1860
        if isCustom { p.maxTokens = 32000 }   // gateways often default to 4096 tokens, which cuts long notes off
        if let id = meetingID {
            let vendor = vendorName
            p.onAnswered = { [weak self] in Task { @MainActor in self?.noteVendor(vendor, for: id) } }
        }
        return p
    }

    /// English brand of the configured service, without model details.
    var vendorName: String {
        switch provider.presetID {
        case "deepseek": return "DeepSeek"
        case "openai": return "OpenAI"
        case "ollama": return "Ollama"
        default:
            let h = (URL(string: provider.baseURL)?.host ?? "").lowercased()
            for (k, v) in [("deepseek", "DeepSeek"), ("openai", "OpenAI"), ("anthropic", "Anthropic"), ("dashscope", "Qwen"), ("aliyun", "Qwen"),
                           ("moonshot", "Kimi"), ("bigmodel", "Zhipu"), ("openrouter", "OpenRouter"), ("azure", "Azure OpenAI")] where h.contains(k) { return v }
            return currentPreset?.name ?? "Custom"
        }
    }

    /// Meetings handled before the vendor was recorded: read it from the 「由 DeepSeek（…）整理于」 line of their notes.
    func backfillVendors() async {
        let todo = meetings.filter { $0.llmVendor == nil }
        guard !todo.isEmpty else { return }
        let found = (try? await offMain { () -> [(String, String)] in
            todo.compactMap { m in
                for k in ["会议纪要精要", "会议纪要完整版", "纠错还原稿"] {
                    guard let s = readTextLossy(m.folder.appendingPathComponent("\(k).md")),
                          let line = s.split(whereSeparator: \.isNewline).first.map(String.init), line.contains("由 ") else { continue }
                    for v in ["DeepSeek", "OpenAI", "Ollama"] where line.contains("由 \(v)") { return (m.id, v) }
                    return (m.id, "Custom")
                }
                return nil
            }
        }) ?? []
        for (id, v) in found { noteVendor(v, for: id) }
    }

    func noteVendor(_ v: String, for id: String) {
        guard meetings.first(where: { $0.id == id })?.llmVendor != v else { return }
        edit(id) { $0.llmVendor = v }
    }

    /// 「由 DeepSeek · deepseek-flash 整理于 … · 转录：whisper.cpp v1.9.5 / large-v3-turbo」
    func provenanceLine(for m: Meeting, at date: Date = Date(), modelOverride: String? = nil) -> String {
        let base = (currentPreset?.name ?? "模型").replacingOccurrences(of: "（本机）", with: "")
        let service = base
        let model = modelOverride ?? provider.model
        let engine = "本机离线引擎 whisper.cpp" + (transcriber.bundledVersion.map { " \($0)" } ?? "")   // localized by Provenance.line
        return Provenance.line(service: service, model: model, at: date,
                               transcription: (m.model.isEmpty ? engine : "\(engine) / \(m.model)") + "（未联网，录音不出本机）",
                               number: m.number)
    }


    /// The configured provider on its lowest-cost model, for side jobs like translating a note:
    /// DeepSeek → deepseek-flash; OpenAI → gpt-4.1-mini; local / custom keep their model.
    func economyProvider(for meetingID: String? = nil) throws -> OpenAICompatibleProvider {
        var p = try makeProvider(for: meetingID)
        if let m = Self.economyModel[provider.presetID] { p.model = m }
        return p
    }
    static let economyModel: [String: String] = ["deepseek": "deepseek-flash", "openai": "gpt-4.1-mini"]


    /// App Store rule 5.1.2(i): explicit permission before sending content to a third-party AI service.
    func ensureConsent(_ p: OpenAICompatibleProvider) async -> Bool {
        guard p.isRemote, !consented.contains(p.destination) else { return true }
        let ok = await withCheckedContinuation { c in consentRequest = ConsentRequest(host: p.destination, name: p.displayName, continuation: c) }
        if ok { UserDefaults.standard.set(Array(consented.union([p.destination])), forKey: "consentedHosts") }
        return ok
    }

    func revokeConsents() { UserDefaults.standard.removeObject(forKey: "consentedHosts") }

    // MARK: - projects
    /// Recently used project folders, newest first (for the picker in the record/import sheets).
    @Published var recentProjects: [String] = UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []

    /// Projects created with 新建项目 (shown in the sidebar even while they hold no meeting).
    @Published var projectEntries: [ProjectEntry] = {
        guard let d = UserDefaults.standard.data(forKey: "projectEntries") else { return [] }
        return (try? JSONDecoder().decode([ProjectEntry].self, from: d)) ?? []
    }()

    func saveProjectEntries() {
        if let d = try? JSONEncoder().encode(projectEntries) { UserDefaults.standard.set(d, forKey: "projectEntries") }
    }

    /// Display name: the name given in 新建项目, else the folder name.
    func projectName(_ path: String) -> String {
        if path.isEmpty { return String(localized: "未指定项目") }
        return projectEntries.first { $0.path == path }?.name ?? (path as NSString).lastPathComponent
    }

    /// Every project shown in the sidebar: path -> display name.
    var knownProjects: [String: String] {
        var d: [String: String] = [:]
        for m in meetings { if let p = m.projectPath { d[p] = projectName(p) } }
        for e in projectEntries { d[e.path] = e.name }
        return d
    }

    @discardableResult
    func createProject(name: String, parent: URL?, subfolder: Bool) throws -> ProjectEntry {
        let e = try ProjectSetup.create(name: name, parent: parent, subfolder: subfolder, existing: knownProjects)
        projectEntries.append(e); saveProjectEntries()
        rememberProject(URL(fileURLWithPath: e.path, isDirectory: true))
        return e
    }

    /// Remove an EMPTY project from EchoWise (no meeting, archived ones included). The folder on disk is not touched.
    func removeEmptyProject(_ path: String) {
        guard meetings(inProject: path).isEmpty else { errorMessage = String(localized: "项目里还有会议（含已归档的），不能直接删除。"); return }
        projectEntries.removeAll { $0.path == path }; saveProjectEntries()
        recentProjects.removeAll { $0 == path }
        UserDefaults.standard.set(recentProjects, forKey: "recentProjects")
    }

    /// 复制到 / 移动到 another project. Runs off the main thread (OneDrive folders can be slow).
    @Published var relocating: Set<String> = []
    struct MoveRequest: Identifiable { let meeting: Meeting; let project: String; var id: String { meeting.id + project } }
    /// Set to ask for confirmation of 移动到项目 (shown by ContentView).
    @Published var moveRequest: MoveRequest?
    /// Shared tag list (设置 shared by every meeting), saved in tags.json.
    @Published var tags: [MeetingTag] = TagStore.load()
    /// Models of the configured service, for the chat box's model picker (fetched on demand).
    @Published var chatModels: [ModelInfo] = []
    /// 搜索 → open a meeting on a given tab (meeting id, tab id); MeetingDetailView consumes it.
    @Published var openTabRequest: (id: String, tab: String)?
    /// The note being edited in place (meeting id + NoteKind raw value), nil when none.
    @Published var editingNote: String?
    /// Last autosave of the note being edited, shown as 「已自动保存 HH:mm:ss」.
    @Published var noteSavedAt: Date?
    var noteSaveTask: Task<Void, Never>?
    /// Note text when the current edit session began (for learning spelling fixes when it ends).
    var editBaseline: (key: String, meeting: Meeting, old: String)?

    /// Projects a meeting can be copied / moved to: every sidebar project except its own.
    func relocationTargets(for m: Meeting) -> [(path: String, name: String)] {
        knownProjects.filter { $0.key != m.projectPath }.map { ($0.key, $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func relocate(_ m: Meeting, to project: String, copy: Bool) {
        if let b = blocker([m]) { errorMessage = b; return }
        let dest = URL(fileURLWithPath: project, isDirectory: true)
        let store = self.store
        relocating.insert(m.id)
        busy[m.id] = copy ? "正在复制到「\(projectName(project))」" : "正在移动到「\(projectName(project))」"
        Task {
            do {
                let r = try await offMain { try store.relocate(m, to: dest, copy: copy) }
                if copy { meetings.append(r); meetings.sort { $0.date > $1.date } }
                else if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = r }
                rememberProject(dest)
                selection = r.id
            } catch { errorMessage = copy ? String(localized: "复制失败：\(error.localizedDescription)") : String(localized: "移动失败：\(error.localizedDescription)") }
            busy[m.id] = nil; relocating.remove(m.id)
        }
    }

    func rememberProject(_ url: URL) {
        let p = url.standardizedFileURL.path
        recentProjects = [p] + recentProjects.filter { $0 != p && FileManager.default.fileExists(atPath: $0) }
        recentProjects = Array(recentProjects.prefix(10))
        UserDefaults.standard.set(recentProjects, forKey: "recentProjects")
    }

    /// One-time binding for meetings created before projects existed. Bound meetings can't be changed.
    func bindLegacy(_ m: Meeting, to project: URL) {
        var m = m
        guard m.bindProject(project) else { return }
        rememberProject(project)
        republish(&m)
        update(m)
    }

    /// Copy whatever user-facing files already exist into the project folder.
    private func republish(_ m: inout Meeting) {
        if let t = readTextLossy(m.rawTextURL) { _ = try? m.publish(t, as: "原始稿.txt") }
        if let t = readTextLossy(m.srtURL) { _ = try? m.publish(t, as: "原始稿.srt") }
        if let t = try? String(contentsOf: m.correctedURL, encoding: .utf8) { _ = try? m.publish(t, as: "纠错稿.txt") }
    }

    // MARK: - import / record
    func importAudio(_ urls: [URL], project: URL, autoRun: Bool = false) {
        rememberProject(project)
        for u in urls {
            let access = u.startAccessingSecurityScopedResource()
            defer { if access { u.stopAccessingSecurityScopedResource() } }
            do {
                var m = try store.importAudio(u, title: u.deletingPathExtension().lastPathComponent, project: project)
                m.autoRun = autoRun
                update(m)
                selection = m.id
                if autoRun { autoChain.insert(m.id); transcribe(m) }
            } catch { errorMessage = String(localized: "导入失败：\(error.localizedDescription)") }
        }
        meetings.sort { $0.date > $1.date }
    }

    /// Voice Memos file names already imported (any meeting, archived included).
    var importedVoiceMemos: Set<String> { Set(meetings.compactMap(\.voiceMemo)) }

    func importVoiceMemos(_ memos: [VoiceMemos.Memo], project: URL, autoRun: Bool) {
        rememberProject(project)
        var failed: [String] = []
        for memo in memos.sorted(by: { $0.date < $1.date }) {
            do {
                var m = try store.importVoiceMemo(memo, project: project)
                m.autoRun = autoRun
                update(m)
                selection = m.id
                if autoRun { runAll(m) }   // transcriptions queue one at a time
            } catch { failed.append("「\(memo.title)」：\(error.localizedDescription)") }
        }
        meetings.sort { $0.date > $1.date }
        if !failed.isEmpty { errorMessage = String(localized: "以下录音没能导入：\n\(failed.joined(separator: "\n"))") }
    }

    // MARK: - edits that must not be clobbered by a running step
    /// Apply a change to the CURRENT stored copy (a step that finishes later must not overwrite a rename).
    func edit(_ id: String, _ change: (inout Meeting) -> Void) {
        guard var m = meetings.first(where: { $0.id == id }) else { return }
        change(&m)
        update(m)
    }

    func rename(_ m: Meeting, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != m.title else { return }
        edit(m.id) { $0.title = t }
    }

    // MARK: - pipeline steps
    /// Meetings whose remaining steps should run automatically (autoRun recordings, or a manual "全部执行").
    @Published var autoChain: Set<String> = []
    /// Last step the automatic chain runs for a meeting (default: all the way to 纪要).
    var chainUntil: [String: PipelineStep] = [:]
    /// Run the chain 转录 → … up to `last`. 纠错 follows `autoCorrect` (auto-accept or ask); an automatic chain
    /// (recording / import / 自动模式, not a button you pressed) stops after 纠错 when `autoNotes` is off.
    func runChain(_ m: Meeting, until last: PipelineStep, manual: Bool = false) {
        chainUntil[m.id] = (!manual && last == .notes && !autoNotes) ? .correct : last
        // No model service yet (onboarding skipped): transcribe only; 纠错 / 纪要 wait until one is set up.
        if !llmConfigured, last != .transcribe {
            chainUntil[m.id] = .transcribe
            llmDeferred.insert(m.id)
        }
        autoChain.insert(m.id)
        transcribe(m)
    }
    /// Meetings whose 纠错 / 纪要 were skipped because no model service is configured (notice after transcription).
    private var llmDeferred: Set<String> = []
    /// whisper uses 2-3 GB: run one transcription at a time, queue the rest.
    private var transcribeTail: Task<Void, Never>?

    var defaultNoteKinds: [NoteKind] {
        let saved = (UserDefaults.standard.string(forKey: "lastKinds") ?? "").split(separator: ",").compactMap { NoteKind(rawValue: String($0)) }
        return NoteKind.allCases.filter { (saved.isEmpty ? [.brief] : saved).contains($0) }
    }
    var defaultFormat: ExportFormat { ExportFormat(rawValue: UserDefaults.standard.string(forKey: "lastFormat") ?? "") ?? .md }

    func runAll(_ m: Meeting, manual: Bool = false) { runChain(m, until: .notes, manual: manual) }

    // MARK: - stop / pause a running step
    /// The step currently running for a meeting. The token tells a stopped (stale) task not to touch state.
    struct StepRun { let token = UUID(); let step: PipelineStep; let prior: MeetingStatus; var task: Task<Void, Never>?; var control: ProcessControl? }
    private(set) var runs: [String: StepRun] = [:]
    @Published var pausedSteps: Set<String> = []

    func runningStep(_ id: String) -> PipelineStep? { runs[id]?.step }
    private func begin(_ id: String, _ step: PipelineStep, control: ProcessControl? = nil) -> UUID {
        let prior = meetings.first { $0.id == id }?.status ?? .recorded
        let r = StepRun(step: step, prior: prior == .transcribing ? .recorded : prior, control: control)
        runs[id] = r
        objectWillChange.send()
        return r.token
    }
    private func isLive(_ id: String, _ token: UUID) -> Bool { runs[id]?.token == token }
    private func finish(_ id: String, _ token: UUID) {
        guard isLive(id, token) else { return }
        runs[id] = nil; pausedSteps.remove(id); objectWillChange.send()
    }
    private func stopped(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if let u = error as? URLError, u.code == .cancelled { return true }
        return false
    }

    /// 中断: stop the running step right away. Earlier results stay as they were; the step can be re-run any time.
    func stopStep(_ m: Meeting) {
        let id = m.id
        guard let r = runs.removeValue(forKey: id) else { return }
        r.control?.cancel(); r.task?.cancel()
        autoChain.remove(id)
        busy[id] = nil; progress[id] = nil; pausedSteps.remove(id)
        let kept = r.step == .notes ? String(localized: "已经写完的纪要会保留，") : String(localized: "之前的结果保留不变，")
        edit(id) { $0.status = r.prior; $0.error = String(localized: "已中断「\(r.step.title)」。\(kept)可以随时重新执行这一步。"); $0.serviceError = nil }
        objectWillChange.send()
    }

    /// 暂停 / 继续 transcription (the whisper process is frozen in place; nothing is lost).
    func pauseTranscription(_ m: Meeting) {
        guard let c = runs[m.id]?.control else { return }
        c.pause(); pausedSteps.insert(m.id); busy[m.id] = "转录已暂停"
    }
    func resumeTranscription(_ m: Meeting) {
        guard let c = runs[m.id]?.control else { return }
        c.resume(); pausedSteps.remove(m.id); busy[m.id] = "转录中"
    }

    /// Quitting: never leave a whisper process behind (a paused one would keep holding 2-3 GB of memory).
    func stopAllProcesses() { for r in runs.values { r.control?.cancel(); r.task?.cancel() } }

    func transcribe(_ m: Meeting) {
        guard m.outputDir != nil else { errorMessage = String(localized: "请先为这场会议选择项目文件夹"); return }
        guard !joiningParts.contains(m.id) else { errorMessage = String(localized: "这场会议的几段录音正在合并，请稍候再转录。"); return }
        guard m.audioCleared != true || FileManager.default.fileExists(atPath: m.audioURL.path) else {
            errorMessage = String(localized: "这场会议的录音已在「设置 → 清除历史」中删除，不能重新转录。需要的话可以从废纸篓把录音放回会议文件夹。"); return
        }
        if m.needsMix, busy[m.id] == nil { mixRecording(m) { [weak self] in self?.transcribe(m) }; return }
        guard runs[m.id] == nil else { errorMessage = String(localized: "这场会议已有一个步骤在运行，请先等它完成或点「中断」。"); return }
        askTranscriptLanguage(m)
    }

    /// Transcribe with the spoken language confirmed in the 转录语言 sheet (saved on the meeting).
    func startTranscription(_ m: Meeting, language: NoteLanguage) {
        let id = m.id
        guard runs[id] == nil else { errorMessage = String(localized: "这场会议已有一个步骤在运行，请先等它完成或点「中断」。"); return }
        edit(id) { $0.transcriptLanguage = language }
        let control = ProcessControl()
        let token = begin(id, .transcribe, control: control)
        busy[id] = "排队等待转录"; progress[id] = 0
        edit(id) { $0.status = .transcribing; $0.error = nil }
        let terms = glossary.promptTerms()
        // Invitees' first names help whisper spell people's names (Teams invite list, automatic recordings).
        let names = (m.attendees ?? []).isEmpty ? [] : PeopleHints.whisperNames(m.attendees ?? [], me: selfName)
        // whisper continues in the prompt's language, so the prompt is in the meeting's language.
        let english = language == .en
        let prompt: String? = terms.isEmpty && names.isEmpty ? nil
            : english
            ? (terms.isEmpty ? "This is a meeting recording." : "This is a meeting recording. Terms: " + terms.joined(separator: ", ") + ".")
                + (names.isEmpty ? "" : " Attendees: " + names.joined(separator: ", ") + ".")
            : (terms.isEmpty ? "以下是会议录音。" : "以下是会议录音，涉及术语：" + terms.joined(separator: "、") + "。")
                + (names.isEmpty ? "" : "参会人：" + names.joined(separator: ", ") + "。")
        let previous = transcribeTail
        let task = Task {
            await previous?.value
            guard isLive(id, token), !control.isCancelled else { return }   // 中断 while it was queued
            busy[id] = control.isPaused ? "转录已暂停" : "转录中"
            guard let cur = meetings.first(where: { $0.id == id }) else { busy[id] = nil; finish(id, token); return }
            do {
                let r = try await transcriber.transcribe(audio: cur.audioURL, outDir: cur.folder, prompt: prompt,
                                                         language: language.rawValue, control: control) { p in
                    // Publish whole-percent changes only: every publish re-renders the sidebar, and a flood of
                    // them made clicks there (e.g. expand / collapse) feel ignored during transcription.
                    Task { @MainActor in
                        if Int(p * 100) != Int((self.progress[id] ?? -1) * 100) { self.progress[id] = p }
                    }
                }
                guard isLive(id, token) else { return }
                busy[id] = "保存转录稿"
                let g = glossary
                try await offMain {
                    try JSONEncoder().encode(r.lowConfidenceHints).write(to: cur.hintsURL, options: .atomic)
                    try g.apply(to: r.text).text.write(to: cur.workingURL, atomically: true, encoding: .utf8)
                    _ = try cur.publish(r.text, as: "原始稿.txt")
                    if let srt = readTextLossy(cur.srtURL) { _ = try cur.publish(srt, as: "原始稿.srt") }
                }
                guard isLive(id, token) else { return }
                edit(id) {
                    $0.status = .transcribed; $0.model = r.modelName; $0.markDone(.transcribe)
                    if r.repetitionLoops > 0 {
                        $0.error = String(localized: "提示：有 \(r.repetitionLoops) 处音频未能识别，已标为「\(RepetitionGuard.marker)」。常见原因是录音音量太低或那段没有说话。")
                    }
                }
                busy[id] = nil
                finish(id, token)
                if llmDeferred.remove(id) != nil, meetings.first(where: { $0.id == id })?.error == nil {
                    edit(id) { $0.error = String(localized: "提示：还没有配置大模型，这次只做了转录。在 设置 → 模型 配置好后，点「纠错」「生成纪要」即可继续。") }
                }
                if autoChain.contains(id), chainUntil[id] == .transcribe { autoChain.remove(id); chainUntil[id] = nil }
                if autoChain.contains(id), let next = meetings.first(where: { $0.id == id }) { detect(next) }
            } catch {
                guard isLive(id, token), !stopped(error) else { return }   // 中断: stopStep already restored state
                finish(id, token)
                busy[id] = nil; autoChain.remove(id)
                edit(id) { $0.status = .failed; $0.error = error.localizedDescription }
            }
        }
        transcribeTail = task
        runs[id]?.task = task
    }

    /// Re-applies the glossary (it may have grown since transcription), then asks the model for suspects.
    func detect(_ m: Meeting) {
        let id = m.id
        guard let raw = readTextLossy(m.rawTextURL), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = FileManager.default.fileExists(atPath: m.rawTextURL.path)
                ? String(localized: "转录稿是空的，请点「重新转录」。") : String(localized: "请先完成转录（第 1 步）。")
            return
        }
        guard runs[id] == nil else { errorMessage = String(localized: "这场会议已有一个步骤在运行，请先等它完成或点「中断」。"); return }
        let token = begin(id, .correct)
        busy[id] = "检测纠错词"
        runs[id]?.task = Task {
            do {
                let p = try makeProvider(for: id)
                guard await ensureConsent(p) else { busy[id] = nil; autoChain.remove(id); finish(id, token); return }
                let g = glossary
                let (working, hints, segs, fixes) = try await offMain { () -> (String, [String], [TranscriptSegment], Int) in
                    let applied = g.apply(to: raw)
                    let working = applied.text
                    try working.write(to: m.workingURL, atomically: true, encoding: .utf8)
                    let hints = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: m.hintsURL))) ?? []
                    return (working, hints, SRT.parse(readTextLossy(m.srtURL) ?? ""), applied.hits.reduce(0) { $0 + $1.count })
                }
                let cur = meetings.first { $0.id == id } ?? m
                let items = try await NotesPipeline(provider: p).detectSuspects(
                    working: working, glossary: glossary, segments: segs, lowConfidenceHints: hints, context: cur.context,
                    people: peopleHint(for: cur, language: language(of: cur, text: working)),
                    language: language(of: cur, text: working))
                guard isLive(id, token) else { return }
                try store.saveJSON(items, to: m.suspectsURL)
                try? FileManager.default.removeItem(at: m.reviewURL)   // a new detection replaces an older review
                edit(id) { $0.pendingReview = nil }
                busy[id] = nil
                finish(id, token)
                serviceRecovered()   // the model answered: earlier "service unavailable" notices are stale
                let auto = autoChain.contains(id) && autoCorrect
                glossary.recordStats(id) {
                    $0 = CorrectionStats(glossaryFixes: fixes, found: items.count)
                    if auto {
                        $0.autoApplied = items.filter(AutoCorrection.isAutoApplicable).count
                        $0.needReview = items.count - $0.autoApplied
                    }
                }
                saveGlossary()
                if items.isEmpty { try applyDecisions([], to: m) }
                else if auto {
                    // 自动纠错: apply only high-confidence suggestions (never learned: only a person's answers grow
                    // the glossary). The rest is saved for review afterwards, without holding up the chain.
                    let records = AutoCorrection.autoRecords(items, meetingID: id)
                    let queue = AutoCorrection.queue(items)
                    let rest = queue.lowConfidenceCount
                    if reviewAfterAuto {
                        try store.saveJSON(queue, to: m.reviewURL)
                        edit(id) { $0.pendingReview = rest > 0 ? rest : nil }
                    }
                    try applyDecisions(records, to: m)
                    edit(id) {
                        let n = queue.autoAppliedCount
                        $0.error = rest == 0 ? String(localized: "提示：已自动纠错，采纳 \(n) 处把握高的建议。")
                            : reviewAfterAuto
                            ? String(localized: "提示：已自动纠错，采纳 \(n) 处把握高的建议；另有 \(rest) 处把握低的词等你确认，点「复核纠错」逐条确认或修改，确认结果会写进纠错词库。")
                            : String(localized: "提示：已自动纠错，采纳 \(n) 处把握高的建议，其余 \(rest) 处保持原样。想逐条确认可点「重新纠错」。")
                    }
                    if reviewAfterAuto && rest > 0 { notifyReview(cur.title, count: rest) }
                } else {
                    edit(id) { $0.status = .reviewing }
                    pendingSuspects = (id, items)   // a person must answer; the chain resumes after 确认并继续
                }
            } catch {
                guard isLive(id, token), !stopped(error) else { return }
                finish(id, token)
                busy[id] = nil; autoChain.remove(id)
                stepFailed(id, error)
            }
        }
    }

    func reopenReview(_ m: Meeting) {
        if let items = store.loadJSON([Suspect].self, from: m.suspectsURL), !items.isEmpty { pendingSuspects = (m.id, items) }
        else { detect(m) }
    }

    /// "稍后再处理" in the popup: stop the automatic chain for this meeting.
    func postponeReview() {
        if let id = pendingSuspects?.meetingID { autoChain.remove(id) }
        pendingSuspects = nil
    }

    /// Popup answered: write decisions, grow the glossary, produce corrected.txt (raw.txt untouched).
    func applyDecisions(_ records: [DecisionRecord], to m: Meeting) throws {
        let id = m.id
        pendingSuspects = nil
        busy[id] = "应用纠错"
        if !records.isEmpty { records.forEach { glossary.record($0) } }
        let g = glossary, store = store
        Task {
            do {
                // Applying decisions to a long transcript and writing it into a synced project folder
                // can take seconds: do it off the main thread so the popup closes immediately.
                try await offMain {
                    let working = (try? String(contentsOf: m.workingURL, encoding: .utf8)) ?? ""
                    let corrected = Corrections.apply(records, to: working)
                    try corrected.write(to: m.correctedURL, atomically: true, encoding: .utf8)
                    _ = try m.publish(corrected, as: "纠错稿.txt")
                    if !records.isEmpty {
                        try store.appendDecisions(records)
                        try store.saveGlossary(g)
                    }
                }
                busy[id] = nil
                edit(id) { $0.status = .corrected; $0.markDone(.correct) }
                if autoChain.contains(id), chainUntil[id] == .correct { autoChain.remove(id); chainUntil[id] = nil }
                if autoChain.contains(id), let next = meetings.first(where: { $0.id == id }) {
                    generate(next, kinds: defaultNoteKinds, format: defaultFormat)
                }
            } catch {
                busy[id] = nil; autoChain.remove(id)
                errorMessage = error.localizedDescription; edit(id) { $0.error = error.localizedDescription }
            }
        }
    }

    func generate(_ m: Meeting, kinds: [NoteKind], format: ExportFormat) {
        let id = m.id
        autoChain.remove(id)   // last step
        guard let corrected = try? String(contentsOf: m.correctedURL, encoding: .utf8) else {
            errorMessage = String(localized: "请先完成纠错确认"); return
        }
        guard let folder = m.outputDir else { errorMessage = String(localized: "该会议没有绑定项目文件夹"); return }
        guard runs[id] == nil else { errorMessage = String(localized: "这场会议已有一个步骤在运行，请先等它完成或点「中断」。"); return }
        let token = begin(id, .notes)
        busy[id] = "生成纪要 0/\(kinds.count) 已完成"; progress[id] = 0
        runs[id]?.task = Task {
            do {
                try await offMain { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                let p = try makeProvider(for: id)
                guard await ensureConsent(p) else { busy[id] = nil; finish(id, token); return }
                let pipe = NotesPipeline(provider: p)
                let lang = language(of: meetings.first { $0.id == id } ?? m, text: corrected)
                edit(id) { $0.noteLanguage = lang }
                progress[id] = 0
                for (i, k) in kinds.enumerated() {
                    guard isLive(id, token) else { return }
                    // "已完成 i/n" while each document is written; the step is only marked done after the last one.
                    busy[id] = "生成纪要 \(i)/\(kinds.count) 已完成 · 正在写「\(k.rawValue)」"
                    progress[id] = Double(i) / Double(kinds.count)
                    let cur = meetings.first { $0.id == id } ?? m   // pick up a rename made meanwhile
                    removeTranslations(cur, k)   // a new original makes the old translation stale
                    let md = Provenance.stamp(try await pipe.generate(k, corrected: corrected, title: cur.title, date: cur.dateString,
                                                                      glossary: glossary, language: lang, people: peopleHint(for: cur, language: lang)),
                                              with: provenanceLine(for: cur))
                    guard isLive(id, token) else { return }   // 中断 while the model was writing: drop this document
                    let out = folder.appendingPathComponent(Exporter.fileName(meeting: cur, kind: k, format: format))
                    let internalMD = cur.folder.appendingPathComponent("\(k.rawValue).md")
                    let docx = format == .docx ? try Exporter.docxData(markdown: md) : nil   // HTML import: main thread only
                    try await offMain {
                        try md.write(to: internalMD, atomically: true, encoding: .utf8)
                        if let docx { try docx.write(to: out, options: .atomic) }
                        else { try Exporter.write(markdown: md, to: out, format: format) }
                    }
                    edit(id) { $0.outputs[k.rawValue] = out.path }
                    progress[id] = Double(i + 1) / Double(kinds.count)
                }
                guard isLive(id, token) else { return }
                edit(id) { $0.status = .done; $0.markDone(.notes); $0.error = nil; $0.serviceError = nil }
                serviceRecovered()
                deleteAfterNotes(id)
            } catch {
                guard isLive(id, token), !stopped(error) else { return }
                stepFailed(id, error)
            }
            busy[id] = nil; progress[id] = nil
            finish(id, token)
        }
    }

    /// Discarded recording: nothing worth keeping, remove permanently.
    func delete(_ m: Meeting) {
        if m.id == recordingID { recorder.stop(); recordingID = nil }
        try? store.delete(m)
        meetings.removeAll { $0.id == m.id }
        if selection == m.id { selection = visibleMeetings.first?.id }
    }

    // MARK: - archive / delete (single meeting or a whole project)
    enum RemovalTarget: Identifiable, Equatable {
        case meeting(Meeting), project(path: String, name: String, meetings: [Meeting])
        var id: String { switch self { case .meeting(let m): return "m:" + m.id; case .project(let p, _, _): return "p:" + p } }
        var meetings: [Meeting] { switch self { case .meeting(let m): return [m]; case .project(_, _, let ms): return ms } }
    }
    /// Set to ask for confirmation of a physical delete (shown by ContentView).
    @Published var deleteRequest: RemovalTarget?

    var visibleMeetings: [Meeting] { meetings.filter { !$0.isArchived } }
    var archivedMeetings: [Meeting] { meetings.filter(\.isArchived) }

    func meetings(inProject path: String) -> [Meeting] { meetings.filter { ($0.projectPath ?? "") == path } }

    /// Running steps and the live recording must finish first: deleting under them would corrupt state.
    private func blocker(_ ms: [Meeting]) -> String? {
        if ms.contains(where: { $0.id == recordingID }) { return String(localized: "有会议正在录音，请先结束录音。") }
        if ms.contains(where: { busy[$0.id] != nil }) { return String(localized: "有会议正在转录 / 纠错 / 生成纪要，请等它完成后再操作。") }
        return nil
    }

    func setArchived(_ ms: [Meeting], _ on: Bool) {
        if on, let b = blocker(ms) { errorMessage = b; return }
        for m in ms { edit(m.id) { $0.archived = on ? true : nil } }
        if on, let sel = selection, ms.contains(where: { $0.id == sel }) { selection = visibleMeetings.first?.id }
    }

    /// Physical delete (to the Trash, recoverable from there).
    func remove(_ target: RemovalTarget) {
        let ms = target.meetings
        if let b = blocker(ms) { errorMessage = b; return }
        var failed: [String] = []
        for m in ms {
            do { try store.trash(m); meetings.removeAll { $0.id == m.id } }
            catch { failed.append("「\(m.title)」：\(error.localizedDescription)") }
        }
        if case .project(let path, _, _) = target, failed.isEmpty {
            recentProjects.removeAll { $0 == path }
            UserDefaults.standard.set(recentProjects, forKey: "recentProjects")
            projectEntries.removeAll { $0.path == path }; saveProjectEntries()
        }
        if let sel = selection, !meetings.contains(where: { $0.id == sel && !$0.isArchived }) { selection = visibleMeetings.first?.id }
        if !failed.isEmpty { errorMessage = String(localized: "以下会议没能删除：\n\(failed.joined(separator: "\n"))") }
    }

    // MARK: - onboarding & startup connectivity
    /// Set only after the onboarding connection test succeeds. Until then every launch restarts onboarding from step 0.
    @Published var onboardingDone = UserDefaults.standard.bool(forKey: "onboardingCompleted")
    /// nil = fine (or not checked yet). Non-nil = friendly message shown as a banner.
    @Published var connectivityIssue: String?
    @Published var connectivityDiagnosis: ConnectionDiagnosis?
    @Published var checkingConnectivity = false
    private var recheckTask: Task<Void, Never>?

    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return v.map { "v\($0)" } ?? String(localized: "开发版")
    }

    /// Fresh start for an unfinished onboarding: forget any half-entered provider choice.
    func resetOnboarding() {
        provider = ProviderSettings(presetID: "", baseURL: "", model: "")
        keyCache = [:]
    }

    /// 自动模式 choice made on the onboarding 「权限与自动模式」 step (applied when onboarding finishes).
    @Published var onboardingAutoMode = true
    /// After onboarding: show the 「10 秒试录」 card in the main window until it is used or dismissed.
    @Published var firstRunTip = UserDefaults.standard.bool(forKey: "firstRunTipPending") {
        didSet { UserDefaults.standard.set(firstRunTip, forKey: "firstRunTipPending") }
    }

    /// A model service is set up (onboarding may be finished without one: recording + transcription only).
    var llmConfigured: Bool { !provider.presetID.isEmpty && URL(string: provider.baseURL)?.scheme != nil && !provider.model.isEmpty }

    /// `skipModel`: 「跳过，先只用录音和转录」 -- finish without a model service; 纠错 / 纪要 wait until one is set up.
    func completeOnboarding(skipModel: Bool = false) {
        let firstTime = UserDefaults.standard.object(forKey: "autoMode") == nil
        if skipModel { resetOnboarding() }
        UserDefaults.standard.set(true, forKey: "onboardingCompleted")
        MeetingLanguage.current = meetingLanguage   // the welcome page's choice is saved even when left as shown
        onboardingDone = true
        connectivityIssue = nil
        if firstTime { firstRunTip = true }
        // New users: 自动模式 as chosen on the 「权限与自动模式」 step (default on). The calendar was asked for there;
        // when it is refused or no Outlook account is set up, the toolbar badge and 设置 →「录音与自动模式」 explain what to do.
        if firstTime {
            autoMode = onboardingAutoMode
            if onboardingAutoMode {
                Task { [weak self] in
                    guard let self else { return }
                    if !CalendarReader.authorized && !CalendarReader.denied { _ = await self.calendar.requestAccess() }
                    await self.autoTick(); self.objectWillChange.send()
                }
            }
        }
    }

    /// Start downloading the default transcription model in the background (onboarding step 1), unless one is
    /// installed or already downloading.
    func startDefaultModelDownload() {
        guard !hasTranscriptionModel, downloads.isEmpty else { return }
        downloadModel(.turbo)
    }

    /// Ping sent on every launch. It carries no meeting content, so it does not need the data-sharing consent.
    func startupCheck() async {
        restartAutoLoop()
        await backfillVendors()
        guard onboardingDone, llmConfigured else { return }   // no model yet: the 「配置大模型」 banner says so
        checkingConnectivity = true
        defer { checkingConnectivity = false }
        do {
            var p = try makeProvider()
            p.timeout = 45
            _ = try await p.complete([ChatMessage(role: "user", content: meetingLanguage.promptLanguage == .en ? "Reply with one word only: OK" : "只回复两个字：收到")])
            connectivityIssue = nil; connectivityDiagnosis = nil
            recheckTask?.cancel(); recheckTask = nil
            serviceRecovered()
        } catch {
            let name = currentPreset?.name ?? String(localized: "大模型服务")
            let d = diagnose(error)
            connectivityDiagnosis = d
            connectivityIssue = String(localized: "暂时连不上「\(name)」：\(d.title)。录音和本地转录不受影响；服务恢复后这条提示会自动消失。")
            scheduleRecheck()
        }
    }

    /// A step failed. Model-service failures (unreachable, model unavailable, HTTP errors) are tagged so they
    /// disappear on their own once the service answers again; a quiet re-check runs meanwhile.
    func stepFailed(_ id: String, _ error: Error) {
        let msg = friendly(error)
        let isService: Bool
        switch error {
        // A timeout is not "the service is down": the service answers the 30-s health check, which would clear
        // the notice and leave the step silently undone (seen on a 1.5-hour meeting). Keep it visible.
        case PipelineError.network(let code, _, _) where code == URLError.Code.timedOut.rawValue: isService = false
        case PipelineError.network, PipelineError.notConnected, PipelineError.http: isService = true
        default: isService = false
        }
        errorMessage = msg
        edit(id) { $0.error = msg; $0.serviceError = isService ? true : nil }
        if isService { scheduleRecheck() }
    }

    /// Notices written before 0.1.12 carry no tag: a friendly model-service message has the
    /// "title / · suggestion / 原因：" shape that transcription notices never have.
    private func isServiceError(_ m: Meeting) -> Bool {
        guard let e = m.error else { return false }
        if m.serviceError == true { return true }
        return e.contains("\n· ") && e.contains("原因：") && (e.contains("模型") || e.contains("服务"))
    }

    var hasServiceErrors: Bool { meetings.contains(where: isServiceError) }

    /// The model service answered: clear every notice it caused (cards, the open alert, failed translations).
    func serviceRecovered() {
        let stale = meetings.filter(isServiceError)
        for m in stale { edit(m.id) { $0.error = nil; $0.serviceError = nil } }
        if let msg = errorMessage, stale.contains(where: { $0.error == msg }) { errorMessage = nil }
        translationErrors = [:]
    }

    /// While the service is down, re-check quietly every 30 s (≈ free when nothing is listening), so the
    /// banner clears by itself once e.g. a local service is restarted. Gives up after ~30 min.
    func scheduleRecheck() {
        guard recheckTask == nil else { return }
        recheckTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.connectivityIssue != nil || self.hasServiceErrors || !self.translationErrors.isEmpty else { break }
                await self.startupCheck()
                if self.connectivityIssue == nil && !self.hasServiceErrors && self.translationErrors.isEmpty { break }
            }
            self?.recheckTask = nil
        }
    }

    // MARK: - whisper model download (kept in the app model so it survives closing Settings / onboarding)
    struct DownloadState { var fraction: Double = 0; var bytes: Int64 = 0; var phase = "下载中" }
    @Published var downloads: [WhisperModel: DownloadState] = [:]
    @Published var downloadMessage: String?
    /// Bumped whenever the installed model set changes so views re-read the disk.
    @Published var modelsRevision = 0
    private var downloaders: [WhisperModel: ModelDownloader] = [:]
    var mirror: ModelMirror {
        get { ModelMirror(rawValue: UserDefaults.standard.string(forKey: "modelMirror") ?? "") ?? .hfMirror }   // 默认国内镜像
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "modelMirror"); objectWillChange.send() }
    }

    var hasTranscriptionModel: Bool { _ = modelsRevision; return transcriber.pickModel() != nil }

    func downloadModel(_ m: WhisperModel) {
        guard downloaders[m] == nil else { return }
        downloadMessage = nil
        downloads[m] = DownloadState()
        let d = ModelDownloader(model: m) { [weak self] e in
            Task { @MainActor in self?.handle(e, for: m) }
        }
        downloaders[m] = d
        d.start(mirror: mirror)
    }

    func cancelDownload(_ m: WhisperModel) { downloaders[m]?.cancel() }

    private func handle(_ e: ModelDownloader.Event, for m: WhisperModel) {
        switch e {
        case .progress(let f, let b): downloads[m] = DownloadState(fraction: f, bytes: b, phase: "下载中")
        case .verifying: downloads[m]?.phase = "校验中"
        case .finished:
            downloads[m] = nil; downloaders[m] = nil; modelsRevision += 1
            downloadMessage = String(localized: "✅ \(m.displayName) 已安装，可以开始转录了。")
        case .failed(let msg): downloads[m] = nil; downloaders[m] = nil; downloadMessage = "❌ \(msg)"
        case .cancelled: downloads[m] = nil; downloaders[m] = nil; downloadMessage = String(localized: "已取消下载。")
        }
    }

    /// Only models EchoWise downloaded itself (in its own folder) can be deleted from the app.
    func deleteModel(_ m: WhisperModel) {
        try? FileManager.default.removeItem(at: AppPaths.models.appendingPathComponent(m.rawValue))
        modelsRevision += 1
    }

    struct ConnectionTest {
        var ok: Bool
        var message: String               // one-line summary
        var diagnosis: ConnectionDiagnosis?
    }

    func diagnose(_ error: Error) -> ConnectionDiagnosis {
        ConnectionDiagnosis.diagnose(error, presetID: provider.presetID, baseURL: provider.baseURL, model: provider.model)
    }

    /// Connection test used by onboarding and Settings. Short timeout so a dead endpoint fails fast.
    func runConnectionTest() async -> ConnectionTest {
        do {
            var p = try makeProvider()
            p.timeout = 45
            p.retries = 0
            // The test sends only a fixed ping (no meeting content), so it does not wait for the data-sharing
            // consent; that is asked the first time real meeting text is sent.
            let t0 = Date()
            let r = try await p.complete([ChatMessage(role: "user", content: meetingLanguage.promptLanguage == .en ? "Reply with one word only: OK" : "只回复两个字：收到")])
            serviceRecovered()
            return ConnectionTest(ok: true, message: String(localized: "连接成功（\(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒），模型回复：\(String(r.prefix(20)))"), diagnosis: nil)
        } catch {
            let d = diagnose(error)
            return ConnectionTest(ok: false, message: d.title, diagnosis: d)
        }
    }

    func testConnection() async -> String {
        let r = await runConnectionTest()
        return r.ok ? "✅ \(r.message)" : "❌ \(r.message)\(r.diagnosis?.suggestions.first.map { "：\($0)" } ?? "")"
    }

    /// Models the configured key can use (OpenAI-compatible GET /models).
    func fetchModels() async -> Result<[ModelInfo], ConnectionDiagnosis> {
        do {
            let ids = try await makeProvider().listModelInfo()
            return ids.isEmpty ? .failure(ConnectionDiagnosis(title: String(localized: "没有获取到模型"), detail: String(localized: "模型列表为空"),
                                                              suggestions: [String(localized: "手动填写模型名，或到服务商文档查看可用模型。")])) : .success(ids)
        } catch { return .failure(diagnose(error)) }
    }

    // MARK: - glossary management
    func saveGlossary() { try? store.saveGlossary(glossary) }

    func exportGlossary() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "EchoWise-词库.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try glossary.exportJSON().write(to: url) } catch { errorMessage = error.localizedDescription }
    }

    func importGlossary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { glossary.merge(try Glossary.importJSON(Data(contentsOf: url))); saveGlossary() }
        catch { errorMessage = String(localized: "词库导入失败：\(error.localizedDescription)") }
    }
}

/// Plays a short clip of the meeting audio around a suspect term ("play this part").
/// The file is decoded once, off the main thread, when the correction sheet opens, so a click plays at once.
@MainActor
final class SnippetPlayer: ObservableObject {
    /// Clip window around the estimated position of the word.
    static let lead = 1.0, tail = 3.0
    @Published private(set) var playingID: UUID?
    @Published private(set) var loading = false
    private var player: AVAudioPlayer?
    private var loadedURL: URL?
    private var stopTask: Task<Void, Never>?

    func preload(_ url: URL) {
        guard loadedURL != url, !loading else { return }
        loading = true
        Task.detached(priority: .userInitiated) {
            let p = try? AVAudioPlayer(contentsOf: url)
            p?.prepareToPlay()
            await MainActor.run {
                self.player = p; self.loadedURL = url; self.loading = false
            }
        }
    }

    func toggle(_ id: UUID, url: URL, at t: Double) {
        if playingID == id { stop(); return }
        if loadedURL != url || player == nil {
            preload(url)
            // Play as soon as the decode finishes.
            stopTask?.cancel()
            stopTask = Task { [weak self] in
                while let self, self.loading { try? await Task.sleep(nanoseconds: 50_000_000) }
                guard !Task.isCancelled else { return }
                self?.start(id, at: t)
            }
            playingID = id
            return
        }
        start(id, at: t)
    }

    private func start(_ id: UUID, at t: Double) {
        stopTask?.cancel()
        guard let player else { playingID = nil; return }
        player.stop()
        player.currentTime = max(0, t - Self.lead)
        player.play()
        playingID = id
        let length = (t - player.currentTime) + Self.tail
        stopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(length * 1e9))
            // A cancelled sleep returns early: never stop the NEXT clip the user just started.
            guard !Task.isCancelled else { return }
            self?.player?.stop(); self?.playingID = nil
        }
    }

    func stop() {
        stopTask?.cancel()
        player?.stop()
        playingID = nil
    }
}
