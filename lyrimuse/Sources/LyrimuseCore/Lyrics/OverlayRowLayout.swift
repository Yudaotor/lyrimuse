import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 悬浮歌词图层行(`OverlayScrollingLyricRow`)的横向排版:每个字的起止位置、逐词读音的落点、
/// 整张长图多宽。文字宽度由调用方传进来(Core 里没有字体)。
///
/// 开了逐词罗马音时一组一列:这一组的字和它的读音(读音在上在下按 `PerWordReadingPosition`,列高两档一样),两行都左对齐;列宽见 `columnWidth`。读音左右各留 `romaSidePadding(strokeInset:)`,没有读音的组按一个空格占位 —— 滚动
/// 模式、换行模式(`WrappedKaraokeRows` 每行一条图层行,同样走这里)和前奏首句的逐词列(SwiftUI)
/// 都读这一个函数,列宽一致,开唱或切换模式那一刻读音不挪位,相邻两组读音也不会首尾相接。
public enum OverlayRowLayout {
    /// 逐词读音左右各留的空白(不算描边)。
    public static let romaSidePadding: CGFloat = 2

    /// 读音每侧实际留多少。描边开着时每侧再让出一份描边外扩(`strokeInset`):描边往外胀,
    /// 只留 `romaSidePadding` 的话相邻两组读音的描边会在字缝里连成一片、看不出词界;多让这一份,
    /// 描边之外看到的字缝跟不描边时一样宽。三处排版都读这里,别各写一个数。
    public static func romaSidePadding(strokeInset: CGFloat) -> CGFloat {
        romaSidePadding + max(0, strokeInset)
    }

    /// 一组(字 + 读音一列)的列宽:字和「读音 + 两侧留白」里更宽的那个。组末尾带空白(词与词之间的空格)时,读音后面
    /// 再让出这段空白:读音比字宽的组不会吃掉词间的空格、跟下一个词的读音连成一串。按组排读音的几处(图层行、换行模式、
    /// 断句量宽、歌词窗口、前奏首句的逐词列)都按这一条算,各写一个式子的话同一句在不同地方折行位置不一样。
    public static func columnWidth(main: CGFloat, roma: CGFloat, trailingSpace: CGFloat) -> CGFloat {
        max(main, roma + trailingSpace)
    }

    /// 一组字末尾的空白(没有就是空串),按主行字体量出来交给 `columnWidth`。
    public static func trailingWhitespace(of words: [SyncedLyricWord]) -> String {
        String(words.map(\.text).joined().reversed().prefix { $0.isWhitespace }.reversed())
    }

    /// 下一句逐词列(SwiftUI)里读音那一格:高、格底留白、它跟字之间的距离,外加字那一格的高。
    public struct UpcomingReadingCell: Equatable, Sendable {
        public let height: CGFloat
        public let bottomInset: CGFloat
        public let gap: CGFloat
        /// 字那一格的高;nil = 按 `Text` 自己的高(读音在上方时字是列里最后一格,后面没有东西要对齐)。
        public let mainHeight: CGFloat?

        public init(height: CGFloat, bottomInset: CGFloat, gap: CGFloat, mainHeight: CGFloat? = nil) {
            self.height = height
            self.bottomInset = bottomInset
            self.gap = gap
            self.mainHeight = mainHeight
        }
    }

    /// 下一句逐词列里字那一格、读音那一格和两格之间:开唱后图层行里的字格(`mainHeight`)、读音格(`readingHeight`,同
    /// `textHeight` 的式子;字和读音都画在各自格底上方 1pt)和读音间距 `gap`,都按下一句的比例 `scale` 缩小。换句动画把预览那一块
    /// 按 `scale` 放大成主句、按块顶对齐,读音离块顶要正好是图层行里那段距离乘 `scale`;SwiftUI 一行字比图层行的式子矮 2pt 左右,
    /// 格子不按图层行占高、间距不跟着缩的话,起步那一帧字或读音竖直错开。读音在上方时字跟在读音格和间距后面;在下方时读音跟在
    /// 字格和间距后面,字格要定高。见 04 章决策 125、128。
    public static func upcomingReadingCell(position: PerWordReadingPosition, mainHeight: CGFloat, readingHeight: CGFloat,
                                           gap: CGFloat, scale: CGFloat) -> UpcomingReadingCell {
        let top = position.offsets(mainHeight: mainHeight, readingHeight: readingHeight, gap: gap)
        switch position {
        case .above:
            return UpcomingReadingCell(height: readingHeight * scale, bottomInset: scale, gap: (top.main - readingHeight) * scale)
        case .below:
            return UpcomingReadingCell(height: readingHeight * scale, bottomInset: scale, gap: (top.reading - mainHeight) * scale,
                                       mainHeight: mainHeight * scale)
        }
    }

