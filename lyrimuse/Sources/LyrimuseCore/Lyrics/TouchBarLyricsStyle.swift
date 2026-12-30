import Foundation
import LyrimuseCoreBase

/// 触控栏歌词句的颜色从哪来:白色、封面主色(取不到时白色)、用户自选的颜色、沿歌词流动的彩虹(`RainbowLyrics`)。
/// 见 17 章决策 51、17 章决策 54。
public enum TouchBarLyricsColorMode: String, CaseIterable, Sendable {
    case white
    case cover
    case custom
    case rainbow

    /// 存着的值;没存过时按旧的「跟随封面」开关落档(开着 → 跟随封面,关着 → 白色),两样都没存过用 `fallback`。
    public static func resolved(stored: String?, legacyFollowsCover: Bool?,
                                fallback: TouchBarLyricsColorMode) -> TouchBarLyricsColorMode {
        if let stored, let mode = TouchBarLyricsColorMode(rawValue: stored) { return mode }
        if let legacyFollowsCover { return legacyFollowsCover ? .cover : .white }
        return fallback
    }
}

/// 触控栏歌词的字号:默认 16pt,可调 13~20pt。上限按触控栏 30pt 的高定:图层行的位图高 = 字体上下伸 + 2pt,
/// 系统字体 20pt 约 26pt,23pt 就顶满 30pt(selftest 按系统字体逐档核着)。存着的值越界时,用的地方夹回区间。
/// 副行开着时两行的字号不听这一项,见下面「副行开着时的两行」。
public enum TouchBarLyricsStyle {
    public static let fontSizeRange: ClosedRange<Double> = 13...20
    public static let defaultFontSize: Double = 16

