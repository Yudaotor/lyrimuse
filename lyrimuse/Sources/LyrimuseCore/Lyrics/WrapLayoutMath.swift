import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 逐字歌词那个自动换行容器的**几何计算**。不认识 SwiftUI —— 把结果喂给
/// `subviews[i].place(...)` 是 UI 层那个 Layout 壳子的事(见 WrapLayout)。
///
/// 拆出来的理由跟 KaraokeFill 一样:这段算法出过真问题(一行装不下时整行文字被压成一串
/// 省略号"消失"),但它长在 View 文件里,除了盯着屏幕看没有别的办法验证。现在
/// `lyrimuse-selftest` 可以直接问它:给这些尺寸和这个宽度,你打算怎么排。
public enum WrapLayoutMath {
    /// 行内的水平对齐——悬浮歌词/灵动岛是居中排版;"歌词窗口"改成 Apple Music
    /// 歌词页同款的左对齐后用 leading。trailing 是为对唱歌词右侧那位加的
    /// (见 LyricDuet)。
    public enum RowAlignment: Sendable {
        case center, leading, trailing
    }

    public struct Row: Equatable, Sendable {
        public let indices: [Int]
        public let width: CGFloat
        public let height: CGFloat
    }

    /// 一个子视图最终落在哪儿。`index` 是它在输入 sizes 里的下标。
    public struct Placement: Equatable, Sendable {
        public let index: Int
        public let origin: CGPoint
        public let size: CGSize
    }

    /// 「塞不塞得下」比较时放宽这么多(pt),跟断句器判一行放不放得下同一个值:断句器说放得下的,这里不能折开。
    /// 宽度常是按同一句话量出来、正好卡满的(上下交替的块宽取整首最宽那句),逐项、逐块累加的和跟整句一次量的差在
    /// 最后几位,不放宽就会把正好放得下的末尾一个词折下去。见 04 章决策 95。
    public static let fitTolerance: CGFloat = LyricsSegmenter.fitTolerance

    /// 按顺序把子视图塞进每行,塞不下就换行。
    ///
    /// 单个子视图本身就比 maxWidth 宽时,它**独占一行并且原样保留**,不会被丢掉也不
    /// 会被压缩——`!indices.isEmpty` 那个条件就是干这个的:一行还空着的时候永远先放进去
    /// 再说。这一条正是"长歌词行变成一串省略号"那个 bug 的修法,别在这里加"太宽就跳过"
    /// 之类的判断。
    ///
    /// `breakBefore`:第 i 项前面能不能断行(`breakOpportunities(texts:)` 按文本算)。nil = 处处能断,
    /// 即原来的逐项贪心。给了的话,不能断开的相邻几项当成一块整体换行 —— 逐字歌词的英文常按音节切
    /// (「beau」「ti」「ful」),逐项贪心会把一个词拆到两行。一块本身就比 maxWidth 宽时退回块内逐项断,
    /// 规则同上:不丢、不压。
    public static func rows(
        sizes: [CGSize], maxWidth: CGFloat, horizontalSpacing: CGFloat, breakBefore: [Bool]? = nil
    ) -> [Row] {
        if let breakBefore, breakBefore.count == sizes.count, breakBefore.dropFirst().contains(false) {
            return clusteredRows(sizes: sizes, maxWidth: maxWidth,
                                 horizontalSpacing: horizontalSpacing, breakBefore: breakBefore)
        }
        var rows: [Row] = []
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        for (i, size) in sizes.enumerated() {
            let spacingIfContinuing = indices.isEmpty ? 0 : horizontalSpacing
            if !indices.isEmpty && width + spacingIfContinuing + size.width > maxWidth + fitTolerance {
                rows.append(Row(indices: indices, width: width, height: height))
                indices = []
                width = 0
                height = 0
            }
            let spacing = indices.isEmpty ? 0 : horizontalSpacing
            width += spacing + size.width
            height = max(height, size.height)
            indices.append(i)
        }
        if !indices.isEmpty {
            rows.append(Row(indices: indices, width: width, height: height))
        }
        return rows
    }

