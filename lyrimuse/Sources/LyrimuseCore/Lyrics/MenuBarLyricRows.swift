import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 菜单栏歌词双排(副行开着)时两行的几何(用户在五档 HTML 对比里选了 B 方案)。
///
/// 硬约束:状态栏项的按钮**恒 22pt 高**(`NSStatusBar.system.thickness`;带刘海的机器菜单栏本身 33pt、
/// 外接屏 24pt,按钮都是 22),两行只能塞进这 22pt。本机实测 SF 字面高(ascender − descender):
/// 8→9.42、9→10.60、9.5→11.19、10→11.78、11→12.96、13→15.31。任何「主 ≥10 + 副 ≥9」的组合两行字面
/// 合计 22.4pt、超框 0.4pt,但汉字 / 假名墨迹只占字面框约九成、拉丁字只有 g/y 的下伸部分贴边,实际不裁;
/// 唯一不超框的是 10 + 8(21.2),看起来跟 10 + 9 差别很小、副行反而更小。五档对比(A 现状 13 单行 /
/// B 10+9 / C 9.5+9.5 参考实现的等分 / D 11+8 / E 10+8)用 App 同一套字体离屏真渲后,用户选 B:
/// Retina 上两行都清楚、主副有别;C 分不出主次;D/E 的 8pt 副行在 1x 外接屏上会糊。
///
/// 所以双排下**两行字号是常量**、不听「字号」滑杆(那根滑杆的上限 16 本来就是按"行高 ≤ 22"推出来的,
/// 同一条约束在双排下把每行压到 ≤10)。粗细仍听用户的。
///
/// 纯函数、无状态,selftest 覆盖。渲染侧(`MenuBarScrollingLabel.contentGeometry`)按这里的布局摆
/// 两个图层,位图高度与基线见 `rowMetrics`(恒按同字号的系统字体)。
public enum MenuBarLyricRows {
    /// 状态栏项按钮的高度。渲染侧实际传的是 `bounds.height`(它就是这个数),这里的常量给 selftest 和
    /// 设置页预览(那条仿菜单栏里 Representable 的 frame 高)用。
    public static let buttonHeight: CGFloat = 22
    /// 主行字号(B 方案)。
    public static let mainPointSize: CGFloat = 10
    /// 副行字号(B 方案)。
    public static let secondaryPointSize: CGFloat = 9
    /// 装不下的那一行渐隐多宽:主行滚动时两头(`MenuBarMarquee.edgeFade`),副行只在右端。副行**不滚**:两行各滚各的会乱,而副行本来就是辅助信息,
    /// 尾部看不全可以接受(跟灵动岛副行同一条规则)。
    public static let tailFadeWidth: CGFloat = 14
    /// 读音排在上面时,两格各往按钮外让多少。
    ///
    /// 22pt 里塞 12 + 11 两格,总得重叠 1pt。原文在上时那 1pt 落在原文那行底下的留白和读音那行顶上的
    /// 留白之间,墨迹不碰;**对调之后碰**:读音是罗马音(拉丁小写),g / y / p 的下伸顶到位图底、底下不留白,
    /// 而原文的汉字 / 假名 / 带重音大写顶到位图顶、上面也不留白 —— 实测十六种字体 × 两档字重,两行墨迹
    /// 一律叠 1pt。两格各往外让 1pt,净出 1pt 空隙;让出去的是各自另一头的留白(系统字体下读音那行顶上
    /// 留 1.5～2pt、原文那行底下留 1pt,墨迹都还在按钮里,根图层 `masksToBounds` 裁掉的只是空白)。
    /// 见 06 章决策 129。
    public static let readingAboveOverhang: CGFloat = 1

