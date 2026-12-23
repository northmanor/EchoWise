import AVFoundation
import CryptoKit
import Foundation

public struct TranscriptSegment: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
}

public struct TranscriptionResult: Sendable {
    public var text: String
    public var segments: [TranscriptSegment]
    public var lowConfidenceHints: [String]
    public var modelName: String
    public var seconds: Double
    /// How many whisper repetition loops ("哒哒哒…") were collapsed. > 0 means part of the audio was not recognised.
    public var repetitionLoops: Int = 0
}

/// whisper's known failure mode on quiet/short audio: the same 1-4 characters repeated dozens of times.
public enum RepetitionGuard {
    public static let marker = "[识别异常]"

    /// Boilerplate whisper learned from subtitled videos and emits over silence/noise/music
    /// (e.g. "请不吝点赞 订阅 转发 打赏支持明镜与点点栏目"). A line containing one of these is never real meeting speech.
    public static let hallucinationSignatures = [
        "明镜与点", "明鏡與點", "点点栏目", "點點欄目", "打赏支持", "打賞支持", "Amara.org", "优优独播剧场", "YoYo Television", "点赞 订阅", "點贊 訂閱",
        "订阅 转发", "中文字幕 李宗盛", "字幕志愿者", "字幕志願者", "字幕由", "字幕提供", "请不吝点赞", "請不吝點贊",
    ]

    /// Replace whole lines that carry a hallucination signature. Works on txt (one segment per line) and srt.
    public static func dropHallucinations(_ s: String) -> (text: String, count: Int) {
        var n = 0
        let lines = s.components(separatedBy: "\n").map { line -> String in
            guard hallucinationSignatures.contains(where: { line.localizedCaseInsensitiveContains($0) }) else { return line }
            n += 1
            return marker
        }
        return (lines.joined(separator: "\n"), n)
    }

    /// All guards. `loops` = how many 「[识别异常]」 spots remain in the result (adjacent ones merged).
    /// Share of srt cues that are unusable after cleaning (hallucination / repetition). A high share means
    /// whisper got stuck on its own earlier text and the rest of the recording was lost.
    public static func stuckShare(srt: String) -> Double {
        let cues = cleanAll(srt).text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("-->") && !$0.allSatisfy(\.isNumber) }
        guard cues.count >= 4 else { return 0 }
        return Double(cues.filter { $0 == marker }.count) / Double(cues.count)
    }

    /// Characters of real speech (markers removed).
    public static func usefulLength(_ s: String) -> Int {
        s.replacingOccurrences(of: marker, with: "").filter { !$0.isWhitespace }.count
    }

    public static func cleanAll(_ s: String) -> (text: String, loops: Int) {
        let a = clean(s)
        let b = dropHallucinations(a.text)
        let c = collapseLineLoops(b.text)
        let merged = mergeAdjacentMarkers(c)
        return (merged, merged.components(separatedBy: marker).count - 1)
    }

    /// whisper can lock into one sentence for minutes over quiet audio (seen: the same line 695 times
    /// in the last 14 minutes of a 96-minute meeting). Keep the first line of such a run and replace the
    /// rest with the marker. Works on txt and srt: index / time / blank lines are skipped when comparing,
    /// so srt cues keep their structure.
    public static func collapseLineLoops(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        func isContent(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.contains("-->") && !t.allSatisfy(\.isNumber) && t != marker
        }
        func norm(_ l: String) -> String {
            String(l.unicodeScalars.filter { !CharacterSet.punctuationCharacters.union(.whitespaces).union(.symbols).contains($0) }
                .map(Character.init))
        }
        var run: [Int] = [], last = ""
        func flush() {
            // Short fillers (「对」「嗯」) genuinely repeat a few times; whole sentences do not.
            let need = last.count >= 6 ? 4 : 8
            if run.count >= need { for i in run.dropFirst() { lines[i] = marker } }
            run = []
        }
        for (i, l) in lines.enumerated() where isContent(l) {
            let n = norm(l)
            if n.isEmpty { continue }
            if n == last { run.append(i) } else { flush(); last = n; run = [i] }
        }
        flush()
        return lines.joined(separator: "\n")
    }

    /// txt: consecutive marker lines become one (srt markers sit in separate cues and stay).
    public static func mergeAdjacentMarkers(_ s: String) -> String {
        var out: [String] = []
        for l in s.components(separatedBy: "\n") {
            if l == marker, out.last == marker { continue }
            out.append(l)
        }
        return out.joined(separator: "\n")
    }
    public static func clean(_ s: String, minRepeats: Int = 12) -> (text: String, loops: Int) {
        guard let re = try? NSRegularExpression(pattern: "(.{1,4}?)\\1{\(minRepeats - 1),}") else { return (s, 0) }
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (s, 0) }
        let out = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: marker)
        return (out, matches.count)
    }
}

