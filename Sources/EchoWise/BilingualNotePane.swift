import EchoWiseCore
import SwiftUI

/// A note tab with a 中文 / English switch on top. The original language shows the generated note; the
/// other one is translated by the model the first time it is opened (running state, errors with advice,
/// 重新翻译), then cached. Preview, selection, 复制全文 and 打开文件 behave exactly like the original.
struct BilingualNotePane: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let kind: NoteKind
    let original: AsyncDocumentPane     // the existing pane for the original-language note
    /// Chosen in the 中文 / English switch on the tab row (MeetingDetailView); nil = the original language.
    let lang: NoteLanguage?

    var body: some View {
        let orig = model.originalLanguage(meeting)
        let current = lang ?? orig
        let hasNote = FileManager.default.fileExists(atPath: model.noteURL(meeting, kind).path)
        VStack(spacing: 8) {
            if hasNote, current != orig {
                HStack(spacing: 10) {
                    Text("由大模型依据\(orig.label)原文翻译").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.translating[key(current)] == nil, hasTranslation(current) {
                        Button { model.translate(meeting, kind, to: current) } label: { Label("重新翻译", systemImage: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                    }
                }
            }
            if !hasNote || current == orig {
                original
            } else if let started = model.translating[key(current)] {
                running(started, current)
            } else if FileManager.default.fileExists(atPath: model.translationURL(meeting, kind, current).path) {
                AsyncDocumentPane(url: model.translationURL(meeting, kind, current),
                                  fileURL: model.publishedTranslationURL(meeting, kind, current), emptyTitle: "", emptyHint: "", rich: true)
                    .id("\(kind.rawValue)-\(current.rawValue)")
            } else if let err = model.translationErrors[key(current)] {
                failed(err, current)
            } else {
                running(Date(), current).onAppear { ensure(current) }
            }
        }
    }

    private func key(_ l: NoteLanguage) -> String { model.translationKey(meeting, kind, l) }
    private func hasTranslation(_ l: NoteLanguage) -> Bool { FileManager.default.fileExists(atPath: model.translationURL(meeting, kind, l).path) }
    private func ensure(_ l: NoteLanguage) {
        if !hasTranslation(l), model.translating[key(l)] == nil { model.translate(meeting, kind, to: l) }
    }

    private func running(_ started: Date, _ l: NoteLanguage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在生成\(l.label)版… \(Int(ctx.date.timeIntervalSince(started)))s").font(.callout.bold())
                        .foregroundStyle(Color.accentColor).monospacedDigit()
                }
            }
            ThinkingPlaceholder(phase: String(localized: "大模型正在依据原文翻译，保留卡片、徽章和表格"))
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.05)))
        .overlay { RunningBorder(cornerRadius: 8) }
    }

    private func failed(_ err: String, _ l: NoteLanguage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(l.label)版生成失败", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text(err).textSelection(.enabled).font(.callout)
            Button { model.translate(meeting, kind, to: l) } label: { Label("重试", systemImage: "arrow.clockwise") }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.6)))
    }
}
