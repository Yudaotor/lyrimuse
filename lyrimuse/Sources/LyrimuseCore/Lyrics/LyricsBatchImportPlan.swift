import Foundation

/// 「导入歌词文件夹」预览清单:引擎认出来的每一组文件,以及按导入方式和用户的勾选算出归到哪一段、实际会导入哪几组。
/// 面板上的数字和交给引擎的那几组都从这里取,两边对得上(11 章决策 219)。
public enum LyricsBatchImportPlan {
    /// 导入方式,rawValue 跟引擎 importModeManual / importModePrefer / importModeFill 一致。
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case prefer, manual, fill
        public var id: String { rawValue }
    }

    public struct Plan: Decodable, Sendable {
        public let items: [Item]
    }

    public struct Option: Decodable, Hashable, Identifiable, Sendable {
        public let key: String
        public let artist: String
        public let title: String
        public let album: String
        public let durationSecs: Double?
        public let hasLyrics: Bool
        /// 有纯文本歌词(「只补」时导入纯文本不换掉它)。
        public let hasPlain: Bool?
        public let manual: Bool
        public let source: String?
        public var id: String { key }

        enum CodingKeys: String, CodingKey {
            case key, artist, title, album, manual, source
            case durationSecs = "duration_secs"
            case hasLyrics = "has_lyrics"
            case hasPlain = "has_plain"
        }
    }

    public enum Status: String, Decodable, Sendable {
        case matched, ambiguous, unmatched, unrecognized, duplicate
    }

    public struct Item: Decodable, Identifiable, Sendable {
        public let id: Int
        public let files: [String]
        public let format: String?
        public let lines: Int?
        public let hasWordTiming: Bool?
        public let hasTranslation: Bool?
        public let hasRomanization: Bool?
        public let plainText: Bool?
        public let artist: String?
        public let title: String?
        public let album: String?
        public let status: Status
        public let key: String?
        public let options: [Option]?
        /// 歌词库里没有对应歌曲、认得出歌手和歌名,可以存进导入库。
        public let canStore: Bool?

        enum CodingKeys: String, CodingKey {
            case id, files, format, lines, artist, title, album, status, key, options
            case canStore = "can_store"
            case hasWordTiming = "has_word_timing"
            case hasTranslation = "has_translation"
            case hasRomanization = "has_romanization"
            case plainText = "plain_text"
        }

        public var choices: [Option] { options ?? [] }
    }

    /// 清单里的一段。
    public enum Bucket: CaseIterable, Sendable {
        case ready, choose, manual, hasLyrics, unmatched, unrecognized, duplicate
    }

    /// 没有对应歌曲、又存不进导入库的那一行写的原因。
    public enum StoreRefusal: Sendable {
        /// 纯文本没有时间戳,认不认得出歌手都不存。
        case plainText
        case unknownArtist
    }

    public static func storeRefusal(_ item: Item) -> StoreRefusal? {
        guard item.status == .unmatched, item.canStore != true else { return nil }
        return item.plainText == true ? .plainText : .unknownArtist
    }

    /// 「请选择」那一段里有没有只对得上一首的:有就不能说「对应多首歌曲」。
    public static func asksToConfirm(_ items: [Item]) -> Bool {
        items.contains { $0.choices.count == 1 }
    }

    /// 真会导入的那几组:勾着的、同一首只留一组。
    public struct Importing: Sendable {
        /// 写进歌词库里已有歌曲的。
        public let songs: [Item]
        /// 存进导入库的。
        public let stored: [Item]
        /// 勾着、但跟另一组是同一首而不用的。
        public let superseded: Set<Int>
        public var isEmpty: Bool { songs.isEmpty && stored.isEmpty }

        /// 这几组里真会写进歌曲的有几组:取消勾选的、被另一个文件顶掉的不算。
        public func songCount(among items: [Item]) -> Int {
            let ids = Set(songs.map(\.id))
            return items.count { ids.contains($0.id) }
        }
    }

    /// 用户在面板上选的。
    public struct Selection: Sendable {
        public var mode: Mode
        /// 取消勾选的组。
        public var excluded: Set<Int>
        /// 勾上的手改过的组(引擎按 force 写)。
        public var forced: Set<Int>
        /// 没有对应歌曲的组里,取消「存入导入库」的。
        public var notStored: Set<Int>
        /// 对得上好几首时挑的那一首。
        public var choices: [Int: String]

        public init(mode: Mode, excluded: Set<Int> = [], forced: Set<Int> = [], notStored: Set<Int> = [],
                    choices: [Int: String] = [:]) {
            self.mode = mode
            self.excluded = excluded
            self.forced = forced
            self.notStored = notStored
            self.choices = choices
        }

        /// 一组最后对到哪首:用户挑过的,否则引擎认出的。
        public func target(_ item: Item) -> Option? {
            let key = choices[item.id] ?? item.key
            return item.choices.first { $0.key == key }
        }

        public func bucket(_ item: Item) -> Bucket {
            switch item.status {
            case .unmatched: return .unmatched
            case .unrecognized: return .unrecognized
            case .duplicate: return .duplicate
            case .matched, .ambiguous:
                guard let t = target(item) else { return .choose }
                // 这两条排在手改之前:手改过的勾上之后引擎也只放开「手改」那一道,这两条照旧跳过。
                // 纯文本盖不住已有的逐行歌词,引擎不写(applyImportBatchLocked)。
                if mode == .fill || item.plainText == true, t.hasLyrics { return .hasLyrics }
                // 「只补」时纯文本也不换掉已有的纯文本(引擎同一条规则)。
                if mode == .fill, item.plainText == true, t.hasPlain == true { return .hasLyrics }
                return t.manual ? .manual : .ready
            }
        }

        public func isIncluded(_ item: Item) -> Bool {
            switch bucket(item) {
            case .ready: return !excluded.contains(item.id)
            case .manual: return forced.contains(item.id)
            case .unmatched: return item.canStore == true && !notStored.contains(item.id)
            default: return false
            }
        }

        public func importing(_ items: [Item]) -> Importing {
            let included = items.filter(isIncluded)
            let kept = dedupe(included)
            let keptIDs = Set(kept.map(\.id))
            return Importing(songs: kept.filter { $0.status != .unmatched }, stored: kept.filter { $0.status == .unmatched },
                             superseded: Set(included.map(\.id)).subtracting(keptIDs))
        }

        /// 同一首歌只导一组:挑歌之后几组对到同一首(「01. 晴天」挑了《晴天》、又有「周杰伦 - 晴天」),或几个子文件夹里有同一首
        /// 库里没有的歌,各发一组的话后写的盖掉先写的、结果页也多算。留带逐字的、再是
        /// 不是纯文本的、再是行数多的那组,跟引擎 `importBetter` 同一套。
        private func dedupe(_ items: [Item]) -> [Item] {
            func groupKey(_ item: Item) -> String? {
                if item.status == .unmatched {
                    guard let title = item.title, !title.isEmpty else { return nil }
                    return "id:" + (item.artist ?? "").lowercased() + "|" + title.lowercased()
                }
                return target(item).map { "key:" + $0.key }
            }
            func better(_ a: Item, _ b: Item) -> Bool {
                let wa = a.hasWordTiming == true, wb = b.hasWordTiming == true
                if wa != wb { return wa }
                let pa = a.plainText == true, pb = b.plainText == true
                if pa != pb { return pb }
                return (a.lines ?? 0) > (b.lines ?? 0)
            }
            var best: [String: Item] = [:]
            for item in items {
                guard let k = groupKey(item) else { continue }
                if let cur = best[k], !better(item, cur) { continue }
                best[k] = item
            }
            return items.filter { item in
                guard let k = groupKey(item) else { return true }
                return best[k]?.id == item.id
            }
        }
    }
}
