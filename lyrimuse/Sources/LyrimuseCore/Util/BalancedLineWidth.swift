import CoreGraphics

/// 多行文字的均衡折行宽度(同 CSS `text-wrap: balance`):行数不变、最窄能排多宽。按这个宽度排,各行长短接近,
/// 末行不会只剩一两个字或一个词。设置里用它的是 `SettingsBalancedLines`。见 12 章决策 174。
public enum BalancedLineWidth {
    /// `available` 是给的宽度,`naturalWidth` 是排成一行的宽度,`height(w)` 是按宽度 w 排出来的高度。
    /// 一行放得下、或给的宽度不是正的有限数时返回 nil(照原样排)。否则在 [available / 2, available] 里二分,
    /// 找高度不超过 `height(available)` 的最窄宽度,精度 1pt:排成 n ≥ 2 行时结果不会窄于可用宽度的一半。
    /// 给的宽度常带小数:中点取整后不比 `lo` 大就停,别去掉这一句,不然 hi − lo 落在 (1, 2) 时原地打转、卡死主线程。
    public static func width(available: CGFloat, naturalWidth: CGFloat, height: (CGFloat) -> CGFloat) -> CGFloat? {
        guard available.isFinite, available > 0, naturalWidth > available else { return nil }
        let target = height(available)
        var lo = (available / 2).rounded(.down)
        var hi = available
        if height(lo) <= target { return lo }
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded(.down)
            guard mid > lo else { break }
            if height(mid) <= target { hi = mid } else { lo = mid }
        }
        return hi
    }
}