public enum WhisperModel: String, CaseIterable, Sendable {
    case turbo = "ggml-large-v3-turbo.bin"
    case largeV3 = "ggml-large-v3.bin"
    case medium = "ggml-medium.bin"

    public var downloadURL: URL { downloadURL(mirror: .huggingFace) }

    public func downloadURL(mirror: ModelMirror) -> URL {
        URL(string: "\(mirror.base)/ggerganov/whisper.cpp/resolve/main/\(rawValue)")!
    }

    /// Models offered for in-app download (with a pinned size + SHA-256 so a corrupted file is never installed).
    public static let downloadable: [WhisperModel] = [.turbo, .medium]

    public var displayName: String {
        switch self {
        case .turbo: return String(localized: "large-v3-turbo（推荐）")
        case .largeV3: return "large-v3"
        case .medium: return String(localized: "medium（内存紧张时的备选）")
        }
    }

    public var detail: String {
        switch self {
        case .turbo: return String(localized: "约 1.6 GB。中文和专有名词更准，速度最快，运行时占用约 2.5 GB 内存。")
        case .largeV3: return String(localized: "约 3 GB。质量最高，运行时需要 4 GB 以上空闲内存。")
        case .medium: return String(localized: "约 1.5 GB。质量略低于 turbo，内存占用相近。")
        }
    }

    public var expectedBytes: Int64? {
        switch self { case .turbo: return 1_624_555_275; case .medium: return 1_533_763_059; case .largeV3: return nil }
    }

    public var sha256: String? {
        switch self {
        case .turbo: return "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
        case .medium: return "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
        case .largeV3: return nil
        }
    }
}

public enum ModelMirror: String, CaseIterable, Identifiable, Sendable {
    case huggingFace, hfMirror
    public var id: String { rawValue }
    public var base: String { self == .huggingFace ? "https://huggingface.co" : "https://hf-mirror.com" }
    public var displayName: String { self == .huggingFace ? String(localized: "Hugging Face（官方）") : String(localized: "hf-mirror.com（国内镜像）") }
}