    /// 夹进 `fontSizeRange`;不是有限数(存坏了)时用默认值。
    public static func clampedFontSize(_ size: Double) -> Double {
        guard size.isFinite else { return defaultFontSize }
        return min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    /// 「字号」这一项会不会用上(设置页和面板快捷设置据此显示滑杆,还是一句「由副行决定」):副行关着时用;选了译文 / 读音、
    /// 「无译文时 / 无读音时」选了只显示歌词时,没有那一档的歌收成一行,也用。
    public static func fontSizeApplies(secondary: LyricSecondaryLine, fallback: LyricSecondaryFallback) -> Bool {
        secondary.mayShowMainOnly(fallback: fallback)
    }

    // MARK: - 副行开着时的两行(实测)
    //
    // 两行一起放进触控栏的 30pt 高,字号由这个高定:主行 14pt(字重同单行)、副行 11pt(细一档)。图层行的位图高是
    // 字体上下伸 + 2pt(系统字体 14pt → 19pt、11pt → 15pt),两张合计 34pt 放不进 30pt,所以两格上下叠一点:主行那一格
    // 上缘探出触控栏 1.5pt、副行那一格下缘探出 1pt,探出去的是位图上下那 1pt 留白和大写字母上的重音符(顶出 0.5pt)。
    // 按这两个落点量过墨迹(中日韩字、带下伸的拉丁字母,selftest 照图层行画字的办法逐项量着):主行汉字顶离上缘 1.5pt,
    // 副行汉字底离下缘 1.5pt,两行汉字之间空 2.5pt,主行 g / y 的下伸离副行汉字顶 1pt。

    public static let twoRowMainFontSize: Double = 14
    public static let twoRowSecondaryFontSize: Double = 11
    /// 两行各自那一格的上缘(离触控栏上缘多少点,负数 = 探出去)和高。高就是那一行的位图高:图层行把位图垂直居中在
    /// 自己那一格里,两者相等时位图正好落在这一格上。
    public static let twoRowMainTop: Double = -1.5
    public static let twoRowMainHeight: Double = 19
    public static let twoRowSecondaryTop: Double = 16
    public static let twoRowSecondaryHeight: Double = 15

    /// 读音在上(副行是整行读音、「注音位置」选上方)时两格的上缘。**不是把上面那两个数镜像过来**:两行字号不同、
    /// 墨迹在各自那一格里也不居中 —— 14pt 那张位图的 g / y 下伸到格内 18.0(格高 19)、底下只剩 1pt,镜像过去
    /// 整条触控栏的下缘就把它裁了。按同一套量法重定:读音那一格贴着上缘(大写字母上的重音符正好顶到边),歌词那一格
    /// 往下排到下伸离下缘还剩 0.5pt。量出来读音汉字顶离上缘 1.5pt、歌词汉字底离下缘 2.0pt、两行汉字之间空 2.0pt、
    /// 读音的 g / y 下伸离歌词汉字顶 1.5pt。见 17 章决策 68。
    public static let twoRowReadingAboveSecondaryTop: Double = 0
    public static let twoRowReadingAboveMainTop: Double = 11.5

    /// 两行各自那一格的上缘,按读音排在上面还是下面取。
    public static func twoRowTops(readingOnTop: Bool) -> (main: Double, secondary: Double) {
        readingOnTop ? (twoRowReadingAboveMainTop, twoRowReadingAboveSecondaryTop)
                     : (twoRowMainTop, twoRowSecondaryTop)
    }

    /// 副行的不透明度(乘在歌词色上),同灵动岛副行那三档:译文 75%、读音 60%、下一句 45%(它是预告,不跟正在唱的
    /// 这一句抢眼)。不显示是 0。
    public static func secondaryRowOpacity(for kind: LyricSecondaryLine) -> Double {
        switch kind {
        case .off: return 0
        case .nextLine: return 0.45
        case .translation: return 0.75
        case .romanization: return 0.6
        }
    }

    /// 副行放不下时跟不跟主行滚:译文、读音是正在唱的这一句,跟主行同一个起点、按主行这一句的时长配速滚;下一句还没唱到,
    /// 不滚,停在句首、尾部渐隐(同悬浮歌词、灵动岛的下一句)。见 17 章决策 61。
    public static func secondaryRowScrolls(for kind: LyricSecondaryLine) -> Bool {
        switch kind {
        case .nextLine: return false
        case .off, .translation, .romanization: return true
        }
    }

    // MARK: - 暗部亮度
    //
    // 「暗部亮度」:没唱到的字直接打这个折;副行三档(`secondaryRowOpacity(for:)`)按它跟默认值的比例同比抬,封顶 1。
    // 默认值时跟加这一项之前一样。见 17 章决策 51。

    public static let dimLevelRange: ClosedRange<Double> = 0.2...1
    public static let defaultDimLevel: Double = 0.45

    /// 夹进 `dimLevelRange`;不是有限数(存坏了)时用默认值。
    public static func clampedDimLevel(_ level: Double) -> Double {
        guard level.isFinite else { return defaultDimLevel }
        return min(max(level, dimLevelRange.lowerBound), dimLevelRange.upperBound)
    }

    /// 副行在这一档暗部亮度下的不透明度。
    public static func secondaryRowOpacity(for kind: LyricSecondaryLine, dimLevel: Double) -> Double {
        min(1, secondaryRowOpacity(for: kind) * clampedDimLevel(dimLevel) / defaultDimLevel)
    }

    /// 黑底上打折的歌词色(未唱的部分、副行的「下一句」):效果同在黑底上打 `opacity` 这个透明度,但压暗之后的感知亮度(Rec.709
    /// luma)不低于白色打同一个折 —— 封面色本来就比白暗,直接打折在黑底上发糊。不够时朝白色混到那个亮度(同
    /// `CoverAccentMath.accentForDarkBackdrop` 的提法),色相族不变、饱和度跟着变淡;白色进来就是白打这个折的灰。
    /// 结果按不透明色用,只对恒黑的触控栏底成立。见 17 章决策 30。
    public static func dimmedOnBlack(r: Double, g: Double, b: Double, opacity: Double) -> (r: Double, g: Double, b: Double) {
        CoverAccentMath.accentForDarkBackdrop(r: r * opacity, g: g * opacity, b: b * opacity, lumaFloor: opacity)
    }

    /// 副行在黑底上的颜色(不透明)。译文、读音跟主行同时显示、说的是同一句,只在歌词色上打折、不往亮里补,感知亮度恒为主行的
    /// 那个折,不会亮过主行;「下一句」同未唱的部分,照 `dimmedOnBlack` 补亮。见 17 章决策 72。
    public static func secondaryRowOnBlack(r: Double, g: Double, b: Double, kind: LyricSecondaryLine,
                                           dimLevel: Double) -> (r: Double, g: Double, b: Double) {
        let opacity = secondaryRowOpacity(for: kind, dimLevel: dimLevel)
        switch kind {
        case .off, .nextLine: return dimmedOnBlack(r: r, g: g, b: b, opacity: opacity)
        case .translation, .romanization: return (r * opacity, g * opacity, b * opacity)
        }
    }

    // MARK: - 展开态的版面(实测)
    //
    // 系统模态条默认只占触控栏左边给 App 的那一块,右边收起的功能栏一直在;开了「展开时隐藏功能栏」时占满整条,
    // 功能栏和系统左端的 ✕ 一起收起(✕ 换成 App 自己的收起键)。真触控栏上歌词那一格填满剩下的宽度,由系统按
    // 此刻实际给 App 多宽来分;下面这几个数是默认的那一种(Xcode 触控栏模拟器 2nd generation、功能栏收起、里面多一枚
    // 第三方图标时实测),只给设置页预览和「本句会横向滚动」的判断用。左右怎么排(`TouchBarSlot.order`)不改宽度。

    /// 系统模态条给 App 的那一块的宽(左端的收起键也在里面)。
    public static let systemModalWidth: Double = 685
    /// 隐藏功能栏时系统模态条的宽:整条触控栏,左端没有系统的收起键。
    public static let fullWidthModalWidth: Double = 1004
    /// 第一项的左缘(收起键连同它两侧的留白)。隐藏功能栏时是 App 自己那颗收起键连同它后面的间距,数一样。
    public static let firstItemX: Double = 64
    /// 相邻两项之间的间距(系统定的)。
    public static let itemSpacing: Double = 8
    /// App 自己那颗收起键的宽:连同后面的间距正好等于 `firstItemX`,两种模式下封面、三键、歌词的左缘对得上。
    public static let collapseItemWidth: Double = 56
    /// 封面那一项(30pt)连同它后面的间距(8pt)。
    public static let artworkSlot: Double = 38
    /// 三键加设置键那一项(4 × 44 的分段控件,实测 182pt;只有三键时是 136pt)连同它后面的间距。
    public static let controlsSlot: Double = 190
    /// 「⋯」键的宽(定宽,同三键的一格)。
    public static let moreKeyWidth: Double = 44
    /// 「⋯」键连同它前面的间距。
    public static let moreKeySlot: Double = moreKeyWidth + itemSpacing

    // MARK: - 1st generation:左端是一颗虚拟 Esc 键(实测)
    //
    // 左端 0~80pt 是系统的 Esc 那一格。系统模态条一展开就占掉它(默认展开时换成系统的 ✕,隐藏功能栏时整条盖住);
    // App 用 `escapeKeyReplacementItemIdentifier` 放回自己那颗 esc 键之后,两种展开方式下都是 esc 键贴左缘、收起键
    // 从 80pt 起排,封面、三键、歌词的左缘一样。Xcode 触控栏模拟器 1st generation 实测,见 17 章决策 36。

    /// App 自己那颗 esc 键的宽,同系统的 Esc 键。
    public static let escapeKeyWidth: Double = 64
    /// 系统的 Esc 那一格:esc 键连同它后面的间距(系统定的 16pt)。
    public static let escapeSlotWidth: Double = 80
    /// 1st generation 上系统模态条给 App 的那一块(从左缘算起,Esc 那一格也在里面)。
    public static let systemModalWidthWithEscapeKey: Double = 765
    /// 1st generation 上隐藏功能栏时系统模态条的宽:整条触控栏。
    public static let fullWidthModalWidthWithEscapeKey: Double = 1085

    /// 歌词那一格分到的宽:收起键、封面、三键、「⋯」键之后剩下的全给它。`escapeKey`(1st generation,左端放了自己的
    /// esc 键)时前面多一个 Esc 那一格。`hidesCollapseKey`(「隐藏收起键」生效,`TouchBarSlot.hidesCollapseKey`)时
    /// 左端没有收起键那一段,第一项贴左缘(或贴着 Esc 那一格)。
    public static func lyricsWidth(showsArtwork: Bool, showsControls: Bool, hidesControlStrip: Bool = false,
                                   escapeKey: Bool = false, showsMoreKey: Bool = false,
                                   hidesCollapseKey: Bool = false) -> Double {
        let modal = escapeKey
            ? (hidesControlStrip ? fullWidthModalWidthWithEscapeKey : systemModalWidthWithEscapeKey)
            : (hidesControlStrip ? fullWidthModalWidth : systemModalWidth)
        return modal - (escapeKey ? escapeSlotWidth : 0) - (hidesCollapseKey ? 0 : firstItemX)
            - (showsArtwork ? artworkSlot : 0) - (showsControls ? controlsSlot : 0) - (showsMoreKey ? moreKeySlot : 0)
    }

    /// 机身中线落在整条触控栏的哪一点(从触控栏左缘算)。触控栏在机身上不居中:2nd generation 左边的实体 esc 比右边的
    /// Touch ID 宽,中线在栏中点左边;1st generation 的虚拟 Esc 那一格算在栏里,中线在栏中点右边一点。见 17 章决策 69。
    public static let machineCenterX: Double = 489.67
    public static let machineCenterXWithEscapeKey: Double = 546

    /// 占满整条时「居中」对准机身中线而不是栏中点,要在栏中点的基础上再挪多少点(负 = 往左)。不占满时对齐的是给 App
    /// 的那一块,不加这一段。
    public static func machineCenterOffset(escapeKey: Bool, fullWidth: Bool) -> Double {
        guard fullWidth else { return 0 }
        return escapeKey ? machineCenterXWithEscapeKey - fullWidthModalWidthWithEscapeKey / 2
            : machineCenterX - fullWidthModalWidth / 2
    }

    /// 「居中」时歌词那一格的中心要挪多少点才对上展开条的中心(负 = 往左;`LyricLayerRowSpec.centerShift`)。
    /// 歌词格填满左右两侧之间的宽,它的中心比展开条中心偏 (左侧占的宽 − 右侧占的宽) / 2,跟展开条多宽无关。
    /// 左侧:收起键那一段(系统的 ✕ 或自己那颗,`firstItemX`,`slots` 里有没有 `.collapse` 都算;「隐藏收起键」生效时
    /// `hidesCollapseKey` 不算)、`escapeKey` 时的 Esc 那一格,加摆在歌词左边的封面 / 三键;右侧:摆在右边的封面 / 三键
    /// 和「⋯」键。展开条不占满时对齐的是给 App 的那一块(右边的功能栏不算);`fullWidth`(隐藏功能栏、占满整条)时
    /// 再加 `machineCenterOffset`,对准机身中线。偏移是看到的方向,从右往左的行由图层行取反。见 17 章决策 66、69。
    public static func centerShift(slots: [TouchBarSlot], escapeKey: Bool, fullWidth: Bool,
                                   hidesCollapseKey: Bool = false) -> Double {
        guard let lyrics = slots.firstIndex(of: .lyrics) else { return 0 }
        func width(_ slot: TouchBarSlot) -> Double {
            switch slot {
            case .artwork: return artworkSlot
            case .controls: return controlsSlot
            case .more: return moreKeySlot
            case .collapse, .lyrics: return 0
            }
        }
        let leading = (escapeKey ? escapeSlotWidth : 0) + (hidesCollapseKey ? 0 : firstItemX)
            + slots[..<lyrics].map(width).reduce(0, +)
        let trailing = slots[(lyrics + 1)...].map(width).reduce(0, +)
        return (trailing - leading) / 2 + machineCenterOffset(escapeKey: escapeKey, fullWidth: fullWidth)
    }
}
