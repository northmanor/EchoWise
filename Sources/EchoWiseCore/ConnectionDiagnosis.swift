import Foundation

/// Turns a model-connection failure into "what happened" + "what to do", specific to the chosen service.
public struct ConnectionDiagnosis: Error, Equatable, Sendable {
    public var title: String
    public var detail: String          // the raw technical message, for copy / support
    public var suggestions: [String]
    /// A ready-to-copy terminal command that fixes the most likely cause (shown with a 复制 button).
    public var command: String?

    public init(title: String, detail: String, suggestions: [String], command: String? = nil) {
        self.title = title; self.detail = detail; self.suggestions = suggestions; self.command = command
    }

    public static func diagnose(_ error: Error, presetID: String, baseURL: String, model: String) -> ConnectionDiagnosis {
        let raw = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let isOllama = presetID == "ollama"
        let url = URL(string: baseURL)
        let isLocal = ["127.0.0.1", "localhost", "::1"].contains(url?.host?.lowercased() ?? "")
        let keyHint = "API Key"
        var s: [String] = []
        let cmd: String? = nil

        func d(_ title: String) -> ConnectionDiagnosis { ConnectionDiagnosis(title: title, detail: raw, suggestions: s, command: cmd) }

        switch error {
        case PipelineError.missingConfig:
            s = ["检查「服务地址」是否完整，例如 https://api.deepseek.com/v1（要以 http:// 或 https:// 开头）。"]
            return d("配置不完整")

        case PipelineError.network(let code, _, _):
            switch URLError.Code(rawValue: code) {
            case .cannotConnectToHost, .networkConnectionLost:
                if isOllama {
                    s = ["Ollama 没有运行：打开 Ollama 应用（菜单栏出现羊驼图标），或在终端运行 ollama serve。",
                         "服务地址默认是 http://127.0.0.1:11434/v1。"]
                    return d("连不上 Ollama")
                }
                s = isLocal ? ["本机服务没有运行，或端口填错了。"]
                            : ["服务器拒绝连接：检查服务地址和端口是否正确。", "公司网络可能拦截了这个地址，可以换个网络或联系 IT。"]
                return d("连不上服务")
            case .cannotFindHost, .dnsLookupFailed:
                s = ["服务地址里的域名写错了，或这个域名不存在：请逐字核对服务地址。",
                     "如果在用公司 VPN / 代理，确认它允许访问这个域名。"]
                return d("找不到这个服务器地址")
            case .notConnectedToInternet:
                s = ["这台 Mac 现在没有联网：检查 Wi‑Fi 或网线后重试。"]
                return d("没有网络连接")
            case .timedOut:
                s = ["服务响应太慢：稍后重试，或检查网络 / 代理。",
                     isOllama ? "模型首次加载需要时间，本机内存不足时会更慢，可以换一个更小的模型。" : "服务可能正在高峰期，过几分钟再试。",
                     "长会议（1 小时以上）写「纠错还原稿」「完整版」可能要 15 分钟以上：可以重试，改用更快的模型，或这次少勾「纠错还原稿」。"]
                return d("连接超时")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                s = ["HTTPS 证书校验失败：公司网络的代理可能在替换证书，请联系 IT 或换个网络。",
                     "确认服务地址用的是该服务官方提供的 https 地址。"]
                return d("安全连接失败")
            case .appTransportSecurityRequiresSecureConnection:
                s = ["远程服务必须使用 https:// 地址（只有本机 127.0.0.1 / localhost 可以用 http://）。"]
                return d("不允许使用不安全的 http 连接")
            default:
                s = ["检查网络和服务地址后重试。"]
                return d("网络错误")
            }

        case PipelineError.notConnected:
            s = ["检查网络和服务地址后重试。"]
            return d("连不上服务")

        case PipelineError.http(let code, let body):
            let lower = body.lowercased()
            switch code {
            case 401:
                s = ["\(keyHint) 不对或已失效：到服务商后台重新复制或新建一个 Key。", "注意不要多复制空格或换行。"]
                return d("认证失败（\(keyHint) 无效）")
            case 403:
                s = ["这个 \(keyHint) 没有调用权限：确认账号已开通 API 服务、Key 未被禁用。",
                     "企业账号可能被管理员限制了可用模型，请联系管理员。"]
                return d("没有访问权限")
            case 402:
                s = ["账户余额不足或未开通付费：到服务商后台充值后再试。"]
                return d("余额不足")
            case 404:
                if lower.contains("model") {
                    s = isOllama ? ["本机没有这个模型：在终端运行 ollama pull \(model)，或把模型名改成 ollama list 里已有的。"]
                                 : ["模型名「\(model)」不存在或写错了：请到服务商文档里核对模型名。"]
                    return d("找不到模型")
                }
                s = ["服务地址的路径不对：一般要以 /v1 结尾，例如 \(isOllama ? "http://127.0.0.1:11434/v1" : "https://api.deepseek.com/v1")。",
                     "EchoWise 会在服务地址后面自动加 /chat/completions，不要重复填写。"]
                return d("接口地址不对（404）")
            case 400, 422:
                if lower.contains("model") {
                    s = ["模型名「\(model)」可能写错了，或你的账号不能使用它：请核对模型名。"]
                    return d("模型名不可用")
                }
                s = ["服务拒绝了请求：核对模型名，并确认该服务兼容 OpenAI Chat Completions 接口。"]
                return d("请求被拒绝（\(code)）")
            case 429:
                s = ["请求太频繁或额度已用完：等一会儿再试，或到服务商后台查看额度。"]
                return d("请求过多 / 额度不足")
            case 500...599:
                s = ["服务商那边出了问题，不是你的配置问题：过几分钟再试。"]
                return d("服务暂时不可用（\(code)）")
            default:
                s = ["核对服务地址、模型名和 \(keyHint) 后重试。"]
                return d("服务返回错误（\(code)）")
            }

        case PipelineError.badModelOutput(let msg) where msg.contains("截断") || msg.contains("JSON"):
            s = ["模型的回答太长、被服务的输出长度上限截断了。可以换一个输出上限更大的模型重试；会议较长时，也可以先少勾「纠错还原稿」。"]
            return d("模型回答被截断")
        case PipelineError.badModelOutput:
            s = ["服务地址指向的不是大模型接口（或不兼容 OpenAI 格式）：核对服务地址，一般以 /v1 结尾。"]
            return d("服务返回的内容无法识别")

        default:
            s = ["核对配置后重试；如果一直失败，可以把下面的错误信息发给技术支持。"]
            return d("连接失败")
        }
    }
}
