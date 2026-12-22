import AppKit
import EchoWiseCore
import SwiftUI
import WebKit

/// Rich preview of a Markdown note (same HTML as the clipboard / docx). Text can be selected freely across
/// headings, cards and tables; ⌘C / right-click → 拷贝 keeps the formatting for Outlook, Word, etc.
struct NoteWebView: NSViewRepresentable {
    let markdown: String
    /// Rendering progress 0…1 (WKWebView.estimatedProgress), 1 once the page has finished.
    var onProgress: ((Double) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML = ""
        var onProgress: ((Double) -> Void)?
        var observation: NSKeyValueObservation?
        func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) { onProgress?(1) }
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only our own document loads in place; links open in the browser.
            if action.navigationType == .linkActivated, let u = action.request.url {
                NSWorkspace.shared.open(u); decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false   // notes are content, never code
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = context.coordinator
        context.coordinator.observation = w.observe(\.estimatedProgress, options: [.new]) { [weak coord = context.coordinator] wv, _ in
            let p = wv.estimatedProgress
            DispatchQueue.main.async { coord?.onProgress?(p) }
        }
        w.setValue(false, forKey: "drawsBackground")   // let the pane's background show through
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        context.coordinator.onProgress = onProgress
        let html = Self.page(markdown, dark: scheme == .dark)
        guard html != context.coordinator.lastHTML else { return }
        context.coordinator.lastHTML = html
        onProgress?(0.05)
        w.loadHTMLString(html, baseURL: nil)
    }

    static func page(_ md: String, dark: Bool) -> String {
        let body = NoteHTML.fragment(md, theme: dark ? .dark : .light)
        return """
        <html><head><meta charset="utf-8"><meta name="color-scheme" content="\(dark ? "dark" : "light")">
        <style>html,body{background:transparent;margin:0}body{padding:20px 28px 40px}.wrap{max-width:860px}
        ::selection{background:\(dark ? "#264f78" : "#b4d7ff")}</style></head>
        <body><div class="wrap">\(body)</div></body></html>
        """
    }
}

/// 「复制全文」: HTML + RTF (keeps colours, tables, cards in Outlook / Word / Pages) + clean plain text
/// (no Markdown symbols or tags) for apps that only take text.
enum RichClipboard {
    static func copy(markdown raw: String) {
        // The grey 「由…整理」 line is for the reader of the file, not for whatever it gets pasted into.
        let markdown = Provenance.strip(raw)
        let html = NoteHTML.document(markdown, theme: .light)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(html, forType: .html)
        if let attr = try? NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                             .characterEncoding: String.Encoding.utf8.rawValue],
                                              documentAttributes: nil),
           let rtf = attr.rtf(from: NSRange(location: 0, length: attr.length), documentAttributes: [:]) {
            pb.setData(rtf, forType: .rtf)
        }
        pb.setString(NoteHTML.plainText(markdown), forType: .string)
    }
}

/// Web preview with a 「正在加载 N%」 bar until the page has rendered.
struct RichNoteView: View {
    let markdown: String
    @State private var progress: Double = 0
    var body: some View {
        ZStack {
            NoteWebView(markdown: markdown, onProgress: { progress = $0 }).opacity(progress >= 1 ? 1 : 0)
            if progress < 1 { LoadingProgressView(progress: 0.5 + 0.5 * progress, label: String(localized: "正在排版")) }
        }
    }
}