    /// 断点按 `breakWidths` 定、每行的宽高按 `sizes` 报:画出来的字是一套尺寸,在哪儿换行要跟另一套尺寸断在同一处。
    /// 悬浮歌词的下一句预览按小字号画、按主字号的宽度断,开唱放大后跟主行断在同一个词上(04 章决策 84)。
    /// 两组个数对不上时按 `sizes` 自己断。
    public static func rows(
        sizes: [CGSize], breakWidths: [CGFloat], maxWidth: CGFloat, horizontalSpacing: CGFloat,
        breakBefore: [Bool]? = nil
    ) -> [Row] {
        guard breakWidths.count == sizes.count else {
            return rows(sizes: sizes, maxWidth: maxWidth, horizontalSpacing: horizontalSpacing, breakBefore: breakBefore)
        }
        let decided = rows(sizes: breakWidths.map { CGSize(width: $0, height: 0) }, maxWidth: maxWidth,
                           horizontalSpacing: horizontalSpacing, breakBefore: breakBefore)
        return decided.map { row in
            Row(indices: row.indices,
                width: row.indices.reduce(CGFloat(0)) { $0 + sizes[$1].width }
                    + CGFloat(max(0, row.indices.count - 1)) * horizontalSpacing,
                height: row.indices.map { sizes[$0].height }.max() ?? 0)
        }
    }

    private static func clusteredRows(
        sizes: [CGSize], maxWidth: CGFloat, horizontalSpacing: CGFloat, breakBefore: [Bool]
    ) -> [Row] {
        var rows: [Row] = []
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        func flush() {
            guard !indices.isEmpty else { return }
            rows.append(Row(indices: indices, width: width, height: height))
            indices = []
            width = 0
            height = 0
        }
        func append(_ i: Int) {
            width += (indices.isEmpty ? 0 : horizontalSpacing) + sizes[i].width
            height = max(height, sizes[i].height)
            indices.append(i)
        }
        var start = 0
        while start < sizes.count {
            var end = start + 1
            while end < sizes.count, !breakBefore[end] { end += 1 }
            let clusterWidth = sizes[start..<end].reduce(CGFloat(0)) { $0 + $1.width }
                + CGFloat(end - start - 1) * horizontalSpacing
            if !indices.isEmpty, width + horizontalSpacing + clusterWidth > maxWidth + fitTolerance { flush() }
            if indices.isEmpty, clusterWidth > maxWidth + fitTolerance {
                // 一整块独占一行都放不下:块内逐项贪心。
                for i in start..<end {
                    if !indices.isEmpty, width + horizontalSpacing + sizes[i].width > maxWidth + fitTolerance { flush() }
                    append(i)
                }
            } else {
                for i in start..<end { append(i) }
            }
            start = end
        }
        flush()
        return rows
    }

    /// 每一项前面能不能断行:前一项以空白 / 连字符结尾、这一项以空白开头,或两边挨着的是汉字 / 假名
    /// (中日文逐字切,字与字之间本来就能断)。第 0 项恒 true。别的文字(英文音节、韩文一个词里的
    /// 几个音节)挨在一起就不断。禁则同按宽度断句(`LyricsSegmenter.cutPenalty`):标点、小假名、长音、
    /// 右括号不放到行首,左括号不留在行尾;标点、右括号后面能断。中日文还按分词器的词界(`LyricsSegmenter.WordBreaks`),
    /// 不在一个词中间换行。
    public static func breakOpportunities(texts: [String]) -> [Bool] {
        let base = characterBreaks(texts)
        guard let inside = wordInside(texts) else { return base }
        var offsets: [Int] = []
        var offset = 0
        for t in texts {
            offsets.append(offset)
            offset += t.utf16.count
        }
        return texts.indices.map { i in base[i] && (i == 0 || !inside.contains(offsets[i])) }
    }

