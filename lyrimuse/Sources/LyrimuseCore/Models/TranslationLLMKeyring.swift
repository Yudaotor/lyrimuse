import Foundation

/// 大模型那一级的密钥按主机各存一把:钥匙串保险箱里 `translate_llm_keys` 是「主机 → 密钥」(主机见 `TranslationLLM.keyHost`)。
/// 界面上那一把(`ConfigStore.translateLLMKey`)永远是当前地址所在主机的;换地址时先把它记回旧主机,再取新主机的,
/// 新主机没存过就是空。发请求只用当前主机那一把,别的主机的密钥不随地址走。
///
/// config.json 里 `translate_llm_key_scope` 是 `host` 表示已经按主机分存:引擎(config.go resolveLLMKey)只认这张表,
/// 不再读单独一把的 `translate_llm_key`。没有这个标记的旧配置在读入时迁一次:那一把归到当时地址的主机下。见 10 章决策 112。
public struct TranslationLLMKeyring: Equatable, Sendable {
    public static let configKey = "translate_llm_keys"
    public static let scopeKey = "translate_llm_key_scope"
    public static let scopeHost = "host"
    /// 单独一把的旧键(`TranslationService.llm.configKey`),迁移后写空。
    public static let legacyKey = "translate_llm_key"
    /// 地址还不合规(空、写到一半)时填的密钥先记在这一格,填好地址后归到那个主机下。引擎不读这一格。
    static let pendingHost = ""

    /// 主机 → 密钥,值都去掉了首尾空白、不存空串。
    public private(set) var keys: [String: String]

    public init(keys: [String: String] = [:]) {
        self.keys = [:]
        for (host, key) in keys { put(key, host: host) }
    }

    /// 从叠好保险箱的整份配置读:还没打迁移标记时,单独一把的旧密钥归到 `endpoint` 的主机下(那个主机已经有一把时不覆盖)。
    public init(config raw: [String: Any], endpoint: String) {
        self.init(keys: raw[Self.configKey] as? [String: String] ?? [:])
        guard Self.needsMigration(raw) else { return }
        let legacy = (raw[Self.legacyKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let host = TranslationLLM.keyHost(endpoint) ?? Self.pendingHost
        if !legacy.isEmpty, keys[host] == nil { keys[host] = legacy }
    }

    /// 配置还没打按主机分存的标记。
    public static func needsMigration(_ raw: [String: Any]) -> Bool {
        raw[scopeKey] as? String != scopeHost
    }

    /// 存盘时大模型密钥那几项:整张表、迁移标记,单独一把的旧键写空(写空 = 从保险箱里删掉)。还没迁成(`migrated` 为 false:
    /// 钥匙串读不出,迁移留到下次)时只写单独一把 `legacy`、不打标记:标记一落盘引擎就只认按主机的表,保险箱里那一把没人用,
    /// 下次启动也不再迁。纯函数,selftest 覆盖。见 10 章决策 117。
    public func configFields(migrated: Bool, legacy: String) -> [String: Any] {
        guard migrated else { return [Self.legacyKey: legacy.trimmingCharacters(in: .whitespacesAndNewlines)] }
        return [Self.configKey: keys, Self.scopeKey: Self.scopeHost, Self.legacyKey: ""]
    }

    /// `endpoint` 所在主机存的那一把;没存过是空串。
    public func key(for endpoint: String) -> String {
        keys[TranslationLLM.keyHost(endpoint) ?? Self.pendingHost] ?? ""
    }

    /// 把 `endpoint` 所在主机的密钥记成 `key`;空串 = 删掉这个主机的。
    public mutating func set(_ key: String, for endpoint: String) {
        put(key, host: TranslationLLM.keyHost(endpoint) ?? Self.pendingHost)
    }

    /// 换地址:界面上那一把(`currentKey`)记回旧地址的主机,返回新地址的主机存的那一把。
    /// 旧地址不合规时填的那一把还没归属,跟到新地址的主机下;新主机已经存着一把时不搬,留在待归属那格:那一把多半是给
    /// 别的服务填的(选「自定义」粘了网关的密钥又选回原来那家),盖掉的话这家原来那把就没了。
    public mutating func switching(from old: String, to new: String, currentKey: String) -> String {
        set(currentKey, for: old)
        if TranslationLLM.keyHost(old) == nil, let host = TranslationLLM.keyHost(new), keys[host] == nil,
           let pending = keys.removeValue(forKey: Self.pendingHost) {
            keys[host] = pending
        }
        return key(for: new)
    }

    /// 这张表加上界面上那一把之后的样子(存盘、判有没有改动用)。
    public func merging(_ currentKey: String, for endpoint: String) -> TranslationLLMKeyring {
        var out = self
        out.set(currentKey, for: endpoint)
        return out
    }

    /// 存过密钥的预设(id)和预设以外的主机个数,给 debug/state 看,不带主机名和密钥。
    public var summary: (presets: [String], custom: Int) {
        let presetHosts = TranslationLLM.presets.compactMap { p in TranslationLLM.keyHost(p.endpoint).map { ($0, p.id) } }
        let byHost = Dictionary(presetHosts, uniquingKeysWith: { first, _ in first })
        let presets = keys.keys.compactMap { byHost[$0] }.sorted()
        return (presets, keys.keys.filter { byHost[$0] == nil }.count)
    }

    /// 诊断包要打码的主机名:表里存过密钥的、预设以外、不在本机的主机(自建网关、私人域名认得出是谁),排好序。
    /// 换过地址的话,引擎早先的日志里可能有它们;当前地址那个另由 `TranslationLLM.redactableHost` 收。
    public var redactableHosts: [String] {
        let presetHosts = Set(TranslationLLM.presets.compactMap { TranslationLLM.keyHost($0.endpoint) })
        return keys.keys.filter { $0 != Self.pendingHost && !presetHosts.contains($0) && !TranslationLLM.isLoopbackHost($0) }.sorted()
    }

    private mutating func put(_ key: String, host: String) {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        keys[host.lowercased()] = value.isEmpty ? nil : value
    }
}

/// `debug/translation-llm` 要改的几项,nil = 不动。预设在解析时换成它的地址。
public struct TranslationLLMDebugEdit: Equatable, Sendable {
    public var endpoint: String?
    public var model: String?
    /// 给当前主机存的密钥;空串 = 删掉这个主机的。
    public var key: String?

    public init(endpoint: String? = nil, model: String? = nil, key: String? = nil) {
        self.endpoint = endpoint
        self.model = model
        self.key = key
    }
}
