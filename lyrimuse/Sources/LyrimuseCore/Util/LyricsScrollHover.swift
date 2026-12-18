/// 图层歌词列表滚动之后(换句自动滚动、滚轮)按指针位置重判悬停哪一行。
public enum LyricsScrollHover {
    /// - Parameters:
    ///   - under: 按几何算指针此刻落在哪一行上,nil = 不在列表里或不在任何一行上。
    ///   - pointerOnOwnWindow: 指针这一点上最上层是不是这扇窗。它要同步等 WindowServer 应答、调用方在主线程上,
    ///     只在 `under` 不为 nil 时才调(07 章决策 241)。
    public static func line(under: Int?, pointerOnOwnWindow: () -> Bool) -> Int? {
        guard let under else { return nil }
        // 被别的窗口挡着时那一点收不到离开,不清掉就一亮不灭。
        return pointerOnOwnWindow() ? under : nil
    }
}
