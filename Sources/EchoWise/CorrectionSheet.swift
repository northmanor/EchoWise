import EchoWiseCore
import SwiftUI

/// The correction popup: one question per (possibly merged) suspicious term, all answered in one sheet.
/// With `review` set it is the 复核 after 自动纠错: the low-confidence terms come first (default: keep as
/// transcribed, which was the automatic result), the auto-applied ones follow (default: the applied suggestion).
struct CorrectionSheet: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let items: [Suspect]
    var review: ReviewQueue? = nil
    @StateObject private var player = SnippetPlayer()
    @State private var answers: [UUID: Answer] = [:]
    @State private var pack = Glossary.defaultPack
    @State private var newPack = ""
    @State private var segments: [TranscriptSegment] = []
    @State private var showAuto = false

    private var autoApplied: [UUID: String] { review?.autoApplied ?? [:] }
    private var lowItems: [Suspect] { items.filter { autoApplied[$0.id] == nil } }
    private var autoItems: [Suspect] { items.filter { autoApplied[$0.id] != nil } }
    /// Items whose answer would be written: in review, an untouched answer equal to the automatic result counts too
    /// (confirming it is what teaches the glossary), unless the person chose to skip.
    private var shown: [Suspect] { review == nil ? items : lowItems + (showAuto ? autoItems : []) }

    struct Answer: Equatable {
        enum Choice: Hashable { case suggestion(String), keep, custom, skip }
        var choice: Choice
        var custom = ""
        var remember = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in question(i + 1, s) }
                    if review != nil && !autoItems.isEmpty {
                        Button(showAuto ? "收起已自动采纳的 \(autoItems.count) 处" : "也看看已自动采纳的 \(autoItems.count) 处（把握高，可改）") {
                            withAnimation { showAuto.toggle() }
                        }.buttonStyle(.link)
                    }
                }.padding(16)
            }
            Divider()
            footer
        }
        .frame(minWidth: 720, minHeight: 560)
        .onDisappear { player.stop() }
        .onAppear {
            player.preload(meeting.audioURL)
            segments = SRT.parse(readTextLossy(meeting.srtURL) ?? "")
            for s in items where answers[s.id] == nil {
                if review != nil {
                    // 复核: start from what the automatic pass did, so 「确认」 changes nothing you did not touch.
                    // Low-confidence terms start as 「暂不确认」: only answers you actually give are learned.
                    let c: Answer.Choice = autoApplied[s.id].map { .suggestion($0) } ?? .skip
                    answers[s.id] = Answer(choice: c, remember: false)
                    continue
                }
                // Pre-select only high-confidence suggestions; everything else defaults to "skip this time".
                let c: Answer.Choice = (s.confidence == "high" ? s.suggestions.first.map { .suggestion($0.text) } : nil) ?? .skip
                answers[s.id] = Answer(choice: c)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if review != nil {
                Text("复核纠错：\(lowItems.count) 个把握低的词等你确认").font(.title2.bold())
                Text(String(localized: "「\(meeting.title)」已自动纠错并继续了后续步骤。下面的词模型没有把握，暂时保持原样：确认、选建议或自己输入正确写法。")
                     + String(localized: "勾选「记住」的结果会写进纠错词库，以后同样的识别错误会直接改正，模型也会参考它们，需要你改的会越来越少。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("本次发现 \(items.count) 个需要确认的词").font(.title2.bold())
                Text("「\(meeting.title)」· 已在词库里有结论的词不会再出现。高把握建议已预选，其余默认“本次跳过”。")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("记住到词库：")
                Picker("", selection: $pack) {
                    ForEach(model.glossary.packs.map(\.name) + (newPack.isEmpty ? [] : [newPack]), id: \.self) { Text($0).tag($0) }
                }.frame(width: 160).labelsHidden()
                TextField("新建词库名", text: $newPack).frame(width: 140)
                Button("新建") { if !newPack.isEmpty { pack = newPack } }.disabled(newPack.isEmpty)
            }.padding(.top, 4)
        }.padding(16)
    }

    private func question(_ n: Int, _ s: Suspect) -> some View {
        let reviewing = review != nil
        let binding = Binding(get: { answers[s.id] ?? Answer(choice: .skip) }, set: { new in
            var a = new
            // 复核: picking an answer is the confirmation, so it is remembered unless you untick it.
            if reviewing, a.choice != answers[s.id]?.choice { a.remember = a.choice != .skip }
            answers[s.id] = a
        })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(n).").foregroundStyle(.secondary)
                Text(s.terms.map { "「\($0)」" }.joined(separator: " / ")).font(.headline)
                Text("出现 \(s.occurrences) 次 · \(StoredLabel.display(s.kind))").font(.caption).foregroundStyle(.secondary)
                if let a = autoApplied[s.id] {
                    Text("已自动改为「\(a)」").font(.caption.bold()).foregroundStyle(.green)
                }
                Spacer()
                confidenceBadge(s.confidence)
                // Re-estimate from the transcript so items detected by older versions also start at the word.
                if let t = SuspectFilter.estimateTime(of: s.primary, in: segments) ?? s.audioStart {
                    let playing = player.playingID == s.id
                    Button { player.toggle(s.id, url: meeting.audioURL, at: t) } label: {
                        HStack(spacing: 4) {
                            if playing && player.loading { ProgressView().controlSize(.mini) }
                            else { Image(systemName: playing ? "stop.circle.fill" : "play.circle") }
                            Text(playing ? (player.loading ? "加载中…" : "停止") : "播放这一段")
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(playing ? Color.accentColor : Color.primary)
                    .help("播放该词前后约 \(Int(SnippetPlayer.lead + SnippetPlayer.tail)) 秒（\(formatDuration(t))）")
                }
            }
            if !s.context.isEmpty { Text("上下文：…\(s.context)…").font(.callout).foregroundStyle(.secondary) }
            Picker("", selection: binding.choice) {
                ForEach(s.suggestions, id: \.text) { sug in
                    Text(sug.reason.isEmpty ? String(localized: "改为「\(sug.text)」") : String(localized: "改为「\(sug.text)」") + " — \(sug.reason)").tag(Answer.Choice.suggestion(sug.text))
                }
                Text(s.terms.count > 1 ? "保持各自原样（识别正确）" : "保持原样「\(s.primary)」（识别正确）").tag(Answer.Choice.keep)
                Text("✍️ 自己输入").tag(Answer.Choice.custom)
                Text(reviewing ? (autoApplied[s.id] == nil ? "暂不确认（保持原样，不写词库）" : "暂不确认（保留自动结果，不写词库）")
                     : "本次跳过（下次再问）").tag(Answer.Choice.skip)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            HStack {
                if binding.wrappedValue.choice == .custom {
                    TextField("正确写法", text: binding.custom).frame(width: 240)
                }
                Spacer()
                Toggle("记住这个决定", isOn: binding.remember).disabled(binding.wrappedValue.choice == .skip)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func confidenceBadge(_ c: String) -> some View {
        let (text, color): (String, Color) = c == "high" ? (String(localized: "把握高"), .green) : c == "low" ? (String(localized: "把握低"), .orange) : (String(localized: "把握中"), .blue)
        return Text(text).font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(color))
    }

    private var footer: some View {
        HStack {
            if let review {
                Button("全部采纳首选建议") {
                    for s in lowItems { if let f = s.suggestions.first { answers[s.id] = Answer(choice: .suggestion(f.text), remember: true) } }
                }.help("把握低的词全部改为模型的第一个建议，并记进词库")
                Button("全部确认原样正确") {
                    for s in lowItems { answers[s.id] = Answer(choice: .keep, remember: true) }
                }.help("这些词识别得没错：记进词库，以后不再询问")
                Spacer()
                Text("\(answers.values.filter { $0.remember && $0.choice != .skip }.count) 个将写入词库").foregroundStyle(.secondary)
                Button("不复核了") { model.discardReview(meeting) }.help("保留自动纠错的结果，删掉这次复核，不写词库")
                Button("稍后") { model.postponeAutoReview() }
                Button("确认") { confirmReview(review) }.keyboardShortcut(.defaultAction)
                    .disabled(answers.values.contains { $0.choice == .custom && $0.custom.trimmingCharacters(in: .whitespaces).isEmpty })
            } else {
                Button("全部采纳 AI 建议") {
                    for s in items { if let f = s.suggestions.first { answers[s.id]?.choice = .suggestion(f.text) } }
                }
                Button("全部本次跳过") { for s in items { answers[s.id]?.choice = .skip } }
                Spacer()
                Text("\(answers.values.filter { $0.choice != .skip }.count) 个将写入词库").foregroundStyle(.secondary)
                Button("稍后再处理") { model.postponeReview() }
                Button("确认并继续") { confirm() }.keyboardShortcut(.defaultAction)
                    .disabled(answers.values.contains { $0.choice == .custom && $0.custom.trimmingCharacters(in: .whitespaces).isEmpty })
            }
        }.padding(16)
    }

    private func records(source: String?) -> [DecisionRecord] {
        var records: [DecisionRecord] = []
        for s in items {
            guard let a = answers[s.id] else { continue }
            let (option, chosen): (DecisionRecord.Option, String?) = switch a.choice {
            case .suggestion(let t): (.suggestion, t)
            case .keep: (.keep, nil)
            case .custom: (.custom, a.custom.trimmingCharacters(in: .whitespaces))
            case .skip: (.skip, nil)
            }
            records += Corrections.records(for: s, option: option, chosen: chosen, remember: a.remember,
                                           pack: pack, meetingID: meeting.id).map { var r = $0; r.source = source; return r }
        }
        return records
    }

    private func confirmReview(_ q: ReviewQueue) {
        model.applyReview(records(source: TermSource.review), queue: q, to: meeting)
    }

    private func confirm() {
        do { try model.applyDecisions(records(source: TermSource.popup), to: meeting) } catch { model.errorMessage = error.localizedDescription }
    }
}
