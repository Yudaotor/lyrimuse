import Foundation
import LyrimuseCoreBase

/// 实时活动卡片某一套样式下的内容选项。
public struct LiveActivityCardOptions: Equatable, Sendable {
    /// 开着哪几项;不含副行,副行看 `secondary`。
    public var items: LiveActivityCardItems
    public var secondary: LyricSecondaryLine

    public init(items: LiveActivityCardItems, secondary: LyricSecondaryLine) {
        self.items = items.subtracting(.secondary)
        self.secondary = secondary
    }

    public static func factory(_ style: LiveActivityCardStyle) -> LiveActivityCardOptions {
        let items = LiveActivityCardItems.factory(style)
        return .init(items: items, secondary: items.contains(.secondary) ? .translation : .off)
    }

    /// 副行有哪几档。歌词列表里本来就看得到下一句,不给这一档。
    public static func secondaryChoices(_ style: LiveActivityCardStyle) -> [LyricSecondaryLine] {
        style == .list ? [.off, .translation, .romanization] : LyricSecondaryLine.allCases
    }

    /// 整首没有译文 / 读音时换成什么:列表收起那一行,另外两套换成下一句。
    public static func secondaryFallback(_ style: LiveActivityCardStyle) -> LyricSecondaryFallback {
        style == .list ? .mainOnly : .nextLine
    }
}

/// 每套样式各记一份选项,换样式再换回来还在。存成一段 JSON(`np:liveActivityCardItems`),只记跟出厂不同的项,
/// 全照出厂时是 nil、不存。
public struct LiveActivityCardOptionStore: Equatable, Sendable, CustomStringConvertible {
    private struct Entry: Codable, Equatable, Sendable {
        var cover: Bool?
        var title: Bool?
        var lyric: Bool?
        var progress: Bool?
        var times: Bool?
        var tint: Bool?
        var secondary: String?
    }

    private static let fields: [(LiveActivityCardItems, WritableKeyPath<Entry, Bool?> & Sendable)] = [
        (.cover, \.cover), (.title, \.title), (.lyric, \.lyric), (.progress, \.progress), (.times, \.times), (.tint, \.tint),
    ]

    private var entries: [String: Entry] = [:]

    /// 读不懂的内容当作没改过。
    public init(json: String? = nil) {
        guard let json, let read = try? JSONDecoder().decode([String: Entry].self, from: Data(json.utf8)) else { return }
        for style in LiveActivityCardStyle.allCases {
            guard let entry = read[style.rawValue] else { continue }
            self[style] = Self.options(entry, style: style)
        }
    }

    public var json: String? {
        guard !entries.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(entries)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// 内容相同时写出来的字一定相同:遥测按它比改没改过默认值,字典默认的写法顺序不定。
    public var description: String { json ?? "" }

    public subscript(style: LiveActivityCardStyle) -> LiveActivityCardOptions {
        get { entries[style.rawValue].map { Self.options($0, style: style) } ?? .factory(style) }
        set {
            let factory = LiveActivityCardOptions.factory(style)
            var entry = Entry()
            for (item, path) in Self.fields where newValue.items.contains(item) != factory.items.contains(item) {
                entry[keyPath: path] = newValue.items.contains(item)
            }
            if newValue.secondary != factory.secondary { entry.secondary = newValue.secondary.rawValue }
            entries[style.rawValue] = entry == Entry() ? nil : entry
        }
    }

    public func isCustomized(_ style: LiveActivityCardStyle) -> Bool { entries[style.rawValue] != nil }

    public mutating func reset(_ style: LiveActivityCardStyle) { entries[style.rawValue] = nil }

    private static func options(_ entry: Entry, style: LiveActivityCardStyle) -> LiveActivityCardOptions {
        var out = LiveActivityCardOptions.factory(style)
        for (item, path) in fields {
            guard let on = entry[keyPath: path] else { continue }
            if on { out.items.insert(item) } else { out.items.remove(item) }
        }
        if let line = entry.secondary.flatMap(LyricSecondaryLine.init), LiveActivityCardOptions.secondaryChoices(style).contains(line) {
            out.secondary = line
        }
        return out
    }
}
