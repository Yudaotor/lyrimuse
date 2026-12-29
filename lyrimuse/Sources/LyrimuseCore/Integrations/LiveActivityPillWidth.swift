import Foundation
import LyrimuseCoreBase

/// 每种胶囊样式各记一份宽度(一侧的字排多宽),换样式再换回来还在。存成一段 JSON(`np:liveActivityPillWidths`),
/// 只记调过的,都没调过时是 nil、不存。
public struct LiveActivityPillWidthStore: Equatable, Sendable, CustomStringConvertible {
    private var widths: [String: Int] = [:]

    /// 读不懂的内容当作没调过,越界的夹回范围。
    public init(json: String? = nil) {
        guard let json, let read = try? JSONDecoder().decode([String: Int].self, from: Data(json.utf8)) else { return }
        for style in LiveActivityPillStyle.allCases {
            if let width = read[style.rawValue] { self[style] = width }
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

    public subscript(style: LiveActivityPillStyle) -> Int {
        get { widths[style.rawValue] ?? LiveActivityPillMetrics.defaultTextWidth }
        set {
            let width = LiveActivityPillMetrics.clamped(newValue, style: style)
            widths[style.rawValue] = width == LiveActivityPillMetrics.defaultTextWidth ? nil : width
        }
    }

    public mutating func reset(_ style: LiveActivityPillStyle) { widths[style.rawValue] = nil }
}

/// 拖着调宽度时,数值停住一会儿才换成新的:每换一次宽度就要重新断句、多发一次更新。换样式当场生效。
public struct LiveActivityPillWidthSettler: Sendable {
    public static let settle: TimeInterval = 0.4

    private var style: LiveActivityPillStyle?
    public private(set) var width = LiveActivityPillMetrics.defaultTextWidth
    private var pending: (width: Int, since: Date)?

    public init() {}

    /// 给出此刻设的样式和宽度,`width` 换成该用的宽。返回值是什么时候要再来看一眼,nil = 不用。
    public mutating func update(style: LiveActivityPillStyle, width wanted: Int, now: Date) -> Date? {
        guard style == self.style, wanted != width else {
            self.style = style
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
