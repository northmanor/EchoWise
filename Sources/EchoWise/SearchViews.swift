import EchoWiseCore
import SwiftUI

struct SearchQuery: Identifiable { let id = UUID(); let text: String }

/// 搜索结果: meetings whose notes match, most relevant first. Clicking one opens its full notes.
struct SearchResultsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var query: String
    @State private var hits: [NoteSearch.Hit]?
    @State private var running: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("关键词（中英文都可以，可输入多个，用空格分开）", text: $query)
                    .textFieldStyle(.roundedBorder).onSubmit { run() }
                Button("搜索") { run() }.disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            Group {
                if let hits {
                    if hits.isEmpty {
                        ContentUnavailableView("没有找到相关会议", systemImage: "doc.text.magnifyingglass",
                                               description: Text("在会议纪要完整版（没有完整版时用精要）和它的中英文翻译里查找，换个说法或少输几个词试试。"))
                    } else {
                        List {
                            Section {
                                ForEach(hits) { h in
                                    if let m = model.meetings.first(where: { $0.id == h.id }) { row(m, h) }
                                }
                            } header: {
                                Text("找到 \(hits.count) 场会议，按相关度排列").font(.caption)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) { ProgressView(); Text("正在搜索本机的会议纪要…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 760, height: 560)
        .onAppear { run() }
    }

    private func run() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        hits = nil
        running?.cancel()
        running = Task { let r = await model.searchNotes(q); if !Task.isCancelled { hits = r } }
    }

    private func row(_ m: Meeting, _ h: NoteSearch.Hit) -> some View {
        Button {
            model.openFromSearch(m.id)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    OriginTag(auto: m.autoRecorded == true)
                    Text(m.title).font(.headline).lineLimit(1)
                    Spacer()
                    RelevanceBar(score: h.score, top: hits?.first?.score ?? h.score)
                }
                HStack(spacing: 10) {
                    Text(m.minuteString).monospacedDigit()
                    Text("时长 \(formatDurationCN(m.duration))")
                    Text(model.projectName(m.projectPath ?? "")).lineLimit(1)
                }.font(.caption).foregroundStyle(.secondary)
                Text(highlighted(h.snippet, h.matched)).font(.callout).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开这场会议的\(NSLocalizedString(model.noteTab(for: m), comment: ""))")
    }

    private func highlighted(_ s: String, _ words: [String]) -> AttributedString {
        var a = AttributedString(s)
        for w in Set(words.map { $0.lowercased() }) where !w.isEmpty {
            var from = s.startIndex
            while let r = s.range(of: w, options: [.caseInsensitive, .widthInsensitive], range: from..<s.endIndex) {
                if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                    a[lo..<hi].backgroundColor = Color.yellow.opacity(0.45)
                    a[lo..<hi].inlinePresentationIntent = .stronglyEmphasized
                }
                from = r.upperBound
            }
        }
        return a
    }
}

/// Five small bars: how this result compares with the best one.
struct RelevanceBar: View {
    let score: Double
    let top: Double
    var body: some View {
        let n = max(1, min(5, Int((score / max(top, 0.01) * 5).rounded())))
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1).fill(i < n ? Color.accentColor : Color.secondary.opacity(0.25)).frame(width: 4, height: 10)
            }
        }.help("相关度")
    }
}
