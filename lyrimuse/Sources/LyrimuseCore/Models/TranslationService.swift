import Foundation
import LyrimuseCoreBase

/// 翻译来源里能填密钥的那几家(`TranslationEngine.keyService`)。rawValue 跟引擎 translate_userkey.go 的
/// userKeyService* 逐字相同。密钥在钥匙串里(`CredentialVault`)。见 10 章决策 94。
public enum TranslationService: String, CaseIterable, Identifiable, Sendable {
    case microsoft, deepl, niutrans, llm, google
    public var id: Self { self }

    /// 不填密钥就用不了。Google 的密钥可选:没填时那一级走免费接口,开关照样能开。见 10 章决策 97。
    /// 大模型要不要密钥看地址(发往本机的不要),能不能用由 `TranslationLLM.isReady` 判断。
    public var keyRequired: Bool { self != .google && self != .llm }

    /// 必须填密钥的那几家。
    public static var keyRequiredCases: [TranslationService] { allCases.filter(\.keyRequired) }

    /// 密钥在 config.json / 保险箱里的键。
    public var configKey: String {
        switch self {
        case .microsoft: return "translate_microsoft_key"
        case .deepl: return "translate_deepl_key"
        case .niutrans: return "translate_niutrans_key"
        case .google: return "translate_google_key"
        case .llm: return "translate_llm_key"
        }
    }

    /// 去哪儿拿密钥。大模型按地址认出的那一家(`TranslationLLM.Preset.keyPageURL`)。
    public var keyPageURL: URL? {
        switch self {
        case .microsoft: return URL(string: "https://learn.microsoft.com/azure/ai-services/translator/how-to/create-translator-resource")
        case .deepl: return URL(string: "https://www.deepl.com/your-account/keys")
        case .niutrans: return URL(string: "https://niutrans.com/cloud/account_info/info")
        case .google: return URL(string: "https://console.cloud.google.com/apis/credentials")
        case .llm: return nil
        }
    }

    /// Azure 门户里区域有两种写法(`East Asia` / `eastasia`),请求头只认后一种。
    public static func normalizedRegion(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }
}

/// 翻译服务这一次为什么没翻成。rawValue 跟引擎 translate_userkey.go 的 userKeyFail* 逐字相同。
public enum TranslationServiceFailure: String, CaseIterable, Sendable {
    /// 密钥(或 Azure 区域)被拒。
    case auth
    /// 额度用完。
    case quota
    /// 小牛翻译:密钥无效和额度不足是同一个错误码。
    case authOrQuota = "auth_quota"
    /// 请求太频繁。
    case rate
    /// 不支持当前译文语言。
    case language
    /// 连不上。
    case unreachable
    /// 服务端出错、返回读不懂、子进程没跑成。
    case service
    /// 大模型:地址或模型名不对(含没填)。
    case model
    /// 大模型:回了话,但没照要求的格式回(测试时才报,正式翻译交给下一级)。
    case format
    /// 大模型:服务不对所在的国家或地区开放(OpenAI 403 unsupported_country_region_territory、Gemini「User location is not supported」)。
    case region
}

/// 引擎落盘的「自填密钥的翻译服务被拒」(`lyrimuse-translate-status.json`,引擎 translate_userkey_status.go 写):只在密钥被拒、
/// 额度用完时存在。形状两边一起改,样例在 shared/testdata/translate-status/,两边测试各读一遍。
public enum TranslationServiceStatus {
    public static let fileName = "lyrimuse-translate-status.json"
    /// 只认这个版本(引擎 userKeyStatusSchema),别的版本当作没有状态。
    public static let currentSchema = 1

    public struct Info: Decodable, Equatable, Sendable {
        public let schema: Int
        public let service: String
        public let kind: String
        /// 第一次被拒的时刻(unix 秒)。
        public let since: Int64

        public init(schema: Int, service: String, kind: String, since: Int64) {
            self.schema = schema
            self.service = service
            self.kind = kind
            self.since = since
        }
    }

    public static func parse(_ data: Data) -> Info? {
        guard let info = try? JSONDecoder().decode(Info.self, from: data), info.schema == currentSchema,
              TranslationServiceFailure(rawValue: info.kind) != nil else { return nil }
        return info
    }

    /// 设置页这一家的那一行该报哪种失败:状态文件只记一家,记的不是它就不报;换了密钥时撤掉的那一次(`dismissedSince`)不再报。
    public static func shown(_ info: Info?, service: TranslationService, dismissedSince: Int64?) -> TranslationServiceFailure? {
        guard let info, info.service == service.rawValue, info.since != dismissedSince else { return nil }
        return TranslationServiceFailure(rawValue: info.kind)
    }
}

