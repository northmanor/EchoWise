import AppKit
import AVFoundation
import Foundation

public enum ExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case md, txt, docx
    public var id: String { rawValue }
}

public enum Exporter {
    /// File name rule from the meeting-notes skill: date + short topic + kind.
    public static func fileName(meeting: Meeting, kind: NoteKind, format: ExportFormat) -> String {
        let safeTitle = meeting.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(meeting.dateString)-\(safeTitle)-\(kind.rawValue).\(format.rawValue)"
    }

    public static func write(markdown: String, to url: URL, format: ExportFormat) throws {
        switch format {
        case .md: try markdown.write(to: url, atomically: true, encoding: .utf8)
        case .txt: try NoteHTML.plainText(markdown).write(to: url, atomically: true, encoding: .utf8)
        case .docx:
            try docxData(markdown: markdown).write(to: url, options: .atomic)
        }
    }

    /// The HTML importer has to run on the main thread; callers write the returned bytes elsewhere.
    public static func docxData(markdown: String) throws -> Data {
            // Same styled HTML as the preview and the clipboard: cards, badges, colours and tables survive.
            let html = Data(NoteHTML.document(markdown, theme: .light, bodyFontPx: 11).utf8)
            let attr = try NSAttributedString(data: html, options: [.documentType: NSAttributedString.DocumentType.html,
                                                                     .characterEncoding: String.Encoding.utf8.rawValue],
                                              documentAttributes: nil)
            return try attr.data(from: NSRange(location: 0, length: attr.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    }

    static func plain(_ md: String) -> String {
        md.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = String(line)
            if let p = Provenance.text(of: l) { return "〔\(Provenance.display(p))〕" }
            while l.hasPrefix("#") { l.removeFirst() }
            return l.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    /// Minimal Markdown -> HTML (headings, bullet/numbered lists, bold, paragraphs) for docx export.
    static func htmlDocument(_ md: String) -> String {
        func esc(_ s: String) -> String {
            var t = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            while let a = t.range(of: "**"), let b = t.range(of: "**", range: a.upperBound..<t.endIndex) {
                t.replaceSubrange(b, with: "</b>"); t.replaceSubrange(a, with: "<b>")
            }
            return t
        }
        var html = "<html><head><meta charset='utf-8'><style>body{font-family:'PingFang SC','Helvetica';font-size:11pt}</style></head><body>"
        var inList = false
        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let isItem = line.hasPrefix("- ") || line.hasPrefix("* ") || line.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil
            if inList && !isItem { html += "</ul>"; inList = false }
            if line.isEmpty { continue }
            if let p = Provenance.text(of: line) { html += "<p style='color:#8a8a8a;font-size:9pt'>\(esc(Provenance.display(p)))</p>"; continue }
            if let r = line.range(of: #"^#{1,6}\s"#, options: .regularExpression) {
                let level = line[r].filter { $0 == "#" }.count
                html += "<h\(level)>\(esc(String(line[r.upperBound...])))</h\(level)>"
            } else if isItem {
                if !inList { html += "<ul>"; inList = true }
                let body = line.replacingOccurrences(of: #"^(-|\*|\d+\.)\s"#, with: "", options: .regularExpression)
                html += "<li>\(esc(body))</li>"
            } else { html += "<p>\(esc(line))</p>" }
        }
        if inList { html += "</ul>" }
        return html + "</body></html>"
    }
}

/// Microphone recorder (AAC m4a). Requires NSMicrophoneUsageDescription in Info.plist.
public final class Recorder: NSObject, @unchecked Sendable {
    private var recorder: AVAudioRecorder?
    public private(set) var url: URL?

    public static func requestPermission() async -> Bool {
        await withCheckedContinuation { c in AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) } }
    }

    public func start(to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        let r = try AVAudioRecorder(url: url, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else { throw PipelineError.transcription(String(localized: "无法开始录音（检查麦克风权限）")) }
        recorder = r; self.url = url
    }

    public func pause() { recorder?.pause() }
    public func resume() { recorder?.record() }
    public var isRecording: Bool { recorder?.isRecording ?? false }
    public var currentTime: TimeInterval { recorder?.currentTime ?? 0 }

    /// 0...1 level for the meter.
    public var level: Float {
        guard let r = recorder else { return 0 }
        r.updateMeters()
        let db = r.averagePower(forChannel: 0)   // -160...0
        return max(0, min(1, (db + 55) / 55))
    }

    @discardableResult
    public func stop() -> URL? { recorder?.stop(); recorder = nil; return url }
}
