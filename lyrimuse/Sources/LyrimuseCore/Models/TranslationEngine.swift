import Foundation
import LyrimuseCoreBase

/// 设置 › 歌词 › 语言 › 翻译来源:没有译文时按顺序问的各家翻译。rawValue 跟引擎 translate_engines.go 的来源 id 逐字相同,
/// 声明顺序就是默认顺序(引擎 translationEngineDefaultOrder 同序)。规则见 10 章决策 96。
public enum TranslationEngine: String, CaseIterable, Identifiable, Sendable {
    case apple, microsoft, deepl, niutrans, llm, google, bergamot, mymemory
    public var id: Self { self }

    /// 一定在本机翻译,歌词不发出去。大模型那一级看地址(`isLocal(llmEndpoint:)`)。
    public var isLocal: Bool { self == .apple || self == .bergamot }

    /// 按设置里大模型的地址算:发往本机的大模型也算本机。
    public func isLocal(llmEndpoint: String) -> Bool {
        self == .llm ? TranslationLLM.isLocalEndpoint(llmEndpoint) : isLocal
    }

    /// 能填密钥的那几家;`keyRequired` 为假的(Google)不填也能用。
    public var keyService: TranslationService? { TranslationService(rawValue: rawValue) }

    /// 没填密钥时开不了。
    public var needsKey: Bool { keyService?.keyRequired ?? false }

    /// 没填好(密钥,或大模型的地址、模型名)时开不了:打开时先展开填写区。
    public var needsSetup: Bool { needsKey || self == .llm }
}

/// features.json `lyrics_translation_engines` 里的一行。id 用字符串:更新的版本加的来源这一版不认识,原样带着写回。
public struct TranslationEngineEntry: Codable, Equatable, Sendable {
    public var id: String
    public var on: Bool

    public init(id: String, on: Bool) {
        self.id = id
        self.on = on
    }

    public init(_ engine: TranslationEngine, on: Bool) { self.init(id: engine.rawValue, on: on) }

    public var engine: TranslationEngine? { TranslationEngine(rawValue: id) }
}

/// 那张列表的读、补全、排序。
public enum TranslationEngineList {
    /// 读进来的列表补成完整的一份:重复的去掉,没写到的已知来源按关补在末尾,不认识的 id 原位保留。引擎同一条规则
    /// (没写到的按关)。
    public static func completed(_ entries: [TranslationEngineEntry]) -> [TranslationEngineEntry] {
        var seen = Set<String>()
        var out: [TranslationEngineEntry] = []
        for entry in entries {
            let id = entry.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let known = TranslationEngine(rawValue: id) != nil
            guard seen.insert(known ? id : entry.id).inserted else { continue }
            out.append(TranslationEngineEntry(id: known ? id : entry.id, on: entry.on))
        }
        return out + TranslationEngine.allCases.filter { !seen.contains($0.rawValue) }.map { TranslationEngineEntry($0, on: false) }
    }

    /// 没有列表时由旧的三个键推出来:「Bergamot 本机翻译」、「只用本机翻译」、「使用自己的翻译服务」选中的那家。
    /// 跟引擎 legacyTranslationEngines 同一套规则,两边共用样例 shared/testdata/translate-engines/migration.json。
    public static func migrated(bergamot: Bool?, onDeviceOnly: Bool?, service: String?) -> [TranslationEngineEntry] {
        let online = !(onDeviceOnly ?? false)
        let picked = (service ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return TranslationEngine.allCases.map { engine in
            switch engine {
            case .apple: return TranslationEngineEntry(engine, on: true)
            case .bergamot: return TranslationEngineEntry(engine, on: bergamot ?? false)
            case .google, .mymemory: return TranslationEngineEntry(engine, on: online)
            case .microsoft, .deepl, .niutrans: return TranslationEngineEntry(engine, on: online && picked == engine.rawValue)
            // 旧的「使用自己的翻译服务」下拉里没有大模型。
            case .llm: return TranslationEngineEntry(engine, on: false)
            }
        }
    }

    /// 把显示着的第 `from` 行挪到第 `to` 行(0 起),没显示的各项原位不动。
    public static func moved(_ entries: [TranslationEngineEntry], visible: Set<TranslationEngine>, from: Int, to: Int) -> [TranslationEngineEntry] {
        ReorderDrag.moved(entries, isVisible: { $0.engine.map(visible.contains) ?? false }, from: from, to: to)
    }

    /// 列出来的里没开的那几家,按固定次序。
    public static func disabled(listed: Set<TranslationEngine>, enabled: [TranslationEngine]) -> [TranslationEngine] {
        TranslationEngine.allCases.filter { listed.contains($0) && !enabled.contains($0) }
    }

    /// 这一家在不在「翻译来源」里列出。小牛翻译注册要中国实名、控制台只有中文,非中文界面收起;开着或填过密钥的照常列出。
    /// 收起的一行留在 `lyrics_translation_engines` 里,位置和开关不动。
    public static func listed(_ engine: TranslationEngine, chineseUI: Bool, on: Bool, hasKey: Bool) -> Bool {
        engine != .niutrans || chineseUI || on || hasKey
    }

    public static func setting(_ entries: [TranslationEngineEntry], _ engine: TranslationEngine, on: Bool) -> [TranslationEngineEntry] {
        entries.map { $0.engine == engine ? TranslationEngineEntry(engine, on: on) : $0 }
    }

    /// 歌词会去哪儿,「无译文时自动翻译」的副标题按它写。`engines` 是开着、真能用的那几家,按顺序;
    /// 本机和联网都有时统一归 `mixed`,先后由用户拖的顺序定,副标题不替它说哪家在前。
    public enum Reach: Equatable, Sendable {
        case none, localOnly, mixed, online
    }

    public static func reach(_ engines: [TranslationEngine], isLocal: (TranslationEngine) -> Bool = \.isLocal) -> Reach {
        guard let first = engines.first else { return .none }
        if engines.allSatisfy(isLocal) { return .localOnly }
        return engines.contains(where: isLocal) ? .mixed : .online
    }

    /// 台语歌译成中文时汉字行只交大模型,跟引擎 translate_dialect.go 的 translationDialectEngines 必须同步改
    /// (见 10 章决策 118)。大模型没开好时这首拿不到机翻。`target` 是译文的目标语言代码。
    public static func dialectWaitsForLLM(songLanguage: PreviewSongLanguage, target: String, llmOn: Bool) -> Bool {
        songLanguage == .hokkien && !llmOn && UILanguage.isChineseFamilyTag(target)
    }
}