/// 「测试」按钮:拉起引擎子命令 `test-translation-service`,请求、解析、归类都跟正式翻译同一段代码。
/// 密钥只走标准输入:命令行参数和环境变量别的进程看得到。
public enum TranslationServiceTester {
    public static let command = "test-translation-service"
    /// 比引擎自己的等待上限长,超时由引擎报。大模型那一家引擎等 120 秒:发出去最多 60 秒(本机模型头一次要先载入),
    /// 之前排在本机服务后面最多再等一次在飞的请求(引擎 `translationTestTimeoutFor`)。
    public static func timeout(for service: String) -> TimeInterval {
        service == TranslationService.llm.rawValue ? 135 : 20
    }

    public struct Request: Encodable, Equatable, Sendable {
        public var service: String
        public var key: String
        public var region: String
        /// 给假服务器验证用,引擎只认回环地址;nil = 官方地址。
        public var endpoint: String?
        /// 大模型:设置里填的地址、模型名。
        public var llmEndpoint: String?
        public var llmModel: String?

        enum CodingKeys: String, CodingKey {
            case service, key, region, endpoint
            case llmEndpoint = "llm_endpoint"
            case llmModel = "llm_model"
        }

        public init(service: TranslationService, key: String, region: String = "", endpoint: String? = nil,
                    llmEndpoint: String? = nil, llmModel: String? = nil) {
            self.service = service.rawValue
            self.key = key
            self.region = region
            self.endpoint = endpoint
            self.llmEndpoint = llmEndpoint
            self.llmModel = llmModel
        }
    }

    /// 引擎 translationTestReply。
    struct Reply: Decodable {
        let ok: Bool
        let kind: String?
    }

    /// nil = 通了。
    static func failure(from output: Data) -> TranslationServiceFailure? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: output) else { return .service }
        if reply.ok { return nil }
        return reply.kind.flatMap(TranslationServiceFailure.init(rawValue:)) ?? .service
    }

    /// 会等子进程跑完,别在主线程调。nil = 通了。
    public static func run(_ request: Request, engine: String, environment: [String: String]?) -> TranslationServiceFailure? {
        guard let input = try? JSONEncoder().encode(request),
              let result = ProcessRunner.run(engine, [command], timeout: timeout(for: request.service), environment: environment,
                                             input: input),
              !result.timedOut else { return .service }
        return failure(from: result.stdout)
    }
}

/// `debug/translation-service?service=…&state=…`:设置页「翻译来源」里展开这一家的密钥那几行,当作这种状态来画,不写配置和钥匙串。
/// 带 `endpoint=<回环地址>` 时拿一把假密钥对那台假服务器真跑一次「测试」。
public struct TranslationServicePreview: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// 没填密钥。
        case empty
        /// 填过密钥。
        case saved
        /// 正在测试。
        case testing
        /// 测试通过。
        case ok
        case failed(TranslationServiceFailure)
        /// 只展开这一家,密钥那行照钥匙串里真实的画,保存、更改、清除都走真路径。
        case live

        public var rawValue: String {
            switch self {
            case .empty: return "empty"
            case .saved: return "saved"
            case .testing: return "testing"
            case .ok: return "ok"
            case .live: return "live"
            case .failed(let failure): return failure.rawValue
            }
        }

        public init?(rawValue: String) {
            switch rawValue {
            case "empty": self = .empty
            case "saved": self = .saved
            case "testing": self = .testing
            case "ok": self = .ok
            case "live": self = .live
            default:
                guard let failure = TranslationServiceFailure(rawValue: rawValue) else { return nil }
                self = .failed(failure)
            }
        }
    }

    public var service: TranslationService
    public var state: State
    public var endpoint: String?

    public init(service: TranslationService, state: State = .saved, endpoint: String? = nil) {
        self.service = service
        self.state = state
        self.endpoint = endpoint
    }

    /// 只收 http 的回环地址。
    public static func isLoopbackEndpoint(_ text: String) -> Bool {
        guard let c = URLComponents(string: text), c.scheme == "http", let host = c.host else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }
}

extension TranslationService {
    /// 把服务名填进「译文由 %@ 提供」这类模板。服务名是汉字、假名,紧挨着的模板字也是时,两侧的空格去掉
    /// (「译文由小牛翻译提供」);拉丁名照旧空开(「译文由 DeepL 提供」)。
    public static func attribution(template: String, name: String) -> String {
        let parts = template.components(separatedBy: "%@")
        guard parts.count == 2, let first = name.unicodeScalars.first, let last = name.unicodeScalars.last else {
            return String(format: template, name)
        }
        let han = CharacterSet.hanLike
        var before = parts[0], after = parts[1]
        if han.contains(first), before.hasSuffix(" "), let c = before.dropLast().unicodeScalars.last, han.contains(c) {
            before.removeLast()
        }
        if han.contains(last), after.hasPrefix(" "), let c = after.dropFirst().unicodeScalars.first, han.contains(c) {
            after.removeFirst()
        }
        return before + name + after
    }
}
