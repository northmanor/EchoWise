import Foundation

public enum PipelineError: LocalizedError {
    case notConnected(String)
    /// Transport failure with the URLError code kept, so the cause can be diagnosed precisely.
    case network(code: Int, host: String, message: String)
    case http(Int, String)
    case badModelOutput(String)
    case transcription(String)
    case missingConfig(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected(let s): return String(localized: "模型服务未连接：\(s)")
        case .network(_, let h, let m): return String(localized: "模型服务未连接：\(h)（\(m)）")
        case .http(let c, let s): return String(localized: "模型服务返回错误 \(c)：\(s)")
        case .badModelOutput(let s): return String(localized: "模型输出无法解析：\(s)")
        case .transcription(let s): return String(localized: "转录失败：\(s)")
        case .missingConfig(let s): return String(localized: "缺少配置：\(s)")
        }
    }
}

public struct ChatMessage: Codable, Sendable {
    public var role: String
    public var content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

/// Every model backend implements this. Add Anthropic / Gemini / Apple on-device later behind it.
public protocol LLMProvider: Sendable {
    var displayName: String { get }
    /// Base host the content is sent to -- shown in the consent dialog.
    var destination: String { get }
    /// True when the content leaves this Mac (cloud). Local bridges / Ollama are false.
    var isRemote: Bool { get }
    func complete(_ messages: [ChatMessage]) async throws -> String
}

/// OpenAI-compatible Chat Completions. One adapter covers DeepSeek, OpenAI, Qwen, Kimi, GLM,
/// OpenRouter, LiteLLM / enterprise gateways, local Ollama / LM Studio.
public struct OpenAICompatibleProvider: LLMProvider {
    public var displayName: String
    public var baseURL: URL          // e.g. https://api.deepseek.com/v1  or  http://127.0.0.1:11434/v1
    public var apiKey: String
    public var model: String
    public var timeout: TimeInterval
    /// Extra attempts for transient failures (dropped connection, a local service restarting, 502/503).
    /// The connection test sets 0 so a wrong config fails fast.
    public var retries = 1
    public var retryDelay: TimeInterval = 3
    /// Called after every successful answer (to remember which vendor a meeting last used).
    public var onAnswered: (@Sendable () -> Void)?

    public init(displayName: String, baseURL: URL, apiKey: String, model: String, timeout: TimeInterval = 600) {
        self.displayName = displayName; self.baseURL = baseURL; self.apiKey = apiKey; self.model = model; self.timeout = timeout
    }

    /// Worth one more try: the request never reached a working model, and a moment later it may.
    static func isTransient(_ e: Error, local: Bool) -> Bool {
        switch e {
        case PipelineError.network(let code, _, _):
            let c = URLError.Code(rawValue: code)
            return c == .networkConnectionLost || (local && c == .cannotConnectToHost)
        case PipelineError.http(let code, _): return code == 502 || code == 503
        default: return false
        }
    }

    public var destination: String { baseURL.host ?? baseURL.absoluteString }
    public var isRemote: Bool {
        let h = (baseURL.host ?? "").lowercased()
        return !(h == "127.0.0.1" || h == "localhost" || h == "::1")
    }

    struct Request: Encodable { var model: String; var messages: [ChatMessage]; var stream = false; var temperature = 0.2; var max_tokens: Int? }
    /// Upper limit on the answer length, sent as `max_tokens`. nil = the service's default. Some gateways
    /// default to 4096 tokens (≈7,000 Chinese characters), which cuts off the 纠错词 list and long notes.
    public var maxTokens: Int?
    struct Response: Decodable {
        struct Choice: Decodable { struct Msg: Decodable { var content: String? }; var message: Msg; var finish_reason: String? }
        var choices: [Choice]
        struct Usage: Decodable { var prompt_tokens: Int?; var completion_tokens: Int? }
        var usage: Usage?
    }

    /// GET {base}/models -- lets the user pick from the models this key can actually use.
    public func listModels() async throws -> [String] { try await listModelInfo().map(\.id) }

