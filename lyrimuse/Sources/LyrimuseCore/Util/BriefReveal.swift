import Foundation

/// 「露一会儿再自己收起」的计时:每次触发都重新算时长,只有最后一次的到点才收。
///
/// 不碰时钟:App 侧 `begin()` 拿到凭证,等够时长后交回 `expire(_:)`。连着触发几次时前面几次的到点凭证已经作废,
/// 不会把刚重新计时的那次提前收掉。
public struct BriefReveal: Equatable, Sendable {
    public private(set) var isShown = false
    private var latest = 0

    public init() {}

    /// 露出来(已经露着就重新计时),返回这一次的凭证。
    public mutating func begin() -> Int {
        latest += 1
        isShown = true
        return latest
    }

    /// 某一次的时长到了。
    public mutating func expire(_ token: Int) {
        if token == latest { isShown = false }
    }

    /// 立刻收起。
    public mutating func cancel() {
        isShown = false
    }
}
