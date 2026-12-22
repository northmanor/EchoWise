import AppKit
import EchoWiseCore
import SwiftUI

/// Renders Markdown notes natively: headings, lists, task items, quotes, code, tables, rules,
/// with inline bold / italic / code / links. Plain transcripts render as readable paragraphs.
struct MarkdownView: View {
    let text: String
    /// Words to tint (e.g. the 「[识别异常]」 marker) so problems stand out in transcripts.
    var highlights: [String] = [RepetitionGuard.marker]
    /// Blocks parsed in the background by DocumentLoader (skips re-parsing a long document on the main thread).
    var preparsed: [MDBlock]? = nil
    /// Long documents: build rows lazily as they scroll into view.
    var lazy = false
    /// Body text size (聊天 uses the size set in 设置 → 纪要默认 → 显示).
    var baseSize: CGFloat = 14
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let blocks = preparsed ?? MarkdownBlocks.parse(NoteHTML.prepareForNative(text, dark: scheme == .dark))
        Group {
            if lazy {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: MDBlock) -> some View {
        switch b {
        case .heading(let level, let t):
            let (size, weight): (CGFloat, Font.Weight) = level == 1 ? (baseSize + 10, .bold) : level == 2 ? (baseSize + 5, .semibold) : (baseSize + 2, .semibold)
            inline(t, size: size, weight: weight)
                .font(.system(size: size, weight: weight))
                .padding(.top, level <= 2 ? 8 : 4)
            if level <= 2 { Divider() }
        case .paragraph(let t):
            inline(t).font(.system(size: baseSize)).lineSpacing(5)
        case .bullet(let indent, let t, let checked):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let c = checked {
                    Image(systemName: c ? "checkmark.square.fill" : "square").foregroundStyle(c ? Color.green : Color.secondary)
                } else {
                    Text(indent == 0 ? "•" : "◦").foregroundStyle(.secondary)
                }
                inline(t).font(.system(size: baseSize)).lineSpacing(4)
            }.padding(.leading, CGFloat(indent) * 20)
        case .numbered(let indent, let n, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n).monospacedDigit().foregroundStyle(.secondary)
                inline(t).font(.system(size: baseSize)).lineSpacing(4)
            }.padding(.leading, CGFloat(indent) * 20)
        case .quote(let t):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.6)).frame(width: 4)
                inline(t).font(.system(size: baseSize)).foregroundStyle(.secondary).lineSpacing(4)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let t):
            Text(t).font(.system(.callout, design: .monospaced))
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
        case .table(let header, let rows):
            table(header, rows)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(header.indices, id: \.self) { c in
                    inline(header[c], size: baseSize - 1, weight: .semibold).font(.system(size: baseSize - 1, weight: .semibold)).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.12))
                }
            }
            ForEach(rows.indices, id: \.self) { r in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(rows[r].indices, id: \.self) { c in
                        inline(rows[r][c], size: baseSize - 1).font(.system(size: baseSize - 1)).padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(r % 2 == 1 ? Color(nsColor: .quaternaryLabelColor).opacity(0.12) : Color.clear)
                    }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// Inline Markdown -> styled Text. Inline HTML color / size (`<span style>`, `<font>`, `<mark>`, `==高亮==` …)
    /// is applied on top; highlight markers are tinted orange. `size` / `weight` are the block's own font.
    private func inline(_ s: String, size given: CGFloat? = nil, weight: Font.Weight = .regular) -> Text {
        let size = given ?? baseSize
        let (marked, styles) = InlineHTML.mayContainMarkup(s) ? InlineHTML.mark(s) : (s, [])
        var a = (try? AttributedString(markdown: marked, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(marked)
        if !styles.isEmpty { a = applyStyles(a, styles, size: size, weight: weight) }
        for h in highlights {
            var start = a.startIndex
            while let r = a[start...].range(of: h) {
                a[r].foregroundColor = .orange
                a[r].inlinePresentationIntent = .stronglyEmphasized
                start = r.upperBound
            }
        }
        return Text(a)
    }

    /// Walk the parsed text, apply style i between open marker i and its close marker, drop the markers.
    private func applyStyles(_ a: AttributedString, _ styles: [InlineStyle], size: CGFloat, weight: Font.Weight) -> AttributedString {
        var out = AttributedString()
        var stack: [InlineStyle] = []
        let chars = a.characters
        var runStart = chars.startIndex
        func flush(_ end: AttributedString.Index) {
            guard runStart < end else { return }
            var piece = AttributedString(a[runStart..<end])
            if let st = stack.last { style(&piece, st, size: size, weight: weight) }
            out.append(piece)
        }
        var i = chars.startIndex
        while i < chars.endIndex {
            let c = chars[i], next = chars.index(after: i)
            if let k = InlineHTML.isOpen(c) {
                flush(i)
                stack.append((k < styles.count ? styles[k] : InlineStyle()).merged(over: stack.last ?? InlineStyle()))
                runStart = next
            } else if c == InlineHTML.close {
                flush(i)
                if !stack.isEmpty { stack.removeLast() }
                runStart = next
            }
            i = next
        }
        flush(chars.endIndex)
        return out
    }

    private func style(_ p: inout AttributedString, _ st: InlineStyle, size: CGFloat, weight: Font.Weight) {
        func color(_ c: RGBA) -> Color { Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) }
        if let c = st.color {
            // Near-black / near-white text would vanish on the opposite theme: fall back to the normal text color.
            let invisible = scheme == .dark ? c.luminance < 0.04 : c.luminance > 0.9
            if !invisible || st.background != nil { p.foregroundColor = color(c) }
        }
        if let bg = st.background {
            p.backgroundColor = color(bg)
            if st.color == nil { p.foregroundColor = bg.luminance > 0.45 ? .black : .white }   // stay readable on the fill
        }
        if st.size(base: Double(size)) != nil || st.bold || st.italic {
            var f = Font.system(size: CGFloat(st.size(base: Double(size)) ?? Double(size)), weight: st.bold ? .bold : weight)
            if st.italic { f = f.italic() }
            p.font = f
        }
        if st.underline { p.underlineStyle = .single }
        if st.strike { p.strikethroughStyle = .single }
    }
}

/// The content area under the tabs: rendered preview or raw source, copy, open the file.
struct DocumentPane: View {
    let text: String?
    let fileURL: URL?
    let emptyTitle: String
    let emptyHint: String
    var emptyAction: (title: String, run: () -> Void)?
    /// Markdown notes: rich web preview (free selection keeps formatting) and rich 「复制全文」.
    var rich = false
    /// Parsed blocks from DocumentLoader, when the text was loaded in the background.
    var preparsed: [MDBlock]? = nil
    /// 编辑 (所见即所得) for 完整版 / 精要.
    var onEdit: (() -> Void)? = nil
    @AppStorage("showSource") private var showSource = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 12) {
                    Picker("", selection: $showSource) {
                        Text("预览").tag(false); Text("源文本").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
                    Text("\(text.count) 字").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if rich && !showSource {
                        Text("可直接选中任意内容 ⌘C 复制（保留格式）").font(.caption).foregroundStyle(.tertiary)
                    }
                    if let onEdit {
                        Button { showSource = false; onEdit() } label: { Label("编辑", systemImage: "pencil") }
                            .help("直接在纪要上修改（所见即所得），改动自动保存")
                    }
                    Button {
                        if rich && !showSource { RichClipboard.copy(markdown: text) }
                        else { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(rich ? Provenance.strip(text) : text, forType: .string) }
                        copied = true
                    } label: { Label(copied ? "已复制" : (rich && !showSource ? "复制全文（带格式）" : "复制全文"), systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .help(rich && !showSource ? "粘贴到 Outlook / Word 时保留标题、颜色、表格；只认文字的地方粘贴为干净的纯文本" : "")
                    if let u = fileURL, FileManager.default.fileExists(atPath: u.path) {
                        Button { NSWorkspace.shared.open(u) } label: { Label("用默认程序打开", systemImage: "arrow.up.forward.app") }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Image(systemName: "folder") }.help("在访达中显示")
                    }
                }
                .buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                if rich && !showSource {
                    RichNoteView(markdown: text)
                } else {
                    // Transcripts and 「源文本」: native text view, fast even for a 2-hour meeting.
                    PlainTextView(text: text, monospaced: showSource)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onChange(of: text) { _, _ in copied = false }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 36)).foregroundStyle(.tertiary)
                    Text(emptyTitle).font(.headline)
                    Text(emptyHint).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if let a = emptyAction { Button(a.title, action: a.run).padding(.top, 4) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }
}
