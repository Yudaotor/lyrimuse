import Foundation

/// 歌词管理 / 搜索候选预览里长内容各行的位置:行数到 `LyricsLayerRowWindow.previewPartialRows` 时只建视口附近的行
/// (见 11 章决策 204);到没到由用它的一方判,建了这份就一律只建一部分。没建过的行按估算的高度占位,建出来量到真高就换上;换的时候用 `anchor(at:)` / `y(of:)` 让视口
/// 顶上那一行留在原处,看着的内容不挪。
///
/// 只管数,不碰视图:坐标是预览内容的(从上往下),第一行上面空 `top`,最后一行下面空 `bottom`。
public struct LyricsPreviewRowStack: Sendable {
    /// 视口顶上那一行,和视口顶边离它顶边多远(在它上面时是负的)。
    public struct Anchor: Equatable, Sendable {
        public let row: Int
        public let offset: CGFloat
    }

    public let spacing: CGFloat
    public let top: CGFloat
    public let bottom: CGFloat
    public private(set) var heights: [CGFloat]
    public private(set) var tops: [CGFloat] = []
    private var measured: [Bool]
    private var window: LyricsLayerRowWindow

    /// 此刻建着的行号,升序。
    public var built: [Int] { window.built }
    public var contentHeight: CGFloat { (tops.last ?? top) + (heights.last ?? 0) + bottom }

    public init(estimates: [CGFloat], spacing: CGFloat, top: CGFloat, bottom: CGFloat) {
        heights = estimates
        self.spacing = spacing
        self.top = top
        self.bottom = bottom
        measured = Array(repeating: false, count: estimates.count)
        window = LyricsLayerRowWindow(rows: estimates.count, partialFrom: 0)
        restack()
    }

    /// 宽度变了:各行换成新宽度下的估算,建着的行照旧建着、等重新量。
    public mutating func replaceEstimates(_ estimates: [CGFloat]) {
        guard estimates.count == heights.count else { return }
        heights = estimates
        measured = Array(repeating: false, count: estimates.count)
        restack()
    }

    /// 建出来的行量到的真高。返回有没有行的高度跟占位的不一样。
    @discardableResult
    public mutating func measure(_ values: [(row: Int, height: CGFloat)]) -> Bool {
        var changed = false
        for (row, height) in values where heights.indices.contains(row) {
            measured[row] = true
            if abs(heights[row] - height) > 0.01 {
                heights[row] = height
                changed = true
            }
        }
        if changed { restack() }
        return changed
    }

    /// 建 `scrolls` 这几个滚动位置附近的行,`trims` 为真时拆掉离哪一处都远的。返回建着的行变没变。
    public mutating func show(scrolls: [CGFloat], viewport: CGFloat, trims: Bool) -> Bool {
        let areas = scrolls.map { LyricsLayerRowWindow.Area(tops: tops, scroll: $0) }
        return !window.update(areas: areas, heights: heights, viewport: viewport, pinned: [], trims: trims).isEmpty
    }

    /// 这一行摆到视口正中时的滚动位置,没按内容两头收。
    public func scroll(centering row: Int, viewport: CGFloat) -> CGFloat? {
        heights.indices.contains(row) ? tops[row] + heights[row] / 2 - viewport / 2 : nil
    }

    /// 滚到 `scroll` 时看得见的行是不是都量过真高。
    public func isMeasured(from scroll: CGFloat, viewport: CGFloat) -> Bool {
        LyricsLayerRowWindow.rows(tops: tops, heights: heights, from: scroll, to: scroll + viewport).allSatisfy { measured[$0] }
    }

    public func anchor(at y: CGFloat) -> Anchor? {
        guard !heights.isEmpty else { return nil }
        let row = min(LyricsLayerRowWindow.rows(tops: tops, heights: heights, from: y, to: y).lowerBound, heights.count - 1)
        return Anchor(row: row, offset: y - tops[row])
    }

    public func y(of anchor: Anchor) -> CGFloat? {
        tops.indices.contains(anchor.row) ? tops[anchor.row] + anchor.offset : nil
    }

    private mutating func restack() {
        var y = top
        tops = heights.map { height in
            defer { y += height + spacing }
            return y
        }
    }
}

/// 一段字在给定宽度里大约折成几行、多高:逐字符累加字宽、按词折行(汉字假名谚文处处能折),不排版。给还没建出来的行占位用,
/// 差一点不要紧,建出来会换成真高。字宽、行高按字符记住,几千行一起算是几毫秒。
public struct LyricsWrapEstimate {
    public struct Glyph: Sendable {
        public let advance: CGFloat
        /// 用得着这个字符的那一行多高(字体回退的字比正文字体高)。
        public let lineHeight: CGFloat

        public init(advance: CGFloat, lineHeight: CGFloat) {
            self.advance = advance
            self.lineHeight = lineHeight
        }
    }

    private let glyph: (Unicode.Scalar) -> Glyph
    private var ascii: [Glyph?] = Array(repeating: nil, count: 128)
    private var others: [UInt32: Glyph] = [:]

    public init(glyph: @escaping (Unicode.Scalar) -> Glyph) {
        self.glyph = glyph
    }

    private mutating func lookup(_ scalar: Unicode.Scalar) -> Glyph {
        let value = Int(scalar.value)
        if value < 128 {
            if let known = ascii[value] { return known }
            let new = glyph(scalar)
            ascii[value] = new
            return new
        }
        if let known = others[scalar.value] { return known }
        let new = glyph(scalar)
        others[scalar.value] = new
        return new
    }

    /// 单独一行(不折)有多宽。
    public mutating func width(_ text: String) -> CGFloat {
        text.unicodeScalars.reduce(0) { $0 + lookup($1).advance }
    }

    public mutating func height(_ text: String, width: CGFloat) -> CGFloat {
        var total: CGFloat = 0
        var line: CGFloat = 0, lineHeight = lookup(" ").lineHeight
        var word: CGFloat = 0, wordHeight: CGFloat = 0
        let blank = lineHeight
        func breakLine() {
            total += lineHeight
            line = 0
            lineHeight = blank
        }
        func endWord() {
            if line > 0, line + word > width { breakLine() }
            lineHeight = max(lineHeight, wordHeight)
            while word > width, width > 0 {
                let tall = lineHeight
                breakLine()
                lineHeight = tall
                word -= width
            }
            line += word
            word = 0
            wordHeight = 0
        }
        for scalar in text.unicodeScalars {
            let g = lookup(scalar)
            switch scalar.value {
            case 0x0A:
                endWord()
                breakLine()
            case 0x20, 0x09:
                endWord()
                line += g.advance
            case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF01...0xFF60, 0x20000...0x3FFFF:
                endWord()
                word = g.advance
                wordHeight = g.lineHeight
                endWord()
            default:
                word += g.advance
                wordHeight = max(wordHeight, g.lineHeight)
            }
        }
        endWord()
        return total + lineHeight
    }
}
