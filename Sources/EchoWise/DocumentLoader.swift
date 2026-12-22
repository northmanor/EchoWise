import EchoWiseCore
import SwiftUI

/// Loads a (possibly very long) transcript / note off the main thread with real progress:
/// reading the file in chunks (0-70 %), then parsing it into blocks (70-100 %, chunk by chunk).
@MainActor
final class DocumentLoader: ObservableObject {
    @Published var progress: Double = 0
    @Published var text: String?
    @Published var blocks: [MDBlock]?
    @Published var done = false
    private var task: Task<Void, Never>?
    private var loadedKey = ""

    func load(_ url: URL, key: String, dark: Bool) {
        guard key != loadedKey else { return }
        loadedKey = key; task?.cancel()
        progress = 0; text = nil; blocks = nil; done = false
        guard FileManager.default.fileExists(atPath: url.path) else { done = true; return }
        let report: @Sendable (Double) -> Void = { [weak self] p in
            Task { @MainActor in if let self, self.loadedKey == key { self.progress = p } }
        }
        let complete: @Sendable (String?, [MDBlock]?) -> Void = { [weak self] text, blocks in
            Task { @MainActor in self?.finish(key, text, blocks) }
        }
        task = Task.detached(priority: .userInitiated) {
            guard let h = try? FileHandle(forReadingFrom: url) else { complete(nil, nil); return }
            let total = max(1, ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 1)
            var data = Data()
            while let chunk = try? h.read(upToCount: 256 * 1024), !chunk.isEmpty {
                if Task.isCancelled { return }
                data.append(chunk)
                report(Double(data.count) / Double(total))
            }
            try? h.close()
            // Plain text only: transcripts render in a native text view and notes in the web view,
            // both lay out on their own, so no Markdown pre-parse here (it built one giant block for
            // transcripts with no blank lines and froze the main thread).
            complete(String(decoding: data, as: UTF8.self), nil)
        }
    }

    private func finish(_ key: String, _ s: String?, _ b: [MDBlock]?) {
        guard key == loadedKey else { return }
        text = s; blocks = b; progress = 1; done = true
    }

    /// Split at blank lines roughly every 400 lines, never inside a ``` fence or a table.
    nonisolated static func chunks(_ s: String) -> [String] {
        let lines = s.components(separatedBy: "\n")
        guard lines.count > 600 else { return [s] }
        var out: [String] = [], cur: [String] = [], inFence = false
        for l in lines {
            if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle() }
            cur.append(l)
            if cur.count >= 400, !inFence, l.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur.joined(separator: "\n")); cur = [] }
        }
        if !cur.isEmpty { out.append(cur.joined(separator: "\n")) }
        return out
    }
}

/// "正在加载 63%" with a real progress bar, shown while a document loads.
struct LoadingProgressView: View {
    let progress: Double
    var label = "正在加载内容"
    var body: some View {
        VStack(spacing: 10) {
            ProgressView(value: progress).progressViewStyle(.linear).frame(width: 280).tint(.accentColor)
            Text("\(uiBusyLabel(label)) \(Int((progress * 100).rounded()))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// DocumentPane that loads its file in the background with a visible percentage.
struct AsyncDocumentPane: View {
    let url: URL
    let fileURL: URL?
    let emptyTitle: String
    let emptyHint: String
    var emptyAction: (title: String, run: () -> Void)?
    var rich = false
    var onEdit: (() -> Void)? = nil
    @StateObject private var loader = DocumentLoader()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(mtime)|\(scheme == .dark)"
        Group {
            if loader.done {
                DocumentPane(text: loader.text, fileURL: fileURL, emptyTitle: emptyTitle, emptyHint: emptyHint,
                             emptyAction: emptyAction, rich: rich, preparsed: loader.blocks, onEdit: onEdit)
            } else {
                // Rich notes still have to be laid out after loading: loading is the first half, layout the second.
                LoadingProgressView(progress: rich ? loader.progress * 0.5 : loader.progress)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            }
        }
        .onAppear { loader.load(url, key: key, dark: scheme == .dark) }
        .onChange(of: key) { _, k in loader.load(url, key: k, dark: scheme == .dark) }
    }
}
