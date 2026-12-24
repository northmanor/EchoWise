import SwiftUI
import UserNotifications
import EchoWiseCore

/// 转录语言: before every transcription (the first one and each 重新转录) you confirm what is spoken in the meeting.
/// The choice is preselected from this meeting's last choice, else the on-device detection, else 设置 → 转录.
struct LanguageAsk: Identifiable, Equatable {
    let id: String              // meeting id
    var choice: NoteLanguage
    var detecting = true
    var detected: LanguageDetection.Result?
    /// Another meeting is being transcribed: no detection (two whisper processes would need 5 GB+ of memory).
    var skippedBusy = false
    /// Started by an automatic chain (自动模式 / 一键录音 / 导入后自动执行) rather than a button you pressed.
    var automatic: Bool
    /// Automatic chains only: when the transcription starts by itself with `choice` if nobody answers
    /// (nil = waits for you: a manual transcription, or you changed the choice yourself).
    var autoStartAt: Date?
}

/// How long an automatic chain waits for you on the 转录语言 sheet before it goes on with the preselected language.
let languageAutoStartDelay: TimeInterval = 30

extension AppModel {
    /// Notes / prompts language for a meeting: the language confirmed for its transcript, else 设置 → 转录, else the text.
    func language(of m: Meeting, text: String) -> NoteLanguage {
        m.transcriptLanguage ?? meetingLanguage.noteLanguage(for: text)
    }

    /// Open the 转录语言 sheet (one meeting at a time; later ones wait in line) and detect the language on this Mac.
    func askTranscriptLanguage(_ m: Meeting) {
        let ask = LanguageAsk(id: m.id, choice: MeetingLanguage.preselect(meeting: m.transcriptLanguage, detected: nil, default: meetingLanguage),
                              automatic: autoChain.contains(m.id) || m.autoRecorded == true || m.transcribeOnly == true)
        if languageAsk == nil { present(ask, audio: m.audioURL) }
        else if languageAsk?.id != m.id, !languageQueue.contains(where: { $0.id == m.id }) {
            languageQueue.append(ask)
            busy[m.id] = busy[m.id] ?? "等待确认转录语言"
        }
        // An automatic chain usually finishes while you are away from the Mac: say that it goes on by itself.
        if ask.automatic { notifyLanguageAsk(m.title) }
    }

    private func notifyLanguageAsk(_ title: String) {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "EchoWise：即将开始转录")
        c.body = String(localized: "「\(title)」录音已就绪。可在 EchoWise 里确认会议语言；没有操作时，\(Int(languageAutoStartDelay)) 秒后按预选的语言自动开始转录。")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    private func present(_ ask: LanguageAsk, audio: URL) {
        languageAsk = ask
        busy[ask.id] = busy[ask.id] ?? "等待确认转录语言"
        let id = ask.id, keep = ask.choice, fromMeeting = meetings.first { $0.id == id }?.transcriptLanguage
        let t = transcriber
        languageDetectTask?.cancel()
        languageAutoTask?.cancel(); languageAutoTask = nil
        if ask.automatic { scheduleLanguageAutoStart(id) }
        // whisper holds 2-3 GB while it runs: with another meeting transcribing right now, skip the detection.
        if runs.values.contains(where: { $0.step == .transcribe }) {
            languageAsk?.detecting = false; languageAsk?.skippedBusy = true; return
        }
        languageDetectTask = Task { [weak self] in
            let r = await t.detectLanguage(audio: audio)
            guard let self, !Task.isCancelled, self.languageAsk?.id == id else { return }
            self.languageAsk?.detecting = false
            self.languageAsk?.detected = r
            // Detection only moves the preselection while you have not touched it, and never over this meeting's own choice.
            if self.languageAsk?.choice == keep, fromMeeting == nil {
                self.languageAsk?.choice = MeetingLanguage.preselect(meeting: nil, detected: r, default: self.meetingLanguage)
            }
        }
    }

