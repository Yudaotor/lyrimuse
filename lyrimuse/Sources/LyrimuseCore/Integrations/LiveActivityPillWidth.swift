import Foundation
import LyrimuseCoreBase

/// 胶囊每种组合各记一份宽度(一侧的字排多宽),换一种再换回来还在。存成一段 JSON(`np:liveActivityPillWidths`),
/// 只记调过的,都没调过时是 nil、不存。
public struct LiveActivityPillWidthStore: Equatable, Sendable, CustomStringConvertible {
    private var widths: [String: Int] = [:]

    /// 读不懂的内容当作没调过,越界的夹回范围。
    public init(json: String? = nil) {
        guard let json, let read = try? JSONDecoder().decode([String: Int].self, from: Data(json.utf8)) else { return }
        for (name, width) in read {
            if let sides = LiveActivityPillSides(name: name), sides.name == name, sides.hasText { self[sides] = width }
        }
    }

    public var json: String? {
        guard !widths.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(widths)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// 同 `LiveActivityCardOptionStore.description`:内容相同时写出来的字一定相同。
    public var description: String { json ?? "" }

    public subscript(sides: LiveActivityPillSides) -> Int {
        get { widths[sides.name] ?? LiveActivityPillMetrics.defaultTextWidth(sides) }
        set {
            let width = LiveActivityPillMetrics.clamped(newValue, sides: sides)
            widths[sides.name] = width == LiveActivityPillMetrics.defaultTextWidth(sides) ? nil : width
        }
    }

    public subscript(style: LiveActivityPillStyle) -> Int {
        get { self[LiveActivityPillSides(style: style)] }
        set { self[LiveActivityPillSides(style: style)] = newValue }
    }

    public mutating func reset(_ sides: LiveActivityPillSides) { widths[sides.name] = nil }
}

/// 拖着调宽度时,数值停住一会儿才换成新的:每换一次宽度就要重新断句、多发一次更新。换组合当场生效。
public struct LiveActivityPillWidthSettler: Sendable {
    public static let settle: TimeInterval = 0.4

    private var sides: LiveActivityPillSides?
    public private(set) var width = LiveActivityPillMetrics.defaultTextWidth
    private var pending: (width: Int, since: Date)?

    public init() {}

    /// 给出此刻设的组合和宽度,`width` 换成该用的宽。返回值是什么时候要再来看一眼,nil = 不用。
    public mutating func update(sides: LiveActivityPillSides, width wanted: Int, now: Date) -> Date? {
        guard sides == self.sides, wanted != width else {
            self.sides = sides
            width = wanted
            pending = nil
            return nil
        }
        // 系统时间往回拨过时从头等。
        if let pending, pending.width == wanted, now >= pending.since {
            let due = pending.since.addingTimeInterval(Self.settle)
            guard now >= due else { return due }
            width = wanted
            self.pending = nil
            return nil
        }
        pending = (wanted, now)
        return now.addingTimeInterval(Self.settle)
    }
}