    /// 一行中日文里落在一个词中间的 UTF-16 下标;别的文字为 nil。按「文字种类 + 文字」缓存:歌词窗口每次刷新都会问。
    private static func wordInside(_ texts: [String]) -> Set<Int>? {
        let text = texts.joined()
        guard text.unicodeScalars.contains(where: { CharacterSet.hanLike.contains($0) }) else { return nil }
        let script = Romanizer.script(ofLine: text, song: LyricTypesetting.isJapaneseSong ? .japanese : .other)
        let key = "\(script.rawValue)|\(text)" as NSString
        if let hit = insideCache.object(forKey: key) { return hit.value }
        let inside = LyricsSegmenter.WordBreaks(text: text, script: script)?.inside ?? []
        insideCache.setObject(InsideBox(inside), forKey: key)
        return inside
    }

    private final class InsideBox {
        let value: Set<Int>
        init(_ value: Set<Int>) { self.value = value }
    }

    nonisolated(unsafe) private static let insideCache: NSCache<NSString, InsideBox> = {
        let cache = NSCache<NSString, InsideBox>()
        cache.countLimit = 512
        return cache
    }()

    private static func characterBreaks(_ texts: [String]) -> [Bool] {
        texts.indices.map { i in
            guard i > 0 else { return true }
            guard let p = texts[i - 1].unicodeScalars.last, let c = texts[i].unicodeScalars.first else { return true }
            if LyricsSegmenter.sentencePunctuation.contains(c) || LyricsSegmenter.noLineStart.contains(c) { return false }
            let visible = texts[i - 1].unicodeScalars.last { !$0.properties.isWhitespace }
            if let v = visible, LyricsSegmenter.noLineEnd.contains(v) { return false }
            if let v = visible, LyricsSegmenter.sentencePunctuation.contains(v) || LyricsSegmenter.closingBrackets.contains(v) {
                return true
            }
            if p.properties.isWhitespace || c.properties.isWhitespace || p == "-" { return true }
            return CharacterSet.hanLike.contains(p) || CharacterSet.hanLike.contains(c)
        }
    }

    /// 换行之后整块占多大。宽度直接取给定的 maxWidth(容器给多少用多少),高度是各行行高
    /// 加行距。
    public static func totalSize(
        sizes: [CGSize], maxWidth: CGFloat, horizontalSpacing: CGFloat, verticalSpacing: CGFloat
    ) -> CGSize {
        totalSize(
            rows: rows(sizes: sizes, maxWidth: maxWidth, horizontalSpacing: horizontalSpacing),
            maxWidth: maxWidth, verticalSpacing: verticalSpacing)
    }

    /// 带 rows 的版本:调用方(WrapLayout 的 Layout 壳)把换行分组缓存住之后直接喂进来,
    /// sizeThatFits/placeSubviews 不再各自重算一遍 rows。
    public static func totalSize(
        rows: [Row], maxWidth: CGFloat, verticalSpacing: CGFloat
    ) -> CGSize {
        let totalHeight = rows.reduce(0) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        return CGSize(width: maxWidth, height: totalHeight)
    }

    /// 排完之后**文字真正占据**的那块矩形(在 bounds 坐标系里)。
    ///
    /// 跟 totalSize 是两回事:那个返回的是**布局尺寸**,宽度恒等于容器给的 maxWidth
    /// (撑满是刻意的 —— 对唱左右对齐要靠它才有地方可对)。这个返回的是内容自己的
    /// 包围盒,宽度 = 最宽那一行的宽度。
    ///
    /// 给"鼠标划过歌词才让开"用:原来的判据是整个窗口矩形
    /// `window.frame.contains(鼠标)`,而窗口比文字大得多 —— 上下有卡片内边距和播放
    /// 控制槽位、左右是 WrapLayout 撑满留下的空白,于是指针在歌词**附近**就触发了淡出。
    ///
    /// 每一行各自按 rowAlignment 对齐,所以并集的宽度就是最宽行的宽度、位置随对齐方式:
    /// 靠左时贴 bounds.minX、靠右时贴 bounds.maxX、居中时两边等分。
    public static func contentBounds(
        rows: [Row], bounds: CGRect, verticalSpacing: CGFloat, rowAlignment: RowAlignment
    ) -> CGRect {
        guard !rows.isEmpty else { return .zero }
        let widest = rows.reduce(CGFloat(0)) { max($0, $1.width) }
        let height = rows.reduce(0) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        guard widest > 0, height > 0 else { return .zero }
        let slack = max(0, bounds.width - widest)
        let x: CGFloat
        switch rowAlignment {
        case .leading: x = bounds.minX
        case .trailing: x = bounds.minX + slack
        case .center: x = bounds.minX + slack / 2
        }
        return CGRect(x: x, y: bounds.minY, width: min(widest, bounds.width), height: height)
    }

