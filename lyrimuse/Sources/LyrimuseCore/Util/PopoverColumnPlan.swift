import CoreGraphics

/// 编辑台浮层内容分几列、每列装哪几组(设置页 `SettingsPopoverColumnsLayout` 用;纯计算,放 Core 方便单测)。见 14 章决策 248。
///
/// 规则:各组按原顺序连续切段,一组整块进一列、不拆;一列放得下(不高于 `maxHeight`)就一列;放不下取放得下的最少列数;
/// 几列都放不下时取最高那列最矮的切法(还要滚,但滚得最少);并列时前面的列装得多。
public struct PopoverColumnPlan: Equatable, Sendable {
    /// 每一列装哪几组(下标)。
    public var columns: [Range<Int>]
    /// 最高那一列的高度。
    public var tallest: CGFloat

    public init(columns: [Range<Int>], tallest: CGFloat) {
        self.columns = columns
        self.tallest = tallest
    }

    /// 最多几列:总宽不超过 `maxWidth`,且不超过 3 列。
    public static func maxColumns(columnWidth: CGFloat, maxWidth: CGFloat) -> Int {
        guard columnWidth > 0 else { return 1 }
        return max(1, min(3, Int((maxWidth + 0.5) / columnWidth)))
    }

    public static func make(heights: [CGFloat], spacing: CGFloat, maxHeight: CGFloat, maxColumns: Int) -> PopoverColumnPlan {
        let n = heights.count
        func height(_ r: Range<Int>) -> CGFloat {
            r.isEmpty ? 0 : heights[r].reduce(0, +) + spacing * CGFloat(r.count - 1)
        }
        var best = PopoverColumnPlan(columns: [0..<n], tallest: height(0..<n))
        let limit = min(maxColumns, n)
        guard best.tallest > maxHeight + 0.5, limit >= 2 else { return best }
        for count in 2...limit {
            guard let split = bestSplit(start: 0, end: n, count: count, height: height) else { continue }
            if split.tallest < best.tallest - 0.5 { best = split }
            if best.tallest <= maxHeight + 0.5 { break }
        }
        return best
    }

    /// 把 start..<end 切成 `count` 段(每段非空),最高那段最矮;第一段从长往短试,并列时留第一段长的那种。
    private static func bestSplit(start: Int, end: Int, count: Int, height: (Range<Int>) -> CGFloat) -> PopoverColumnPlan? {
        guard count >= 1, end - start >= count else { return nil }
        if count == 1 { return PopoverColumnPlan(columns: [start..<end], tallest: height(start..<end)) }
        var best: PopoverColumnPlan?
        for cut in stride(from: end - (count - 1), through: start + 1, by: -1) {
            guard let rest = bestSplit(start: cut, end: end, count: count - 1, height: height) else { continue }
            let tallest = max(height(start..<cut), rest.tallest)
            if best.map({ tallest < $0.tallest - 0.5 }) ?? true {
                best = PopoverColumnPlan(columns: [start..<cut] + rest.columns, tallest: tallest)
            }
        }
        return best
    }
}
