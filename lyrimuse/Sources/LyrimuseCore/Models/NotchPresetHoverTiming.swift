import Foundation
import LyrimuseCoreBase

/// 编辑台「预设」卡悬停预览什么时候切(App `NotchPresetHoverPreview` 按它排):进一张卡先等 `enterDelay` 再切,指针只是划过不切;
/// 离开立刻恢复;刚从一张预览过的卡离开、`warmWindow` 之内又进了另一张,直接切,挨张看不用每张再等。见 05 章决策 192。
///
/// 卡片用 id 认(内置 / 我的预设的 id,「之前的自定义」用 App 给的固定 id)。时间由调用方传进来(单调时钟秒数),这里不读钟。
public struct NotchPresetHoverTiming: Equatable, Sendable {
    public static let enterDelay: TimeInterval = 0.2
    public static let warmWindow: TimeInterval = 0.5

    public enum Step: Equatable, Sendable {
        /// 预览不用变。
        case none
        /// 立刻切到这一张。
        case show(String)
        /// 过 `after` 秒再调 `fire(_:)`,那时还停在这一张才切。
        case wait(String, after: TimeInterval)
    }

    /// 此刻预览的那张;nil = 预览跟着当前设置。
    public private(set) var shown: String?
    /// 进了、还在等的那张。
    public private(set) var pending: String?
    private var leftShownAt: TimeInterval?

    public init() {}

    public mutating func enter(_ id: String, at now: TimeInterval) -> Step {
        if shown == id {
            pending = nil
            return .none
        }
        let warm = shown != nil || leftShownAt.map { now - $0 <= Self.warmWindow } == true
        if warm {
            shown = id
            pending = nil
            return .show(id)
        }
        pending = id
        return .wait(id, after: Self.enterDelay)
    }

    /// 离开这一张。返回 true = 预览要恢复成当前设置。
    public mutating func leave(_ id: String, at now: TimeInterval) -> Bool {
        if pending == id { pending = nil }
        guard shown == id else { return false }
        shown = nil
        leftShownAt = now
        return true
    }

    /// 等够了。返回 true = 切到这一张。
    public mutating func fire(_ id: String) -> Bool {
        guard pending == id else { return false }
        pending = nil
        shown = id
        return true
    }

    /// 不经等待直接切(深链)。
    public mutating func show(_ id: String) {
        pending = nil
        shown = id
    }

    /// 浮层关了、点了卡片套用:全部清掉,下一次进卡片重新等。返回 true = 预览要恢复成当前设置。
    public mutating func clear() -> Bool {
        let wasShown = shown != nil
        shown = nil
        pending = nil
        leftShownAt = nil
        return wasShown
    }
}