/// Downloads a whisper model into AppPaths.models with progress, cancellation and SHA-256 verification.
public final class ModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public enum Event: Sendable { case progress(Double, Int64), verifying, finished(URL), failed(String), cancelled }

    private let model: WhisperModel
    private let onEvent: @Sendable (Event) -> Void
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private var cancelled = false

    public init(model: WhisperModel, onEvent: @escaping @Sendable (Event) -> Void) {
        self.model = model; self.onEvent = onEvent
    }

    public func start(mirror: ModelMirror) {
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session = s
        task = s.downloadTask(with: model.downloadURL(mirror: mirror))
        task?.resume()
    }

    public func cancel() { cancelled = true; task?.cancel(); session?.invalidateAndCancel() }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (model.expectedBytes ?? 0)
        onEvent(.progress(total > 0 ? Double(totalBytesWritten) / Double(total) : 0, totalBytesWritten))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // `location` is deleted when this method returns: move it first, verify afterwards.
        let fm = FileManager.default
        let staging = AppPaths.models.appendingPathComponent(".\(model.rawValue).part")
        try? fm.removeItem(at: staging)
        do { try fm.moveItem(at: location, to: staging) } catch { onEvent(.failed(String(localized: "保存下载文件失败：\(error.localizedDescription)"))); return }
        if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            try? fm.removeItem(at: staging); onEvent(.failed(String(localized: "下载服务器返回 \(code)，可以换一个下载源再试"))); return
        }
        onEvent(.verifying)
        if let want = model.expectedBytes, let got = (try? fm.attributesOfItem(atPath: staging.path))?[.size] as? Int64, got != want {
            try? fm.removeItem(at: staging); onEvent(.failed(String(localized: "文件大小不对（\(got) / \(want) 字节），下载可能不完整，请重试"))); return
        }
        if let want = model.sha256 {
            guard let got = try? Self.sha256(of: staging), got == want else {
                try? fm.removeItem(at: staging); onEvent(.failed(String(localized: "文件校验失败，已删除，请重试或换一个下载源"))); return
            }
        }
        let dest = AppPaths.models.appendingPathComponent(model.rawValue)
        try? fm.removeItem(at: dest)
        do { try fm.moveItem(at: staging, to: dest); onEvent(.finished(dest)) }
        catch { onEvent(.failed(String(localized: "安装模型失败：\(error.localizedDescription)"))) }
        session.finishTasksAndInvalidate()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if cancelled || (error as NSError).code == NSURLErrorCancelled { onEvent(.cancelled) }
        else { onEvent(.failed(String(localized: "下载失败：\(error.localizedDescription)。可以在设置里换成国内镜像再试"))) }
    }

    /// Streaming SHA-256 (the models are 1.5 GB+; never load them into memory).
    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// MVP transcriber: whisper.cpp's CLI as a subprocess (GitHub build only). The App Store build
/// will swap this for the whisper.cpp XCFramework behind the same interface.
public final class WhisperCLITranscriber: @unchecked Sendable {
    public var binary: URL
    public var modelDirs: [URL]
    public var language = "zh"
    public var threads = 6