    /// 画的时候按多宽折行。`sizeThatFits` 定高度时用的是提议宽度 `sized`,视图真正放下去的 `bounds` 被对齐到像素;
    /// 两者只差这一点(不到 1pt)时按 `sized` 折,画出来的行数才是高度里算进去的行数(见 04 章决策 45)。
    public static func drawWidth(sized: CGFloat?, bounds: CGFloat) -> CGFloat {
        guard let sized, abs(sized - bounds) < 1 else { return bounds }
        return sized
    }

    /// `sizeThatFits` 收到的提议宽度里能拿来记文字矩形、定折行宽度的那种:有限而且大于 0。SwiftUI 也会按 0 宽问尺寸
    /// (新建的托管视图初始大小就是 0),那时每个词各占一行,记下来就是一条 1pt 宽的假矩形,指针判定会一直读到它。
    public static func usableWidth(_ proposed: CGFloat?) -> CGFloat? {
        guard let proposed, proposed.isFinite, proposed > 0 else { return nil }
        return proposed
    }

    /// 没有宽度约束时的兜底尺寸:全部铺成一行。理论上走不到——调用方所在的 VStack 总会
    /// 给一个有限宽度。
    public static func unconstrainedSize(sizes: [CGSize], horizontalSpacing: CGFloat) -> CGSize {
        let totalWidth = sizes.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, sizes.count - 1)) * horizontalSpacing
        return CGSize(width: totalWidth, height: sizes.map(\.height).max() ?? 0)
    }

    /// 各项按基线对齐时每一折行要多高:这一行最高的上沿加最深的下沿(下沿 = 项高 − 上沿,含行距)。
    /// 各项上沿、高都一样的行原样不变;`ascents` 个数对不上时原样返回。
    public static func baselineRows(_ rows: [Row], sizes: [CGSize], ascents: [CGFloat]) -> [Row] {
        guard ascents.count == sizes.count else { return rows }
        return rows.map { row in
            let top = row.indices.map { ascents[$0] }.max() ?? 0
            let below = row.indices.map { sizes[$0].height - ascents[$0] }.max() ?? 0
            return Row(indices: row.indices, width: row.width, height: max(row.height, top + below))
        }
    }

    /// 每一项落在第几折行(`rows` 里的下标)。不在任何一行里的项为 -1。
    public static func rowNumbers(rows: [Row], count: Int) -> [Int] {
        var out = [Int](repeating: -1, count: count)
        for (r, row) in rows.enumerated() {
            for i in row.indices where i >= 0 && i < count { out[i] = r }
        }
        return out
    }

    /// 从右往左的行:每一折行里的项在这一行占的横向范围内左右镜像,行的对齐不变、行内词序反过来。
    /// 按折行分组,不按 y 分组:各项按自己的行框竖直摆时同一折行的 y 不一定相等(带尾空格的词落在另一款字体上,
    /// 行框高差 1pt),按 y 分组会把一折行拆成几组各自镜像,词序就乱了(见 07 章决策 219)。
    public struct RowMirror: Sendable {
        /// 每一折行里各项占的横向范围。
        public let spans: [ClosedRange<CGFloat>?]
        /// 每一项落在第几折行。
        public let rowOf: [Int]
        private let rows: [Row]

        public init(rows: [Row], placements: [Placement]) {
            self.rows = rows
            let count = placements.map(\.index).max().map { $0 + 1 } ?? 0
            rowOf = WrapLayoutMath.rowNumbers(rows: rows, count: count)
            var spans = [ClosedRange<CGFloat>?](repeating: nil, count: rows.count)
            for p in placements where p.index < rowOf.count && rowOf[p.index] >= 0 {
                let r = rowOf[p.index]
                let lo = min(spans[r]?.lowerBound ?? p.origin.x, p.origin.x)
                let hi = max(spans[r]?.upperBound ?? p.origin.x + p.size.width, p.origin.x + p.size.width)
                spans[r] = lo...hi
            }
            self.spans = spans
        }

        /// 第 `row` 折行的最后一项(读的方向上),它的尾空格镜像后落在行的左端。
        public func lastItem(row: Int) -> Int? {
            row >= 0 && row < rows.count ? rows[row].indices.last : nil
        }

        /// 一段 [minX, minX + width] 镜像后的左沿。`shift`:整行再往左挪多少(行尾那一项的尾空格宽)。
        public func mirroredMinX(_ minX: CGFloat, width: CGFloat, row: Int, shift: CGFloat = 0) -> CGFloat {
            guard row >= 0, row < spans.count, let span = spans[row] else { return minX }
            return span.lowerBound + span.upperBound - (minX + width) - shift
        }
    }

    /// 每个子视图的最终位置。行内按 rowAlignment 居中/靠左/靠右,竖直方向在本行内居中。
    public static func placements(
        sizes: [CGSize], bounds: CGRect, horizontalSpacing: CGFloat, verticalSpacing: CGFloat,
        rowAlignment: RowAlignment
    ) -> [Placement] {
        placements(
            rows: rows(sizes: sizes, maxWidth: bounds.width, horizontalSpacing: horizontalSpacing),
            sizes: sizes, bounds: bounds,
            horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing,
            rowAlignment: rowAlignment)
    }

    /// 带 rows 的版本,理由见 totalSize(rows:) 注释。
    /// `trailingSpaces`:每一项末尾空白的宽,对齐时一行的宽扣掉这一行最后一项的那一截(同悬浮歌词逐字主行,
    /// 不然居中的行左偏半个空格、靠右的行离右边差一个空格)。nil 或个数对不上 = 不扣。
    /// `ascents`:每一项从顶到基线多高。给了就按基线对齐:同一折行各项的基线落在这一行最高的上沿处,
    /// 行高先用 `baselineRows` 放够;nil 或个数对不上 = 各项在行内竖直居中。混排的行(谚文、天城文夹英文,
    /// 带尾空格的词落在另一款字体上)各项行框高矮不一,居中摆的话基线一高一低(见 07 章决策 219)。
    public static func placements(
        rows: [Row], sizes: [CGSize], bounds: CGRect,
        horizontalSpacing: CGFloat, verticalSpacing: CGFloat,
        rowAlignment: RowAlignment, trailingSpaces: [CGFloat]? = nil, ascents: [CGFloat]? = nil
    ) -> [Placement] {
        var result: [Placement] = []
        result.reserveCapacity(sizes.count)
        var y = bounds.minY
        let spaces = trailingSpaces?.count == sizes.count ? trailingSpaces : nil
        let tops = ascents?.count == sizes.count ? ascents : nil
        for row in rows {
            let rowTop = tops.map { t in row.indices.map { t[$0] }.max() ?? 0 }
            let tail = spaces.flatMap { s in row.indices.last.map { s[$0] } } ?? 0
            let slack = max(0, bounds.width - (row.width - tail))
            let indent: CGFloat
            switch rowAlignment {
            case .center: indent = slack / 2
            case .leading: indent = 0
            case .trailing: indent = slack
            }
            var x = bounds.minX + indent
            for i in row.indices {
                let size = sizes[i]
                let top = tops.flatMap { t in rowTop.map { $0 - t[i] } } ?? (row.height - size.height) / 2
                result.append(Placement(index: i, origin: CGPoint(x: x, y: y + top), size: size))
                x += size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
        return result
    }
}