    /// 图层行一行字的高度:主行字高;开了逐词读音再加读音间距(可以是负的,见 `OverlayRowSpacing.perWordReadingGap`)
    /// 和读音字高。图层行的位图、换行模式的行距、悬浮窗滚动模式的行框都按它算,三处对不上字会被裁。
    public static func blockHeight(main: CGFloat, roma: CGFloat?, romaGap: CGFloat = 0) -> CGFloat {
        guard let roma else { return main }
        return max(main, main + romaGap + roma)
    }

    public struct RomaPlacement: Equatable, Sendable {
        public let x: CGFloat
        public let text: String

        public init(x: CGFloat, text: String) {
            self.x = x
            self.text = text
        }
    }

    public struct Result: Equatable, Sendable {
        /// 每个字的左缘 / 右缘(点,长图坐标,含左侧 `inset`),与 `flatWords` 一一对应。
        public var wordStartXs: [CGFloat]
        public var wordEndXs: [CGFloat]
        /// 填色路径用的右缘:同 `wordEndXs`,只是每组最后一个字的右缘延到这一列的列尾。读音比字宽时
        /// 列尾在字的右边,按字的右缘填的话,读音多出来的那截要等下一组开唱才填、每行最后一组永远填不满;
        /// 读音按整组起止填色,这一组唱完时整列(字和读音)都该填满。
        public var fillEndXs: [CGFloat]
        /// 有读音的组各一条:读音从哪儿画。
        public var romaPlacements: [RomaPlacement]
        /// 按排版顺序摊平的字。
        public var flatWords: [SyncedLyricWord]
        /// 整张长图的宽度,左右各含一份 `inset`。
        public var boxWidth: CGFloat
    }

    /// - Parameter groups: 非 nil = 逐词罗马音,按组排两行;nil = 只排 `words` 一行。
    /// - Parameter inset: 长图四周的预留(描边 / 阴影出血),左右各一份。
    /// - Parameter strokeInset: 描边外扩(没开描边传 0),决定读音两侧留白,见 `romaSidePadding(strokeInset:)`。
    public static func layOut(
        words: [SyncedLyricWord], groups: [SyncedLyricWordGroup]?, inset: CGFloat, strokeInset: CGFloat = 0,
        measureMain: (String) -> CGFloat, measureRoma: (String) -> CGFloat
    ) -> Result {
        let pad = romaSidePadding(strokeInset: strokeInset)
        var starts: [CGFloat] = []
        var ends: [CGFloat] = []
        var fills: [CGFloat] = []
        var romas: [RomaPlacement] = []
        var flat: [SyncedLyricWord] = []
        func place(_ ws: [SyncedLyricWord], from origin: CGFloat) -> CGFloat {
            var x = origin
            for w in ws {
                starts.append(x)
                x += measureMain(w.text)
                ends.append(x)
                flat.append(w)
            }
            return x - origin
        }
        var cursor = inset
        if let groups {
            for g in groups {
                let columnStart = cursor
                let wordsWidth = place(g.words, from: columnStart)
                let romaWidth = measureRoma(g.romanization ?? " ") + pad * 2
                if let r = g.romanization { romas.append(RomaPlacement(x: columnStart + pad, text: r)) }
                let tail = trailingWhitespace(of: g.words)
                cursor = columnStart + columnWidth(main: wordsWidth, roma: romaWidth,
                                                   trailingSpace: tail.isEmpty ? 0 : measureMain(tail))
                if !g.words.isEmpty { fills += ends[fills.count...].dropLast() + [cursor] }
            }
        } else {
            cursor += place(words, from: cursor)
            fills = ends
        }
        return Result(wordStartXs: starts, wordEndXs: ends, fillEndXs: fills, romaPlacements: romas,
                      flatWords: flat, boxWidth: cursor + inset)
    }
}