    public init(binary: URL? = nil, modelDirs: [URL]? = nil) {
        let fm = FileManager.default
        // Prefer the engine shipped inside EchoWise.app; fall back to a Homebrew install (development builds).
        let candidates = [Bundle.main.url(forAuxiliaryExecutable: "whisper-cli")].compactMap { $0 }
            + ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].map(URL.init(fileURLWithPath:))
        self.binary = binary ?? candidates.first { fm.isExecutableFile(atPath: $0.path) }
            ?? URL(fileURLWithPath: "/opt/homebrew/bin/whisper-cli")
        self.modelDirs = modelDirs ?? [AppPaths.models]
    }

    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: binary.path) }

    /// True when the engine is the one bundled in the app (not a Homebrew copy).
    public var isBundled: Bool { binary.path.hasPrefix(Bundle.main.bundlePath) }

    /// whisper.cpp release of the bundled engine (written next to it by build_app.sh).
    public var bundledVersion: String? {
        guard let u = Bundle.main.url(forResource: "whisper-cli", withExtension: "version") else { return nil }
        return (try? String(contentsOf: u, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func availableModels() -> [(WhisperModel, URL)] {
        WhisperModel.allCases.compactMap { m in
            modelDirs.map { $0.appendingPathComponent(m.rawValue) }
                .first { FileManager.default.fileExists(atPath: $0.path) }.map { (m, $0) }
        }
    }

    /// Same rule as the my-voice-memo-local-stt skill: turbo when >= 2.6 GB free, large-v3 when >= 4 GB
    /// and present, else medium; if only turbo exists use it anyway.
    public func pickModel() -> (WhisperModel, URL)? {
        let have = availableModels()
        let free = SystemMemory.availableGB()
        func get(_ m: WhisperModel) -> (WhisperModel, URL)? { have.first { $0.0 == m } }
        if free >= 4, let l = get(.largeV3) { return l }
        if free >= 2.6, let t = get(.turbo) { return t }
        return get(.medium) ?? get(.turbo) ?? have.first
    }

    /// Metal acceleration in whisper.cpp targets Apple-silicon GPUs. Intel Macs (Intel / AMD GPUs) are more
    /// reliable on the CPU (AVX2), so they skip the GPU path.
    public static var preferGPU: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Transcribe `audio` into `outDir/raw.{txt,srt,json}`. `prompt` biases recognition toward glossary terms.
    /// `language` (zh / en / auto) overrides `self.language` for this run: the one confirmed for this meeting.
    public func transcribe(audio: URL, outDir: URL, prompt: String?, language: String? = nil, control: ProcessControl? = nil,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionResult {
        let language = language ?? self.language
        guard isInstalled else { throw PipelineError.transcription(String(localized: "转录引擎缺失：请重新安装 EchoWise（安装包内置了转录引擎）")) }
        guard let (model, modelURL) = pickModel() else { throw PipelineError.transcription(String(localized: "还没有转录模型：请到 设置 → 转录 下载（推荐 large-v3-turbo）")) }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        try AudioConverter.toWhisperWAV(input: audio, output: wav)

        // whisper writes to raw.part.* first; only a successful run replaces raw.* (a failed run must not leave a
        // half-written transcript that makes the next steps look available).
        let part = outDir.appendingPathComponent("raw.part")
        let base = outDir.appendingPathComponent("raw")
        func args(gpu: Bool, out: URL, noContext: Bool = false) -> [String] {
            var a = ["-m", modelURL.path, "-l", language, "-t", String(threads), "-pp", "-sns",
                     "-otxt", "-osrt", "-ojf", "-of", out.path, "-f", wav.path]
            if !gpu { a.append("-ng") }
            // -mc 0: each 30 s window is decoded without the previous text, so one hallucinated line
            // ("中文字幕志愿者 李宗盛") cannot be copied forward over the rest of the meeting.
            if noContext { a += ["-mc", "0"] }
            if let p = prompt, !p.isEmpty { a += ["--prompt", p] }
            return a
        }
        let onLine: @Sendable (String) -> Void = { line in
            // whisper-cli -pp prints "...progress =  45%"
            if let r = line.range(of: #"progress\s*=\s*(\d+)%"#, options: .regularExpression) {
                let digits = line[r].filter(\.isNumber)
                if let v = Double(digits) { progress(v / 100) }
            }
        }
        let t0 = Date()
        try Task.checkCancellation()
        if control?.isCancelled == true { throw CancellationError() }
        let retry = outDir.appendingPathComponent("raw.retry")
        defer {   // a stopped run leaves no partial files behind; the previous raw.* stays as it was
            for ext in ["txt", "srt", "json"] {
                try? FileManager.default.removeItem(at: part.appendingPathExtension(ext))
                try? FileManager.default.removeItem(at: retry.appendingPathExtension(ext))
            }
        }
        func whisper(out: URL, noContext: Bool) async throws {
            if Self.preferGPU {
                do { try await runProcess(binary, args(gpu: true, out: out, noContext: noContext), control: control, onStderrLine: onLine) }
                catch is CancellationError { throw CancellationError() }
                catch {   // GPU (Metal) path failed on this Mac: retry on the CPU before giving up
                    progress(0)
                    try await runProcess(binary, args(gpu: false, out: out, noContext: noContext), control: control, onStderrLine: onLine)
                }
            } else {
                try await runProcess(binary, args(gpu: false, out: out, noContext: noContext), control: control, onStderrLine: onLine)
            }
        }
        func lossy(_ u: URL) -> String {
            guard let d = try? Data(contentsOf: u) else { return "" }
            return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
        }
        try await whisper(out: part, noContext: false)
        // Stuck on a hallucinated line for a good part of the meeting? Decode again without carried-over text
        // and keep whichever result holds more real speech.
        if RepetitionGuard.stuckShare(srt: lossy(part.appendingPathExtension("srt"))) >= 0.15 {
            progress(0)
            try await whisper(out: retry, noContext: true)
            let a = RepetitionGuard.usefulLength(RepetitionGuard.cleanAll(lossy(part.appendingPathExtension("txt"))).text)
            let b = RepetitionGuard.usefulLength(RepetitionGuard.cleanAll(lossy(retry.appendingPathExtension("txt"))).text)
            if b > a {
                for ext in ["txt", "srt", "json"] {
                    try? FileManager.default.removeItem(at: part.appendingPathExtension(ext))
                    try? FileManager.default.moveItem(at: retry.appendingPathExtension(ext), to: part.appendingPathExtension(ext))
                }
            }
        }
        for ext in ["txt", "srt", "json"] {
            let dst = base.appendingPathExtension(ext), src = part.appendingPathExtension(ext)
            guard FileManager.default.fileExists(atPath: src.path) else { continue }
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: src, to: dst)
        }
        // whisper can cut a multi-byte character at the very end -> decode lossily, never fail on it.
        func readText(_ ext: String) -> String {
            guard let d = try? Data(contentsOf: base.appendingPathExtension(ext)) else { return "" }
            return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
        }
        let (text, loops) = RepetitionGuard.cleanAll(readText("txt"))
        let srt = RepetitionGuard.cleanAll(readText("srt")).text
        // Always rewrite: keeps the files consistent with what the app shows AND guarantees valid UTF-8
        // (a half character at the end made later steps fail to read raw.txt -> "请先完成转录").
        try? text.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        try? srt.write(to: base.appendingPathExtension("srt"), atomically: true, encoding: .utf8)
        let hints = Self.lowConfidence(jsonURL: base.appendingPathExtension("json"))
        guard !text.replacingOccurrences(of: RepetitionGuard.marker, with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PipelineError.transcription(String(localized: "没有识别到有效语音（录音可能太短、音量太低，或大部分是背景声/音乐）"))
        }
        return TranscriptionResult(text: text, segments: SRT.parse(srt), lowConfidenceHints: hints,
                                   modelName: model.rawValue, seconds: Date().timeIntervalSince(t0), repetitionLoops: loops)
    }

    /// On-device language detection: whisper looks only at the first 30 s of what it is given, and a meeting often opens
    /// with small talk or silence. So up to `samples` 30-second clips spread over the recording are checked, and the
    /// language with the highest summed probability wins. Nothing leaves this Mac. nil = could not tell.
    public func detectLanguage(audio: URL, samples: Int = 3) async -> LanguageDetection.Result? {
        guard isInstalled, let (_, modelURL) = pickModel() else { return nil }
        let duration = AudioConverter.duration(of: audio)
        guard duration > 2 else { return nil }
        let clip = 30.0
        let n = duration <= clip * 1.5 ? 1 : max(1, samples)
        // Skip the first 10 % (greetings, waiting for people to join) when the recording is long enough.
        let starts: [Double] = n == 1 ? [0] : (0..<n).map { i in
            let usable = max(0, duration - clip)
            return usable * (0.1 + 0.8 * Double(i) / Double(n - 1))
        }
        var votes: [String: Double] = [:], count: [String: Int] = [:]
        for s in starts {
            if Task.isCancelled { return nil }
            let wav = FileManager.default.temporaryDirectory.appendingPathComponent("echowise-lang-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: wav) }
            guard (try? AudioConverter.toWhisperWAV(input: audio, output: wav, start: s, seconds: clip)) != nil else { continue }
            let log = LockedBuffer()
            var a = ["-m", modelURL.path, "-l", "auto", "-dl", "-t", String(threads), "-f", wav.path]
            if !Self.preferGPU { a.append("-ng") }
            do { try await runProcess(binary, a) { log.append($0 + "\n") } } catch { continue }
            if let r = LanguageDetection.parse(log.last(4000)) {
                votes[r.code, default: 0] += r.probability; count[r.code, default: 0] += 1
            }
        }
        guard let best = votes.max(by: { $0.value < $1.value }) else { return nil }
        // Summed probability of the winner over all clips that answered: a clip that heard another language lowers it.
        let answered = Double(count.values.reduce(0, +))
        return LanguageDetection.Result(code: best.key, probability: best.value / answered)
    }
    /// Segments containing tokens with probability < threshold (from whisper -ojf). Hints for the LLM only.
    static func lowConfidence(jsonURL: URL, threshold: Double = 0.45, limit: Int = 40) -> [String] {
        guard let data = try? Data(contentsOf: jsonURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let segs = root["transcription"] as? [[String: Any]] else { return [] }
        var out: [String] = []
        for s in segs {
            let toks = (s["tokens"] as? [[String: Any]] ?? []).filter { !(($0["text"] as? String) ?? "").hasPrefix("[_") }
            let minP = toks.compactMap { $0["p"] as? Double }.min() ?? 1
            if minP < threshold, let t = s["text"] as? String { out.append(t.trimmingCharacters(in: .whitespaces)) }
            if out.count >= limit { break }
        }
        return out
    }
}

/// Pause / resume / stop for the running whisper process (暂停 = SIGSTOP, 继续 = SIGCONT, 中断 = terminate).
/// A pause holds the process (and its 2-3 GB of memory) where it is; nothing is lost.
public final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var _paused = false, _cancelled = false
    public init() {}

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    public var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return _paused }

    func attach(_ p: Process) {
        lock.lock(); process = p; let paused = _paused, cancelled = _cancelled; lock.unlock()
        if cancelled { p.terminate() } else if paused { kill(p.processIdentifier, SIGSTOP) }
    }
    func detach() { lock.lock(); process = nil; lock.unlock() }

    public func pause() {
        lock.lock(); _paused = true; let p = process; lock.unlock()
        if let p, p.isRunning { kill(p.processIdentifier, SIGSTOP) }
    }
    public func resume() {
        lock.lock(); _paused = false; let p = process; lock.unlock()
        if let p, p.isRunning { kill(p.processIdentifier, SIGCONT) }
    }
    public func cancel() {
        lock.lock(); _cancelled = true; _paused = false; let p = process; lock.unlock()
        if let p, p.isRunning { kill(p.processIdentifier, SIGCONT); p.terminate() }   // a stopped process must wake to exit
    }
}

/// Run a process, stream stderr lines, throw on non-zero exit (CancellationError when stopped via `control`).
func runProcess(_ exe: URL, _ args: [String], control: ProcessControl? = nil,
                onStderrLine: @escaping @Sendable (String) -> Void) async throws {
    if control?.isCancelled == true { throw CancellationError() }
    let ctl = control ?? ProcessControl()
    try await withTaskCancellationHandler {
        try await runProcessInner(exe, args, control: ctl, onStderrLine: onStderrLine)
    } onCancel: { ctl.cancel() }
}

private func runProcessInner(_ exe: URL, _ args: [String], control: ProcessControl,
                             onStderrLine: @escaping @Sendable (String) -> Void) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        p.standardError = errPipe
        let tail = LockedBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            let s = String(decoding: d, as: UTF8.self)
            tail.append(s)
            s.split(whereSeparator: \.isNewline).forEach { onStderrLine(String($0)) }
        }
        p.terminationHandler = { proc in
            errPipe.fileHandleForReading.readabilityHandler = nil
            control.detach()
            if control.isCancelled { cont.resume(throwing: CancellationError()) }
            else if proc.terminationStatus == 0 { cont.resume() }
            else { cont.resume(throwing: PipelineError.transcription(String(localized: "退出码 \(proc.terminationStatus)：\(tail.last(300))"))) }
        }
        do { try p.run(); control.attach(p) } catch { cont.resume(throwing: PipelineError.transcription(error.localizedDescription)) }
    }
}

