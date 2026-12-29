import Foundation

/// 一个方向(「ja → en」)的 Bergamot 翻译模型:要下哪几个文件、落盘叫什么。
public struct BergamotModelPack: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        /// 模型目录里的文件名;源和目标共用一份词表时是两个。
        public let names: [String]
        public let url: URL
        public let downloadSize: Int64
        public let downloadSHA256: String
        public let unpackedSize: Int64
        public let unpackedSHA256: String

        public init(names: [String], url: URL, downloadSize: Int64, downloadSHA256: String, unpackedSize: Int64, unpackedSHA256: String) {
            self.names = names
            self.url = url
            self.downloadSize = downloadSize
            self.downloadSHA256 = downloadSHA256
            self.unpackedSize = unpackedSize
            self.unpackedSHA256 = unpackedSHA256
        }
    }

    public let source: String
    public let target: String
    public let version: String
    public let files: [File]

    public init(source: String, target: String, version: String, files: [File]) {
        self.source = source
        self.target = target
        self.version = version
        self.files = files
    }

    /// 模型目录名,helper 也按它找。
    public var id: String { "\(source)-\(target)" }
    public var downloadSize: Int64 { files.reduce(0) { $0 + $1.downloadSize } }
    public var unpackedSize: Int64 { files.reduce(0) { $0 + $1.unpackedSize * Int64($1.names.count) } }
}

/// Bergamot 模型的内置清单(生成的那份见 `BergamotModelCatalog+Generated.swift`)和「从哪种语言翻到哪种语言要哪几个模型」。
/// 模型都以英语为中心:源和目标都不是英语时要两个,先翻成英语再翻过去。见 10 章决策 95。
public enum BergamotModelCatalog {
    /// 模型目录里必须齐的四个文件,跟 lyrics-translate-bergamot.mm 的 `installed` 同一份名单。
    public static let fileNames = ["model.bin", "srcvocab.spm", "trgvocab.spm", "lex.bin"]
    static let downloadBase = "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models-v2/"

    public static let packs: [String: BergamotModelPack] = parse(generatedTable)

    /// 生成表的格式见生成脚本写在那份文件头上的说明。有一行对不上就整个方向不要。
    static func parse(_ table: String) -> [String: BergamotModelPack] {
        var out: [String: BergamotModelPack] = [:]
        var head: [String] = []
        var files: [BergamotModelPack.File] = []
        func flush() {
            guard head.count == 3, files.flatMap(\.names).sorted() == fileNames.sorted() else { return }
            let pack = BergamotModelPack(source: head[0], target: head[1], version: head[2], files: files)
            out[pack.id] = pack
        }
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: " ").map(String.init)
            if !line.hasPrefix(" ") {
                flush()
                head = fields
                files = []
            } else if fields.count == 6, let url = URL(string: downloadBase + fields[1]),
                      let size = Int64(fields[2]), let unpacked = Int64(fields[4]) {
                files.append(.init(names: fields[0].split(separator: ",").map(String.init), url: url,
                                   downloadSize: size, downloadSHA256: fields[3],
                                   unpackedSize: unpacked, unpackedSHA256: fields[5]))
            }
        }
        flush()
        return out
    }

    /// 归成清单里用的语言代码:中文只分简繁,其余去掉地区。跟 helper 的 `modelLang` 同一套。
    public static func modelLanguage(_ code: String) -> String {
        let c = code.lowercased().replacingOccurrences(of: "_", with: "-")
        if c.hasPrefix("zh-hant") || c == "zh-tw" || c == "zh-hk" { return "zh-Hant" }
        if c == "zh" || c.hasPrefix("zh-") { return "zh-Hans" }
        return c.split(separator: "-").first.map(String.init) ?? c
    }

    /// 从 source 翻到 target 要的模型,一个或两个;翻不了返回空。
    public static func route(from source: String, to target: String) -> [BergamotModelPack] {
        let s = modelLanguage(source), t = modelLanguage(target)
        guard base(s) != base(t) else { return [] }
        if let direct = packs["\(s)-\(t)"] { return [direct] }
        guard let first = packs["\(s)-en"], let second = packs["en-\(t)"] else { return [] }
        return [first, second]
    }

    /// 能翻成 target 的源语言代码,没排序。
    public static func sources(for target: String) -> [String] {
        Set(packs.values.map(\.source)).filter { !route(from: $0, to: target).isEmpty }.sorted()
    }

    /// 删掉 source 那一格自己的模型(route 的第一个)之后,还有哪些已经下载好的源语言跟着翻不成 target:它们借道的正是这一个,
    /// 例如删英语格的「英 → 中」,日语、韩语就只剩「→ 英」那半段。`installed` 是已下载的模型 id。
    public static func sourcesLost(removing source: String, to target: String, installed: Set<String>) -> [String] {
        guard let removed = route(from: source, to: target).first else { return [] }
        let own = modelLanguage(source)
        return sources(for: target).filter { other in
            guard modelLanguage(other) != own else { return false }
            let needed = route(from: other, to: target).map(\.id)
            return needed.contains(removed.id) && installed.isSuperset(of: needed)
        }
    }

    private static func base(_ code: String) -> Substring { code.prefix { $0 != "-" } }
}
