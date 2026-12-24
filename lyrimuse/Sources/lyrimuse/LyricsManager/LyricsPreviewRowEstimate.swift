import AppKit
import CoreText
import LyrimuseCore

/// 长内容的预览里还没建出来的行大约多高(`LyricsPreviewRowPlan.estimates`)。字号、栏宽、行距跟 `LyricsManagerPreviewRow` 用的
/// 同一组数,那边改了这里跟着改;差一点只影响滚动条长短,行建出来就换成真高。
@MainActor
enum LyricsPreviewRowEstimate {
    private static var main = LyricsWrapEstimate(glyph: glyph(size: 16))
    private static var small = LyricsWrapEstimate(glyph: glyph(size: 13))
    private static var reading = LyricsWrapEstimate(glyph: glyph(size: 12))

    static func heights(rows: [LyricsPreviewRow], compare: [LyricsCompareCell]?, mode: LyricsManagerDisplayMode,
                        showsTimeColumn: Bool, width: CGFloat) -> [CGFloat] {
        let time = LyricsCompareLayout.timeWidth + LyricsCompareLayout.spacing
        guard let compare else {
            // 行尾还有一个 Spacer,跟正文之间同样隔一个 `spacing`。
            let column = width - (showsTimeColumn ? time : 0) - LyricsCompareLayout.spacing
            return rows.map { height($0, mode: mode, width: column) }
        }
        let column = (min(width, LyricsCompareLayout.maxWidth) - time - LyricsCompareLayout.deltaWidth
            - 2 * LyricsCompareLayout.spacing) / 2
        return rows.indices.map { i in
            let cell = compare.indices.contains(i) ? compare[i] : nil
            let own = cell?.kind == .onlyCurrent ? 0 : height(rows[i], mode: mode, width: column)
            guard let cell, !cell.continuation, !cell.currentRows.isEmpty else { return own }
            let others = cell.currentRows.reduce(CGFloat(cell.currentRows.count - 1) * 2) {
                $0 + height($1, mode: mode, width: column)
            }
            return max(own, others)
        }
    }

    private static func height(_ row: LyricsPreviewRow, mode: LyricsManagerDisplayMode, width: CGFloat) -> CGFloat {
        if mode == .romanization, let groups = row.romanizationGroups, !groups.isEmpty { return rubyHeight(groups, width: width) }
        let text = main.height(row.text, width: width)
        let secondary: String?
        switch mode {
        case .original: secondary = nil
        case .translation: secondary = row.translation
        case .romanization: secondary = row.romanization
        }
        guard let secondary, !secondary.isEmpty else { return text }
        return text + 3 + small.height(secondary, width: width)
    }

    /// 一组字一列、整组折行(`LyricsRubyLine`)。
    private static func rubyHeight(_ groups: [LyricsRubyGroup], width: CGFloat) -> CGFloat {
        var lines: CGFloat = 1, x: CGFloat = 0, tallest: CGFloat = 0
        for group in groups {
            let word = max(main.width(group.text), reading.width(group.romanization ?? " "))
            if x > 0, x + 3 + word > width {
                lines += 1
                x = word
            } else {
                x += (x > 0 ? 3 : 0) + word
            }
            tallest = max(tallest, main.height(group.text, width: .greatestFiniteMagnitude) + 1
                + reading.height(group.romanization ?? " ", width: .greatestFiniteMagnitude))
        }
        return lines * tallest + (lines - 1) * 4
    }

    private static func glyph(size: CGFloat) -> (Unicode.Scalar) -> LyricsWrapEstimate.Glyph {
        let base = NSFont.systemFont(ofSize: size) as CTFont
        return { scalar in
            let text = String(scalar)
            let units = Array(text.utf16)
            let font = CTFontCreateForString(base, text as CFString, CFRange(location: 0, length: units.count))
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advance, 1)
            return .init(advance: advance.width,
                         lineHeight: ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)))
        }
    }
}
