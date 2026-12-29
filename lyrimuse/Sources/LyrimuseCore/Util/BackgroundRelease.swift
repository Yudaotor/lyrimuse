import Foundation

/// 换下来的大表交给后台线程析构。几万条的字典、数组,最后一份引用在哪条线程上放掉,就在哪条线程上逐条释放:放在主线程上会停住
/// 界面,系统内存紧张、那些页被压缩或换出时还要先逐页读回来,能停几十秒(15 章决策 218)。
///
/// 用法:先把旧值交进来,再把原来的变量置空或换成新值,最后调 `inBackground()`。顺序别反:没换掉之前放手,最后一份引用还在
/// 调用方那边。
public final class BackgroundRelease: @unchecked Sendable {
    /// 串行:一次清掉好几份时一份接一份地放,`afterPending` 也靠它排在后面。
    private static let queue = DispatchQueue(label: "lyrimuse.background-release", qos: .utility)

    /// 只在 `init` 和后台那一次里碰,不并发访问。
    private var items: [Any?]

    public init(_ items: Any?...) {
        self.items = items
    }

    public func inBackground() {
        Self.queue.async { self.items = [] }
    }

    /// 排在前面的都放完之后,在后台跑 `work`。
    public static func afterPending(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }
}