    /// 一行位图的高度与基线(基线 = 离位图底边多高)。
    ///
    /// **两个数都按系统字体算,不按用户选的字体**:字体自报的上伸 / 下伸差别很大(10pt 下 SF 12pt,
    /// 苹方 / 宋体 / 楷体 / 圆体 14～15pt,冬青黑体 11pt,留白多少各不相同),照它排,字高大的两行叠在一起、
    /// 字高小的下伸被裁;而同一字号下各字体真正的墨迹落在基线上下差不多的位置。所以两行的格子和基线恒按
    /// 系统字体摆,用户字体只管画在这条基线上。系统字体下跟按它自己排逐像素相同。见 06 章决策 36。
    ///
    /// - Parameters: ascender / descender 取同字号系统菜单栏字体的(descender 为负)。
    public static func rowMetrics(ascender: CGFloat, descender: CGFloat) -> (height: CGFloat, baseline: CGFloat) {
        (ceil(ascender - descender), ceil(-descender))
    }

    /// 两行在按钮里的纵向落点(视图坐标,原点左下、y 向上)。哪一行在上看 `layout` 的 `secondaryOnTop`。
    public struct Layout: Equatable, Sendable {
        public let mainY: CGFloat
        public let mainHeight: CGFloat
        public let secondaryY: CGFloat
        public let secondaryHeight: CGFloat
    }

    /// - Parameters:
    ///   - mainHeight / secondaryHeight: 两行位图的点高(= `rowMetrics` 的 height)。
    ///   - buttonHeight: 按钮高(22)。
    ///   - secondaryOnTop: 副行排在主行上面(副行是整行读音、「注音位置」选上方,
    ///     `LyricSecondaryLine.readingSitsAboveMain`)。两行只换上下,高度、重叠量、按钮高都不变。
    ///
    /// 装得下(两行合计 ≤ 按钮高):整块垂直居中(余量取整到整点,跟单行那条 `((h − lineHeight) / 2).rounded()`
    /// 同一口径),两格不重叠,谁在上只换顺序。装不下(10pt/9pt 实测 12 + 11 = 23 > 22):原文在上时原文
    /// 贴顶、读音贴底,中间重叠合计 − 按钮高(=1pt),重叠落在两头的留白里(见类型注释里的字面高账);
    /// 读音在上时两格各往按钮外让 `readingAboveOverhang`,净出 1pt 空隙(那条常量的注释讲了为什么不能
    /// 照原来那样贴边)。
    public static func layout(mainHeight: CGFloat, secondaryHeight: CGFloat, buttonHeight: CGFloat,
                              secondaryOnTop: Bool = false) -> Layout {
        let total = mainHeight + secondaryHeight
        if total <= buttonHeight {
            let gap = ((buttonHeight - total) / 2).rounded()
            let topHeight = secondaryOnTop ? secondaryHeight : mainHeight
            let topY = buttonHeight - gap - topHeight
            return Layout(mainY: secondaryOnTop ? gap : topY, mainHeight: mainHeight,
                          secondaryY: secondaryOnTop ? topY : gap, secondaryHeight: secondaryHeight)
        }
        if secondaryOnTop {
            return Layout(mainY: -readingAboveOverhang, mainHeight: mainHeight,
                          secondaryY: buttonHeight - secondaryHeight + readingAboveOverhang,
                          secondaryHeight: secondaryHeight)
        }
        return Layout(mainY: buttonHeight - mainHeight, mainHeight: mainHeight,
                      secondaryY: 0, secondaryHeight: secondaryHeight)
    }

    /// 副行图层的不透明度:译文最清楚、罗马音次之、下一句最淡(它是"预告",不该跟正在唱的这句抢眼),
    /// 不显示为 0。跟灵动岛副行的三档(0.75 / 0.6 / 0.45)同一个梯度,下一句这一档略提亮到 0.55 ——
    /// 9pt 在菜单栏上比灵动岛的 11pt 小,0.45 已经读不清。
    public static func secondaryOpacity(for kind: LyricSecondaryLine) -> Float {
        switch kind {
        case .off: return 0
        case .nextLine: return 0.55
        case .translation: return 0.75
        case .romanization: return 0.6
        }
    }
}
