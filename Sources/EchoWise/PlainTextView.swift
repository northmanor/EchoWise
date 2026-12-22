import AppKit
import EchoWiseCore
import SwiftUI

/// Read-only native text view for transcripts and 「源文本」.
/// NSTextView lays out long text incrementally, so a 1.5-hour transcript (thousands of lines,
/// often with no blank lines at all) opens instantly; a single SwiftUI `Text` of that size froze the app.
/// Free selection across the whole document and ⌘C work as usual.
struct PlainTextView: NSViewRepresentable {
    let text: String
    var monospaced = false
    /// Tinted + bold, e.g. the 「[识别异常]」 marker.
    var highlights: [String] = [RepetitionGuard.marker]

    final class Coordinator { var shown = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.isRichText = false
            tv.textContainerInset = NSSize(width: 28, height: 20)
            tv.layoutManager?.allowsNonContiguousLayout = true
        }
        apply(scroll, context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        apply(scroll, context.coordinator)
    }

    private var key: String { "\(monospaced)|\(text.utf16.count)|\(text.hashValue)" }

    private func apply(_ scroll: NSScrollView, _ c: Coordinator) {
        // SwiftUI re-renders often (status ticks): only rebuild when the content actually changed.
        guard c.shown != key, let tv = scroll.documentView as? NSTextView, let storage = tv.textStorage else { return }
        c.shown = key
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : NSFont.systemFont(ofSize: 14)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = monospaced ? 2 : 5
        para.paragraphSpacing = monospaced ? 0 : 6
        let s = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para,
        ])
        let ns = text as NSString
        for h in highlights where !h.isEmpty {
            var r = ns.range(of: h)
            while r.location != NSNotFound {
                s.addAttributes([.foregroundColor: NSColor.systemOrange,
                                 .font: NSFont.boldSystemFont(ofSize: font.pointSize)], range: r)
                let next = r.location + r.length
                r = ns.range(of: h, range: NSRange(location: next, length: ns.length - next))
            }
        }
        storage.setAttributedString(s)
        tv.scroll(.zero)
    }
}
