import AppKit
import EchoWiseCore
import SwiftUI
import WebKit

/// 所见即所得 editing of 会议纪要完整版 / 精要: the note as it looks in the preview, editable in place.
/// Every change is turned back into Markdown and saved automatically (internal note + the published file).
struct NoteEditorPane: View {
    @EnvironmentObject var model: AppModel
    let meeting: Meeting
    let kind: NoteKind
    @State private var markdown: String?
    @State private var webView: WKWebView?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("编辑中", systemImage: "pencil.line").font(.callout.bold()).foregroundStyle(Color.accentColor)
                Group {
                    if let t = model.noteSavedAt { Text("已自动保存 \(t.formatted(date: .omitted, time: .standard))") }
                    else { Text("直接在下方修改，改动会自动保存") }
                }.font(.caption).foregroundStyle(.secondary)
                Spacer()
                ForEach(Self.tools, id: \.cmd) { t in
                    Button { webView?.evaluateJavaScript("document.execCommand('\(t.cmd)')") } label: { Image(systemName: t.icon) }
                        .help(t.help)
                }
                Divider().frame(height: 16)
                Button { finish() } label: { Label("完成编辑", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent).controlSize(.small).keyboardShortcut(.return, modifiers: .command)
            }
            .buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if let md = markdown {
                EditableNoteWebView(markdown: md, onChange: { html in
                    model.autosaveEdit(meeting, kind, body: NoteHTMLReverse.markdown(fromHTML: html))
                }, onFlush: { html in
                    model.autosaveEdit(meeting, kind, body: NoteHTMLReverse.markdown(fromHTML: html), immediately: true)
                }, onReady: { webView = $0 })
            } else {
                LoadingProgressView(progress: 0.3)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.6), lineWidth: 1.5))
        .task {
            let u = model.noteURL(meeting, kind)
            markdown = (try? await offMain { readTextLossy(u) ?? "" }) ?? ""
        }
    }

    static let tools: [(cmd: String, icon: String, help: String)] = [
        ("bold", "bold", String(localized: "加粗（⌘B）")), ("italic", "italic", String(localized: "斜体（⌘I）")), ("underline", "underline", String(localized: "下划线（⌘U）")),
        ("strikeThrough", "strikethrough", String(localized: "删除线")), ("insertUnorderedList", "list.bullet", String(localized: "项目符号列表")),
        ("insertOrderedList", "list.number", String(localized: "编号列表")), ("undo", "arrow.uturn.backward", String(localized: "撤销（⌘Z）")), ("redo", "arrow.uturn.forward", String(localized: "重做（⇧⌘Z）")),
    ]

    private func finish() {
        guard let w = webView else { model.endEditing(); return }
        w.evaluateJavaScript("document.getElementById('ed').innerHTML") { r, _ in
            if let html = r as? String { model.autosaveEdit(meeting, kind, body: NoteHTMLReverse.markdown(fromHTML: html), immediately: true) }
            model.endEditing()
        }
    }
}

/// The editable page. The grey provenance line stays out of the editable area (it is kept and stamped
/// 「手动编辑于 …」 on save). Always light: colours typed here are saved as they look.
struct EditableNoteWebView: NSViewRepresentable {
    let markdown: String
    let onChange: (String) -> Void
    let onFlush: (String) -> Void
    let onReady: (WKWebView) -> Void

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var latest: String?
        var onChange: ((String) -> Void)?
        var onFlush: ((String) -> Void)?
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let html = message.body as? String else { return }
            latest = html
            onChange?(html)
        }
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .linkActivated ? .cancel : .allow)   // clicking a link while editing does nothing
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "edit")
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = context.coordinator
        context.coordinator.onChange = onChange
        context.coordinator.onFlush = onFlush
        w.loadHTMLString(Self.page(markdown), baseURL: nil)
        DispatchQueue.main.async { onReady(w) }
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onFlush = onFlush
    }

    /// Leaving the editor any way (完成编辑, another tab, another meeting) saves the last state at once.
    static func dismantleNSView(_ w: WKWebView, coordinator: Coordinator) {
        if let html = coordinator.latest { coordinator.onFlush?(html) }
        w.configuration.userContentController.removeScriptMessageHandler(forName: "edit")
    }

    static func page(_ md: String) -> String {
        let first = md.components(separatedBy: "\n").first ?? ""
        let prov = Provenance.text(of: first).map(Provenance.display).map {
            $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        } ?? ""
        let body = NoteHTML.fragment(Provenance.strip(md), theme: .light)
        return """
        <html><head><meta charset="utf-8"><meta name="color-scheme" content="light">
        <style>html,body{background:#fff;margin:0}body{padding:16px 28px 60px}.wrap{max-width:860px}
        #ed{outline:none;min-height:300px}#ed:focus{outline:none}.prov{color:#8a8a8a;font-size:12px;margin:0 0 10px 0;user-select:none}
        ::selection{background:#b4d7ff}</style></head>
        <body><div class="wrap">\(prov.isEmpty ? "" : "<p class=\"prov\" contenteditable=\"false\">\(prov)</p>")
        <div id="ed" contenteditable="true" spellcheck="false">\(body)</div></div>
        <script>
        const ed = document.getElementById('ed');
        const send = () => window.webkit.messageHandlers.edit.postMessage(ed.innerHTML);
        ed.addEventListener('input', send);
        document.addEventListener('keydown', e => {
          if (!e.metaKey || e.altKey || e.ctrlKey) return;
          const k = e.key.toLowerCase();
          const cmd = k === 'b' ? 'bold' : k === 'i' ? 'italic' : k === 'u' ? 'underline' : null;
          if (cmd) { document.execCommand(cmd); e.preventDefault(); send(); }
        });
        // Pasting from Outlook / Word / web pages keeps only the text (the note's own formatting stays clean).
        ed.addEventListener('paste', e => {
          const t = (e.clipboardData || window.clipboardData).getData('text/plain');
          if (t) { e.preventDefault(); document.execCommand('insertText', false, t); }
        });
        </script></body></html>
        """
    }
}
