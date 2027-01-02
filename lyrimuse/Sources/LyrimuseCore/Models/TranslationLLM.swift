import Foundation
import LyrimuseCoreBase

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
        /// 外文界面用的名字;国内几家在中文界面另有中文名(设置界面 `displayName`)。
        public let name: String
        public let endpoint: String
        /// 换到这家时填进模型名的建议值;空 = 留给用户填(各家模型目录变得快,或者要看本机装了什么)。
        public let model: String
        public let keyPageURL: URL?
        /// 模型名候选里 `model` 之外的几个,拉不到这家的模型列表时用。
        var otherModels: [String] = []
        /// 同一家分大陆站、国际站两个地址时标是哪一站;国际站的 id 是大陆站的 id 加 `-intl`,在表里紧跟大陆站。只有一个地址的是 nil。
        public var site: Site? = nil

        /// 拉不到模型列表时给的候选。
        public var suggestedModels: [String] { ([model] + otherModels).filter { !$0.isEmpty } }

        public var isLocal: Bool { TranslationLLM.isLocalEndpoint(endpoint) }
    }

    public enum Site: Sendable { case mainland, international }

    public static let presets: [Preset] = [
        Preset(id: "openai", name: "OpenAI", endpoint: "https://api.openai.com/v1", model: "gpt-4o-mini",
               keyPageURL: URL(string: "https://platform.openai.com/api-keys"), otherModels: ["gpt-4.1-mini", "gpt-4.1-nano", "gpt-4o"]),
        Preset(id: "gemini", name: "Gemini", endpoint: "https://generativelanguage.googleapis.com/v1beta/openai",
               model: "gemini-2.5-flash-lite", keyPageURL: URL(string: "https://aistudio.google.com/apikey"),
               otherModels: ["gemini-2.5-flash"]),
        Preset(id: "claude", name: "Claude", endpoint: "https://api.anthropic.com/v1", model: "claude-haiku-5-5",
               keyPageURL: URL(string: "https://platform.claude.com/keys/api-keys"), otherModels: ["claude-sonnet-5-5"]),
        Preset(id: "deepseek", name: "DeepSeek", endpoint: "https://api.deepseek.com/v1", model: "deepseek-chat",
               keyPageURL: URL(string: "https://platform.deepseek.com/api_keys")),
        Preset(id: "openrouter", name: "OpenRouter", endpoint: "https://openrouter.ai/api/v1", model: "",
               keyPageURL: URL(string: "https://openrouter.ai/settings/keys")),
        Preset(id: "groq", name: "Groq", endpoint: "https://api.groq.com/openai/v1", model: "",
               keyPageURL: URL(string: "https://console.groq.com/keys"), otherModels: ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"]),
        Preset(id: "aiapi-network", name: "AI API (aiapi.network)", endpoint: "https://api.aiapi.network/v1", model: "glm-5.3-flash",
               keyPageURL: URL(string: "https://aiapi.network/keys"), otherModels: ["gpt-6.1-terra"]),
        Preset(id: "qwen", name: "Qwen", endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-flash",
               keyPageURL: URL(string: "https://bailian.console.aliyun.com/cn-beijing/model/settings/api-key"), otherModels: ["qwen-plus"],
               site: .mainland),
        Preset(id: "qwen-intl", name: "Qwen", endpoint: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", model: "qwen-flash",
               keyPageURL: URL(string: "https://modelstudio.console.alibabacloud.com/ap-southeast-1/settings/api-key"),
               otherModels: ["qwen-plus"], site: .international),
        Preset(id: "kimi", name: "Kimi", endpoint: "https://api.moonshot.cn/v1", model: "",
               keyPageURL: URL(string: "https://platform.kimi.com/console/api-keys"), site: .mainland),
        Preset(id: "kimi-intl", name: "Kimi", endpoint: "https://api.moonshot.ai/v1", model: "",
               keyPageURL: URL(string: "https://platform.kimi.ai/console/api-keys"), site: .international),
        Preset(id: "zhipu", name: "Zhipu GLM", endpoint: "https://open.bigmodel.cn/api/paas/v4", model: "glm-4-flash-250414",
               keyPageURL: URL(string: "https://bigmodel.cn/usercenter/proj-mgmt/apikeys"), otherModels: ["glm-4.5-flash"], site: .mainland),
        Preset(id: "zhipu-intl", name: "Z.ai", endpoint: "https://api.z.ai/api/paas/v4", model: "",
               keyPageURL: URL(string: "https://z.ai/manage-apikey/apikey-list"), site: .international),
        Preset(id: "siliconflow", name: "SiliconFlow", endpoint: "https://api.siliconflow.cn/v1", model: "",
               keyPageURL: URL(string: "https://cloud.siliconflow.cn/account/ak"), site: .mainland),
        Preset(id: "siliconflow-intl", name: "SiliconFlow", endpoint: "https://api.siliconflow.com/v1", model: "",
               keyPageURL: URL(string: "https://cloud.siliconflow.com/account/ak"), site: .international),
        Preset(id: "doubao", name: "Doubao", endpoint: "https://ark.cn-beijing.volces.com/api/v3", model: "",
               keyPageURL: URL(string: "https://ark.volcengine.com/region:cn-beijing/apiKey"), site: .mainland),
        Preset(id: "doubao-intl", name: "BytePlus ModelArk", endpoint: "https://ark.ap-southeast.bytepluses.com/api/v3", model: "",
               keyPageURL: URL(string: "https://ai.byteplus.com/ark/region:ap-southeast-1/apiKey"), site: .international),
        Preset(id: "ollama", name: "Ollama", endpoint: "http://localhost:11434/v1", model: "", keyPageURL: nil),
        Preset(id: "lmstudio", name: "LM Studio", endpoint: "http://localhost:1234/v1", model: "", keyPageURL: nil),
    ]

    /// 「服务」菜单里的顺序:中文界面大陆站在前,别的界面每一对里国际站在前(两站都列出来)。见 10 章决策 115。
    public static func menu(chineseUI: Bool) -> [Preset] {
        guard !chineseUI else { return presets }
        var out: [Preset] = []
        for p in presets {
            if p.site == .international, let last = out.last, last.site == .mainland, p.id == last.id + "-intl" {
                out.insert(p, at: out.count - 1)
            } else {
                out.append(p)
            }
        }
        return out
    }

    /// 菜单里的名字后面标哪一站:国际站一律标(外文界面里自有品牌名的,如 Z.ai,不标);大陆站只在外文界面标。
    public enum SiteMark: Equatable, Sendable { case none, mainland, international }

    public static func siteMark(_ preset: Preset, chineseUI: Bool) -> SiteMark {
        switch preset.site {
        case nil: return .none
        case .mainland?: return chineseUI ? .none : .mainland
        case .international?:
            if !chineseUI, let twin = mainlandTwin(of: preset), twin.name != preset.name { return .none }
            return .international
        }
    }

    /// 国际站对应的大陆站;别的预设是 nil。
    public static func mainlandTwin(of preset: Preset) -> Preset? {
        guard preset.site == .international, preset.id.hasSuffix("-intl") else { return nil }
        let id = String(preset.id.dropLast("-intl".count))
        return presets.first { $0.id == id && $0.site == .mainland }
    }

    /// 地址对得上哪个预设(去掉末尾的 `/`、`/chat/completions` 再比);对不上 = 自定义。
    public static func preset(for endpoint: String) -> Preset? {
        guard let chat = chatEndpoint(endpoint) else { return nil }
        return presets.first { chatEndpoint($0.endpoint) == chat }
    }

    /// 真正发请求的地址:补上 `/chat/completions`。只收 https 和发往本机的 http;带账号密码、查询参数、`#` 的不收(nil)。
    /// 只收 ASCII,主机名里不许有 `%`(百分号转义、IPv6 区域号):`host` 会把转义和 `xn--` 解成别的样子,引擎拿不到同一个主机名。
    public static func chatEndpoint(_ base: String) -> String? {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard base.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }),
              var c = URLComponents(string: base), let host = asciiHost(c), c.user == nil, c.password == nil,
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

    /// config.json 里记「用户手动关过大模型这一级」的键(只有 App 读写,引擎不看)。见 10 章决策 114。
    public static let userOffKey = "translate_llm_user_off"

    /// 改了地址、模型名或密钥之后,大模型这一级的开关要不要跟着动:nil = 不动。凑不齐了就关;头一次凑齐才开,用户手动关过
    /// (`userOff`)就不再自动开,要用户自己打开。见 10 章决策 114。
    public static func autoToggle(wasReady: Bool, ready: Bool, userOff: Bool) -> Bool? {
        guard wasReady != ready else { return nil }
        if ready, userOff { return nil }
        return ready
    }

    /// 诊断包要打码的主机名:自填的、不在本机的地址(自建网关、私人域名认得出是谁);预设和本机的是 nil。
    public static func redactableHost(_ endpoint: String) -> String? {
        guard chatEndpoint(endpoint) != nil, preset(for: endpoint) == nil, !isLocalEndpoint(endpoint),
              let host = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(asciiHost)
        else { return nil }
        return host
    }

    /// 地址在这台机器上:歌词不出去,不用密钥,列表里标「本机」。
    public static func isLocalEndpoint(_ base: String) -> Bool {
        guard chatEndpoint(base) != nil, let host = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(asciiHost)
        else { return false }
        return isLoopbackHost(host)
    }

    /// 密钥按哪个主机存(`TranslationLLMKeyring`):地址合规时是它的主机名,小写、不带端口和 IPv6 的方括号;不合规是 nil。
    /// 跟引擎 llmKeyHost 同一套,共用样例 shared/testdata/translate-llm/endpoints.json 的 `keyHost`。
    public static func keyHost(_ endpoint: String) -> String? {
        guard let chat = chatEndpoint(endpoint), var host = URLComponents(string: chat).flatMap(asciiHost)?.lowercased()
        else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }

    /// 三项凑齐了才算能用(引擎 llmAccount 同一条件):地址合规、模型名不空、发往别处时填了密钥。
    public static func isReady(endpoint: String, model: String, key: String) -> Bool {
        chatEndpoint(endpoint) != nil && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!key.isEmpty || isLocalEndpoint(endpoint))
    }

    // MARK: 模型名候选

    /// 拉模型列表用的那一份地址和密钥:地址按 `chatEndpoint` 归一,缓存按它认。
    public struct ModelsAccount: Hashable, Sendable {
        public let endpoint: String
        public let key: String
    }

    /// 能不能拉模型列表:地址合规,发往别处时填了密钥(同 `isReady`,只是不要模型名)。
    public static func modelsAccount(endpoint: String, key: String) -> ModelsAccount? {
        guard let chat = chatEndpoint(endpoint), !key.isEmpty || isLocalEndpoint(endpoint) else { return nil }
        return ModelsAccount(endpoint: chat, key: key)
    }

    /// 「模型」那一项的候选:拉到的列表,拉不到或是空的就用这家预设的建议值;输入框里现有的名字不在里面时排在最前,
    /// 选单里看得见它、也不会被换掉。
    public static func candidateModels(listed: [String]?, endpoint: String, current: String) -> [String] {
        var models = listed ?? []
        if models.isEmpty { models = preset(for: endpoint)?.suggestedModels ?? [] }
        let current = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, !models.contains(current) { models.insert(current, at: 0) }
        return models
    }

    /// 拉一次模型列表的结果。
    public enum ModelsOutcome: Equatable, Sendable {
        case listed([String])
        case failed(TranslationServiceFailure)
    }

    /// 拉起引擎子命令 `list-llm-models`(引擎 translate_llm_models.go):`GET {地址}/models`,滤掉不能对话的模型。
    /// 密钥只走标准输入,同 `TranslationServiceTester`。
    public enum ModelLister {
        public static let command = "list-llm-models"
        /// 比引擎自己的等待上限(15 秒)长,超时由引擎报。
        public static let timeout: TimeInterval = 20

        struct Request: Encodable {
            let endpoint: String
            let key: String
        }

        /// 引擎 llmModelsReply。
        struct Reply: Decodable {
            let ok: Bool
            let kind: String?
            let models: [String]?
        }

        static func outcome(from output: Data) -> ModelsOutcome {
            guard let reply = try? JSONDecoder().decode(Reply.self, from: output) else { return .failed(.service) }
            guard reply.ok else { return .failed(reply.kind.flatMap(TranslationServiceFailure.init(rawValue:)) ?? .service) }
            return .listed(reply.models ?? [])
        }

        /// 会等子进程跑完,别在主线程调。
        public static func run(_ account: ModelsAccount, engine: String, environment: [String: String]?,
                               timeout: TimeInterval = timeout) -> ModelsOutcome {
            guard let input = try? JSONEncoder().encode(Request(endpoint: account.endpoint, key: account.key)),
                  let result = ProcessRunner.run(engine, [command], timeout: timeout, environment: environment, input: input)
            else { return .failed(.service) }
            if result.timedOut { return .failed(.unreachable) }
            return outcome(from: result.stdout)
        }
    }

    public enum Field: Equatable, Sendable { case endpoint, model, key }

    /// 还没填好的头一项(点开关引过来时光标放这里);都填好了是 nil。
    public static func focusField(endpoint: String, model: String, key: String) -> Field? {
        if chatEndpoint(endpoint) == nil { return .endpoint }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .model }
        return isReady(endpoint: endpoint, model: model, key: key) ? nil : .key
    }

    /// 地址里写的那个主机名(`encodedHost`:`xn--` 不解码、转义不还原);空的、带 `%` 的是 nil。
    private static func asciiHost(_ c: URLComponents) -> String? {
        guard let host = c.encodedHost, !host.isEmpty, !host.contains("%") else { return nil }
        return host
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
