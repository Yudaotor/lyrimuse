import Foundation

/// 整份歌词逐行算的纯函数,行数多时分给几个核一起算,结果的顺序和逐个算的一样。
///
/// `transform` 只能读传进来的这一行和不会变的东西(编译好的正则、词表),不能写共享状态。
/// 行数不到 `minimumCount` 就在当前线程上逐个算:普通一首歌几十行,分出去比直接算还慢。见 11 章决策 205。
public enum ParallelLineMap {
    public static let minimumCount = 300
    /// 一段几行。一行约几十微秒,太短了调度的开销就占大头。
    static let chunkSize = 64

    public static func map<Item, Value>(_ items: [Item], _ transform: (Item) -> Value) -> [Value] {
        guard items.count >= minimumCount else { return items.map(transform) }
        let chunks = (items.count + chunkSize - 1) / chunkSize
        var parts = [[Value]](repeating: [], count: chunks)
        parts.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                let start = chunk * chunkSize
                let part = items[start..<min(start + chunkSize, items.count)].map(transform)
                // 每段只由一个线程写自己那一格。
                out[chunk] = part
            }
        }
        return parts.flatMap { $0 }
    }
}
