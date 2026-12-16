import Foundation

/// 翻译来源里的「大模型」那一级:走 OpenAI 兼容的 `/chat/completions`,用户填地址、模型名,发往别处时再填密钥。
/// 地址规则跟引擎 translate_llm.go 的 llmChatEndpoint 同一套,两边共用样例 shared/testdata/translate-llm/endpoints.json。
/// 见 10 章决策 106。
public enum TranslationLLM {
    /// 地址、模型名在 config.json 里的键;密钥是 `TranslationService.llm.configKey`。
    public static let endpointKey = "translate_llm_endpoint"
    public static let modelKey = "translate_llm_model"

    /// 填写区「服务」下拉里的一项:选了就把地址、建议的模型名填上。预设不单独存,由地址认回来(`preset(for:)`)。
    public struct Preset: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let endpoint: String
        /// 换到这家时填进模型名的建议值;空 = 留给用户填(各家模型目录变得快,或者要看本机装了什么)。
        public let model: String
        public let keyPageURL: URL?

        public var isLocal: Bool { TranslationLLM.isLocalEndpoint(endpoint) }
    }

    public static let presets: [Preset] = [
        Preset(id: "openai", name: "OpenAI", endpoint: "https://api.openai.com/v1", model: "gpt-4o-mini",
               keyPageURL: URL(string: "https://platform.openai.com/api-keys")),
        Preset(id: "gemini", name: "Gemini", endpoint: "https://generativelanguage.googleapis.com/v1beta/openai",
               model: "gemini-2.5-flash-lite", keyPageURL: URL(string: "https://aistudio.google.com/apikey")),
        Preset(id: "deepseek", name: "DeepSeek", endpoint: "https://api.deepseek.com/v1", model: "deepseek-chat",
               keyPageURL: URL(string: "https://platform.deepseek.com/api_keys")),
        Preset(id: "openrouter", name: "OpenRouter", endpoint: "https://openrouter.ai/api/v1", model: "",
               keyPageURL: URL(string: "https://openrouter.ai/settings/keys")),
        Preset(id: "groq", name: "Groq", endpoint: "https://api.groq.com/openai/v1", model: "",
               keyPageURL: URL(string: "https://console.groq.com/keys")),
        Preset(id: "ollama", name: "Ollama", endpoint: "http://localhost:11434/v1", model: "", keyPageURL: nil),
        Preset(id: "lmstudio", name: "LM Studio", endpoint: "http://localhost:1234/v1", model: "", keyPageURL: nil),
    ]

    /// 地址对得上哪个预设(去掉末尾的 `/`、`/chat/completions` 再比);对不上 = 自定义。
    public static func preset(for endpoint: String) -> Preset? {
        guard let chat = chatEndpoint(endpoint) else { return nil }
        return presets.first { chatEndpoint($0.endpoint) == chat }
    }

    /// 真正发请求的地址:补上 `/chat/completions`。只收 https 和发往本机的 http;带账号密码、查询参数、`#` 的不收(nil)。
    public static func chatEndpoint(_ base: String) -> String? {
        guard var c = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { return nil }
        switch c.scheme?.lowercased() {
        case "https": break
        case "http": guard isLoopbackHost(host) else { return nil }
        default: return nil
        }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        c.scheme = c.scheme?.lowercased()
        c.percentEncodedPath = path
        return c.string
    }

    /// 地址在这台机器上:歌词不出去,不用密钥,列表里标「本机」。
    public static func isLocalEndpoint(_ base: String) -> Bool {
        guard chatEndpoint(base) != nil, let host = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines))?.host
        else { return false }
        return isLoopbackHost(host)
    }

    /// 三项凑齐了才算能用(引擎 llmAccount 同一条件):地址合规、模型名不空、发往别处时填了密钥。
    public static func isReady(endpoint: String, model: String, key: String) -> Bool {
        chatEndpoint(endpoint) != nil && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!key.isEmpty || isLocalEndpoint(endpoint))
    }

    public enum Field: Equatable, Sendable { case endpoint, model, key }

    /// 还没填好的头一项(点开关引过来时光标放这里);都填好了是 nil。
    public static func focusField(endpoint: String, model: String, key: String) -> Field? {
        if chatEndpoint(endpoint) == nil { return .endpoint }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .model }
        return isReady(endpoint: endpoint, model: model, key: key) ? nil : .key
    }

    /// `localhost`、127.0.0.0/8、`::1`(引擎 guardIsLoopback)。
    static func isLoopbackHost(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        // ::ffff:127.x.x.x
        return bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff && bytes[12] == 127
    }
}