final class LockedBuffer: @unchecked Sendable {
    private var s = ""
    private let lock = NSLock()
    func append(_ x: String) { lock.lock(); s += x; if s.count > 4000 { s = String(s.suffix(2000)) }; lock.unlock() }
    func last(_ n: Int) -> String { lock.lock(); defer { lock.unlock() }; return String(s.suffix(n)) }
}

/// Read a text file the app produced, tolerating invalid UTF-8 (whisper can cut a multi-byte character).
/// nil only when the file is missing / unreadable.
public func readTextLossy(_ url: URL) -> String? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
}

public enum AudioConverter {
    /// Any AVFoundation-readable audio (m4a/mp3/wav/caf) -> 16 kHz mono 16-bit PCM WAV for whisper.
    /// Two passes: resample to float (tracking the peak), then peak-normalize into Int16.
    /// Quiet laptop-mic recordings (peak around -23 dBFS) otherwise lose words and make whisper
    /// more prone to repetition loops. Gain is capped so silence/noise is not blown up.
    /// `start` / `seconds` cut a clip (language detection); the defaults convert the whole file.
    @discardableResult
    public static func toWhisperWAV(input: URL, output: URL, targetPeak: Float = 0.89, maxGain: Float = 20,
                                    start: Double = 0, seconds: Double? = nil) throws -> Float {
        let src = try AVAudioFile(forReading: input)
        if start > 0 { src.framePosition = min(src.length, AVAudioFramePosition(start * src.processingFormat.sampleRate)) }
        var remaining: AVAudioFramePosition = seconds.map { AVAudioFramePosition($0 * src.processingFormat.sampleRate) } ?? .max
        guard let floatFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: src.processingFormat, to: floatFormat) else {
            throw PipelineError.transcription(String(localized: "无法创建音频转换器"))
        }
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)-f32.caf")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // pass 1: resample -> float32 temp file, measure peak
        var peak: Float = 0
        do {
            let mid = try AVAudioFile(forWriting: tmp, settings: floatFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let inCap: AVAudioFrameCount = 32_768
            let outCap = AVAudioFrameCount(Double(inCap) * 16_000 / src.processingFormat.sampleRate) + 1024
            var finished = false
            while !finished {
                guard let out = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: outCap) else { break }
                var err: NSError?
                let status = converter.convert(to: out, error: &err) { _, outStatus in
                    let want = AVAudioFrameCount(min(AVAudioFramePosition(inCap), remaining, max(0, src.length - src.framePosition)))
                    guard want > 0, let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: inCap),
                          (try? src.read(into: buf, frameCount: want)) != nil, buf.frameLength > 0 else {
                        outStatus.pointee = .endOfStream; return nil
                    }
                    if remaining != .max { remaining -= AVAudioFramePosition(buf.frameLength) }
                    outStatus.pointee = .haveData
                    return buf
                }
                if let err { throw PipelineError.transcription(String(localized: "转码失败：\(err.localizedDescription)")) }
                if out.frameLength > 0, let ch = out.floatChannelData?[0] {
                    for i in 0..<Int(out.frameLength) { peak = max(peak, abs(ch[i])) }
                    try mid.write(from: out)
                }
                if status == .endOfStream || status == .error { finished = true }
            }
        }

        // pass 2: apply gain, write Int16 WAV
        let gain: Float = peak > 0 ? min(maxGain, max(1, targetPeak / peak)) : 1
        let mid = try AVAudioFile(forReading: tmp, commonFormat: .pcmFormatFloat32, interleaved: false)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let dst = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        guard let intFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let fbuf = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: 65_536),
              let ibuf = AVAudioPCMBuffer(pcmFormat: intFormat, frameCapacity: 65_536) else {
            throw PipelineError.transcription(String(localized: "无法分配音频缓冲区"))
        }
        while mid.framePosition < mid.length {
            let want = AVAudioFrameCount(min(Int64(65_536), mid.length - mid.framePosition))
            try mid.read(into: fbuf, frameCount: want)   // reading at EOF throws, so never ask past the end
            let n = Int(fbuf.frameLength)
            if n == 0 { break }
            let f = fbuf.floatChannelData![0], s = ibuf.int16ChannelData![0]
            for i in 0..<n { s[i] = Int16(max(-1, min(1, f[i] * gain)) * 32_767) }
            ibuf.frameLength = AVAudioFrameCount(n)
            try dst.write(from: ibuf)
        }
        return gain
    }

    public static func duration(of url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }
}

public enum SRT {
    public static func parse(_ s: String) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for block in s.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timeIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIdx].components(separatedBy: "-->").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let a = seconds(parts[0]), let b = seconds(parts[1]) else { continue }
            out.append(TranscriptSegment(start: a, end: b, text: lines[(timeIdx + 1)...].joined(separator: " ")))
        }
        return out
    }

    static func seconds(_ t: String) -> Double? {
        let p = t.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let s = Double(p[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }
}

public enum SystemMemory {
    /// free + inactive + speculative pages, in GB (same signal the skill reads from vm_stat).
    public static func availableGB() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.speculative_count)
        return Double(pages) * Double(pageSize) / 1_073_741_824
    }
}