    public func listModelInfo() async throws -> [ModelInfo] {
        var req = URLRequest(url: baseURL.appendingPathComponent("models"), timeoutInterval: 20)
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch let e as URLError { throw PipelineError.network(code: e.code.rawValue, host: destination, message: e.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw PipelineError.http(code, String(decoding: data.prefix(400), as: UTF8.self)) }
        struct List: Decodable { var data: [ModelInfo] }
        guard let l = try? JSONDecoder().decode(List.self, from: data) else { throw PipelineError.badModelOutput(String(localized: "模型列表格式无法识别")) }
        return l.data.sorted { $0.id < $1.id }.filter { ModelInfo.isChatModel($0.id) }
    }

    /// How many times a cut-off answer is continued before giving up. Each round can add up to `maxTokens`.
    public var maxContinuations = 4
    static let continuePrompt = "你上一条回答因为长度上限被截断了。请从截断处紧接着继续往下写：不要重复已经写过的内容，不要加任何开场白或说明，直接输出后续正文，格式保持一致。"

    public func complete(_ messages: [ChatMessage]) async throws -> String {
        var msgs = messages, acc = "", rounds = 0
        while true {
            let part = try await completeWithRetry(msgs)
            acc += rounds == 0 ? part.text : Self.joinable(part.text)
            let t = acc.trimmingCharacters(in: .whitespacesAndNewlines)
            // A JSON list (纠错词) is not continued: its complete items are salvaged by JSONExtract.
            guard part.truncated, !(t.hasPrefix("[") || t.hasPrefix("{") || t.hasPrefix("```json")) else { onAnswered?(); return acc }
            // Hit the service's output limit: ask the model to go on from where it stopped instead of failing.
            // A half note is never saved as the note.
            guard rounds < maxContinuations else {
                throw PipelineError.badModelOutput(String(localized: "模型输出达到服务的长度上限被截断（已自动续写 \(rounds) 次，共 \(acc.count) 字仍未写完）"))
            }
            rounds += 1
            msgs = messages + [ChatMessage(role: "assistant", content: acc), ChatMessage(role: "user", content: Self.continuePrompt)]
        }
    }

    /// A continuation sometimes reopens a code fence; drop it so the pieces join cleanly.
    static func joinable(_ s: String) -> String {
        guard s.hasPrefix("```") else { return s }
        return String(s.drop { $0 != "\n" }.dropFirst())
    }

    func completeWithRetry(_ messages: [ChatMessage]) async throws -> Part {
        var attempt = 0
        while true {
            do { return try await completeOnce(messages) } catch {
                guard attempt < retries, Self.isTransient(error, local: !isRemote) else { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(retryDelay * 1e9))
            }
        }
    }

    struct Part { var text: String; var truncated: Bool }

    /// One line per answer in ~/Library/Logs/EchoWise/llm.log: service, model, finish reason, token use, length.
    /// No prompt or answer text is written.
    static func logCall(host: String, model: String, finish: String?, usage: Response.Usage?, chars: Int, secs: Double) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EchoWise")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("llm.log")
        let f = ISO8601DateFormatter(); f.timeZone = .current
        let line = "\(f.string(from: Date())) \(host) model=\(model) finish=\(finish ?? "-") prompt_tokens=\(usage?.prompt_tokens.map(String.init) ?? "-") completion_tokens=\(usage?.completion_tokens.map(String.init) ?? "-") chars=\(chars) secs=\(String(format: "%.1f", secs))\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    func completeOnce(_ messages: [ChatMessage]) async throws -> Part {
        let started = Date()
        var req = URLRequest(url: baseURL.appendingPathComponent("chat/completions"), timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONEncoder().encode(Request(model: model, messages: messages, max_tokens: maxTokens))
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }   // 中断 by the user: not a service failure
            throw PipelineError.network(code: e.code.rawValue, host: destination, message: e.localizedDescription)
        } catch is CancellationError { throw CancellationError()
        } catch { throw PipelineError.notConnected("\(destination)（\(error.localizedDescription)）") }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw PipelineError.http(code, String(decoding: data.prefix(400), as: UTF8.self))
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else {
            throw PipelineError.badModelOutput(String(localized: "返回的不是 OpenAI 兼容格式：\(String(decoding: data.prefix(160), as: UTF8.self))"))
        }
        let finish = r.choices.first?.finish_reason
        let text = r.choices.first?.message.content ?? ""
        Self.logCall(host: destination, model: model, finish: finish, usage: r.usage, chars: text.count, secs: Date().timeIntervalSince(started))
        guard !text.isEmpty else { throw PipelineError.badModelOutput(String(localized: "空回复")) }
        return Part(text: text, truncated: finish == "length")
    }
}