    /// Automatic chains must not stall while you are away: once the on-device detection is done (at most ~60 s),
    /// wait `languageAutoStartDelay` more seconds, then start with the preselected language.
    private func scheduleLanguageAutoStart(_ id: String) {
        languageAutoTask = Task { [weak self] in
            for _ in 0..<120 {
                guard let self, !Task.isCancelled, self.languageAsk?.id == id else { return }
                if self.languageAsk?.detecting == false { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard let self, !Task.isCancelled, self.languageAsk?.id == id else { return }
            self.languageAsk?.autoStartAt = Date().addingTimeInterval(languageAutoStartDelay)
            try? await Task.sleep(nanoseconds: UInt64(languageAutoStartDelay * 1_000_000_000))
            guard !Task.isCancelled, let ask = self.languageAsk, ask.id == id, ask.autoStartAt != nil else { return }
            self.confirmTranscriptLanguage(ask.choice)
        }
    }

    /// You changed the language on the sheet yourself: from now on it waits for 开始转录.
    func chooseTranscriptLanguage(_ language: NoteLanguage) {
        guard languageAsk != nil, languageAsk?.choice != language else { return }
        languageAsk?.choice = language
        languageAsk?.autoStartAt = nil
        languageAutoTask?.cancel(); languageAutoTask = nil
    }

    func confirmTranscriptLanguage(_ language: NoteLanguage) {
        guard let ask = languageAsk else { return }
        languageDetectTask?.cancel(); languageDetectTask = nil
        languageAutoTask?.cancel(); languageAutoTask = nil
        languageAsk = nil
        if busy[ask.id] == "等待确认转录语言" { busy[ask.id] = nil }
        if let m = meetings.first(where: { $0.id == ask.id }) { startTranscription(m, language: language) }
        nextLanguageAsk()
    }

    /// 稍后再转录: nothing runs for this meeting (an automatic chain stops here); 转录 can be pressed any time.
    func cancelTranscriptLanguage() {
        guard let ask = languageAsk else { return }
        languageDetectTask?.cancel(); languageDetectTask = nil
        languageAutoTask?.cancel(); languageAutoTask = nil
        languageAsk = nil
        if busy[ask.id] == "等待确认转录语言" { busy[ask.id] = nil }
        autoChain.remove(ask.id); chainUntil[ask.id] = nil
        if ask.automatic {
            edit(ask.id) { $0.error = String(localized: "提示：还没有转录。确认会议语言后点「开始转录」即可。") }
        }
        nextLanguageAsk()
    }

    private func nextLanguageAsk() {
        while !languageQueue.isEmpty {
            let next = languageQueue.removeFirst()
            if let m = meetings.first(where: { $0.id == next.id }), runs[m.id] == nil { present(next, audio: m.audioURL); return }
        }
    }
}

struct TranscriptLanguageSheet: View {
    @EnvironmentObject var model: AppModel
    let ask: LanguageAsk
    @State private var choice: NoteLanguage

    init(ask: LanguageAsk) { self.ask = ask; _choice = State(initialValue: ask.choice) }

    var body: some View {
        let title = model.meetings.first { $0.id == ask.id }?.title ?? ""
        VStack(alignment: .leading, spacing: 14) {
            Label("确认转录语言", systemImage: "waveform.badge.mic").font(.title3.bold())
            Text("「\(title)」主要说的是哪种语言？转录在这台 Mac 上完成，生成的纪要也用这种语言。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("会议主要语言", selection: $choice) {
                Text("中文").tag(NoteLanguage.zh)
                Text("English").tag(NoteLanguage.en)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            .onChange(of: choice) { _, new in model.chooseTranscriptLanguage(new) }
            detectionLine.font(.callout)
            if let at = ask.autoStartAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = max(0, Int(at.timeIntervalSince(ctx.date).rounded(.up)))
                    Label(String(localized: "自动流程：\(left) 秒后按「\(choice.label)」自动开始转录。改选语言后会等你点「开始转录」。"),
                          systemImage: "timer")
                        .font(.callout).foregroundStyle(Color.accentColor)
                }
            } else if ask.automatic, ask.detecting {
                Text("自动流程：识别完成后倒计时 \(Int(languageAutoStartDelay)) 秒，无人操作就按预选的语言自动开始转录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("中文会议里夹杂的英文词照常识别。选错了也没关系：之后可以点「重新转录」换一种语言。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("稍后再转录") { model.cancelTranscriptLanguage() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("开始转录") { model.confirmTranscriptLanguage(choice) }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onChange(of: ask) { old, new in if new.choice != old.choice, new.choice != choice { choice = new.choice } }
    }

    @ViewBuilder private var detectionLine: some View {
        if ask.detecting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在本机识别录音的语言…").foregroundStyle(.secondary)
            }
        } else if ask.skippedBusy {
            Label("另一场会议正在转录，这次没有自动识别语言，请自己选择", systemImage: "info.circle").foregroundStyle(.secondary)
        } else if let d = ask.detected {
            let pct = Int((d.probability * 100).rounded())
            if let l = d.language {
                Label(d.probability >= LanguageDetection.preselectConfidence
                      ? String(localized: "本机识别：\(l.label)（把握 \(pct)%）")
                      : String(localized: "本机识别：可能是\(l.label)（把握 \(pct)%，不太确定，请自己确认）"),
                      systemImage: "checkmark.seal")
                    .foregroundStyle(d.probability >= LanguageDetection.preselectConfidence ? Color.green : Color.orange)
            } else {
                Label(String(localized: "本机识别：听起来不是中文或英文（\(d.code)），请选更接近的一种"), systemImage: "questionmark.circle")
                    .foregroundStyle(.orange)
            }
        } else {
            Label("没能自动识别语言（录音太短或几乎没有说话），请自己选择", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

/// Shows the 转录语言 sheet (after a 纠错 popup that is already open). Closed only by its own buttons, so closing
/// one meeting's confirmation never cancels the next one's.
struct TranscriptLanguageSheetModifier: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { model.pendingSuspects == nil ? model.languageAsk : nil }, set: { _ in })) { ask in
            TranscriptLanguageSheet(ask: ask).environmentObject(model).interactiveDismissDisabled()
        }
    }
}