/// One entry of GET /models. `description` / `default` are optional extras some gateways send.
public struct ModelInfo: Decodable, Hashable, Sendable {
    /// Gateways list every model they route to; embedding / speech / image / batch models
    /// cannot write notes and only clutter the picker.
    public static func isChatModel(_ id: String) -> Bool {
        let l = id.lowercased()
        return !["embed", "transcribe", "sonic", "-image", "nano-banana", "global-batch", "safeguard", "titan-", "tts", "whisper", "dall-e"]
            .contains { l.contains($0) }
    }
    public var id: String
    public var description: String?
    public var `default`: Bool?
    public init(id: String, description: String? = nil) { self.id = id; self.description = description }
    /// 「Readable name · model-id」 when the service sends a description, else the id.
    public var label: String {
        if let d = description, !d.isEmpty, d != id { return "\(d) · \(id)" }
        return id
    }
}

/// Provider presets shown in Settings. The user supplies the key; nothing is bundled.
/// Built-in services plus any number of named 自定义 services (ids starting with `custom-`).
public struct ProviderPreset: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var defaultModel: String
    public var needsKey: Bool
    public var note: String

    public init(id: String, name: String, baseURL: String, defaultModel: String, needsKey: Bool, note: String) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.defaultModel = defaultModel; self.needsKey = needsKey; self.note = note
    }

    public var isCustom: Bool { CustomProvider.isCustomID(id) }
    public var isLocal: Bool { baseURL.hasPrefix("http://127.0.0.1") || baseURL.hasPrefix("http://localhost") }
    public var badge: String { isCustom ? String(localized: "自定义") : (isLocal ? String(localized: "本机") : String(localized: "云端")) }
    /// One-line pitch on the onboarding chooser.
    public var summary: String {
        switch id {
        case "ollama": return String(localized: "完全离线，内容不出本机。需要安装 Ollama 并下载模型；纪要质量取决于本机模型大小。")
        case "deepseek": return String(localized: "云端服务，中文效果好、价格低。需要 DeepSeek API Key；会议文字会发送到 DeepSeek。")
        case "openai": return String(localized: "云端服务。需要 OpenAI API Key；会议文字会发送到 OpenAI。")
        default: return String(localized: "任意兼容 OpenAI 接口的服务，例如企业自建网关、通义千问、Kimi、智谱、OpenRouter、LM Studio。可以起名，添加多个。")
        }
    }
    public static let builtins: [ProviderPreset] = [
        .init(id: "ollama", name: "Ollama（本机）", baseURL: "http://127.0.0.1:11434/v1", defaultModel: "qwen2.5:7b",
              needsKey: false, note: String(localized: "完全离线；需自行安装 Ollama 并拉取模型")),
        .init(id: "deepseek", name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-flash",
              needsKey: true, note: String(localized: "云端服务：会议内容将发送至 DeepSeek，请自行判断是否符合所在组织的数据政策")),
        .init(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4.1-mini",
              needsKey: true, note: String(localized: "云端服务")),
    ]
    /// Kept for callers that only need the built-in list.
    public static var all: [ProviderPreset] { builtins }
}

/// A named OpenAI-compatible service the user added (企业网关、通义千问、Kimi…). Several can coexist;
/// each keeps its own address, model and Keychain entry (keyed by `id`).
public struct CustomProvider: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var model: String
    public init(id: String = CustomProvider.newID(), name: String, baseURL: String = "", model: String = "") {
        self.id = id; self.name = name; self.baseURL = baseURL; self.model = model
    }
    public static func newID() -> String { "custom-" + UUID().uuidString.prefix(8).lowercased() }
    public static func isCustomID(_ id: String) -> Bool { id == "custom" || id.hasPrefix("custom-") }
    public var preset: ProviderPreset {
        ProviderPreset(id: id, name: name.isEmpty ? "自定义服务" : name, baseURL: baseURL, defaultModel: model, needsKey: true,
                       note: String(localized: "自定义（OpenAI 兼容）：任何兼容 /v1/chat/completions 的服务；本机服务不需要 Key 时可留空"))
    }
    /// The first free 「自定义服务 N」 name.
    public static func suggestedName(existing: [CustomProvider]) -> String {
        let taken = Set(existing.map(\.name))
        if !taken.contains("自定义服务") { return "自定义服务" }
        var n = 2
        while taken.contains("自定义服务 \(n)") { n += 1 }
        return "自定义服务 \(n)"
    }
}
