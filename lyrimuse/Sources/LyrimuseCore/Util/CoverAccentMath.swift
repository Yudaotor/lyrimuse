import Foundation

/// 封面取色的纯数值部分:把封面均值色调成能当文字色用的颜色(深色表面提亮、描边对比、灵动岛封面底的遮罩浓度),
/// 以及相对亮度和对比度。`LocalPlaybackSource` 上的同名成员转发到这里;歌词、样式计算(Lyrics、Util 下)直接用这里,不经过上层的 `LocalPlaybackSource`。
public enum CoverAccentMath {
    /// 把封面均值色调整成"能当文字色用"的亮度。纯函数,selftest 直接覆盖。
    ///
    /// 这条规则**只服务于永远深色的表面**(灵动岛)。它保证的是"够亮",
    /// 而桌面悬浮歌词压在壁纸/任意窗口上,"够亮"在浅色背景下正好是最坏的选择 ——
    /// 那一侧改走 accentAgainstStroke,见那里的注释。
    ///
    /// 不能在 RGB 空间按亮度整体乘一个 boost,两个毛病:
    ///  ① 近黑封面(纯黑背景专辑)均值可能只有 (2,1,3)/255,boost 达到 11 倍,于是把
    ///    JPEG 噪点放大成一个饱和的随机色 —— 同一张黑封面每次取到的颜色都不一样;
    ///  ② 乘法保持 RGB 比例 = 保持饱和度,一个暗而浓的酒红被提到该亮度后依然浓,
    ///    贴在歌词上非常刺眼。
    ///
    /// 在 HSB 空间处理:
    ///  - 近黑直接兜底成中性灰,不试图从噪点里"抢救"色相;
    ///  - 提亮多少,就按同一比例压低多少饱和度 —— 被提亮的颜色天然该更淡,这正是
    ///    人眼对"亮色"的预期,也避免了上面第 ② 条的刺眼。
    ///
    /// 手写 RGB与HSB 而不是用 NSColor:LyrimuseCore 这一层刻意不引入 AppKit
    /// (见 Package.swift 的单向依赖注释)。
    public static func brightenedAccent(
        r: Double, g: Double, b: Double, floor: Double = 0.62
    ) -> (r: Double, g: Double, b: Double) {
        // 近黑:三个通道都低到这个程度时,色相完全由压缩噪点决定,没有任何可信信息。
        // 给一个固定的中性灰,至少保证"同一张封面每次结果一样"。
        if r < 0.03, g < 0.03, b < 0.03 { return (0.72, 0.72, 0.72) }

        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let brightness = maxC
        let saturation = maxC <= 0 ? 0 : (maxC - minC) / maxC
        guard brightness < floor else { return (r, g, b) }

        let ratio = brightness / floor  // < 1
        return hsbToRGB(
            hue: hueOf(r: r, g: g, b: b, maxC: maxC, minC: minC),
            saturation: saturation * ratio,
            brightness: floor)
    }

    /// 在 brightenedAccent 的结果之上,再保一道**感知亮度**(Rec.709 luma)下限——
    /// 专供永远深色背景的表面(灵动岛:纯黑/深色渐变/封面模糊+压黑,三种风格全是暗的)。
    ///
    /// 为什么 brightenedAccent 不够:它保的是 HSB 的 brightness(= RGB 最大分量),
    /// 而人眼对三个通道的敏感度差一个数量级(绿 0.7152 vs 蓝 0.0722)——一个饱和纯蓝
    /// brightness 满格 1.0、luma 却只有 0.07,原样通过 0.62 的地板,贴在深色背景上
    /// 就是"看得见但区分度差"。冷色(蓝/紫/深红)封面全中这一条。
    ///
    /// 提法是朝白色线性混合:luma 随混合比例线性上升,可以解析地一步到位;混白天然
    /// 保色相族、按比例减饱和,跟 brightenedAccent"提亮多少就压淡多少"是同一个哲学。
    /// 桌面悬浮歌词**不要**用这个——壁纸可能是浅色,朝白提亮反而毁掉那边的对比度。
    ///
    /// luma 用 gamma 空间的 Rec.709 加权近似感知明度,对"设一个下限"这个用途足够,
    /// 不值得为它引入 sRGB 线性化。
    public static func accentForDarkBackdrop(
        r: Double, g: Double, b: Double, lumaFloor: Double = 0.62
    ) -> (r: Double, g: Double, b: Double) {
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        guard luma < lumaFloor, luma < 1 else { return (r, g, b) }
        // luma(c + t*(1-c)) = luma(c) + t*(1-luma(c)),反解出恰好到地板的 t。
        let t = min(1, max(0, (lumaFloor - luma) / (1 - luma)))
        return (r + t * (1 - r), g + t * (1 - g), b + t * (1 - b))
    }

    /// `NotchCardStyle.coverArt` 背景上那层黑色叠加的不透明度——`NotchLyricsView.
    /// backgroundLayer` 拿它铺 `Color.black.opacity(...)`,`accentForCoverArtBackground`
    /// (下面)拿它推算背景实际有多亮。两处必须用同一个数,所以提成命名常量:各写一遍 0.45 的话,一处改动没同步,contrast 的估算值
    /// 就会跟渲染出来的背景对不上,静默失效。
    public static let notchCoverArtOverlayOpacity: Double = 0.45

    /// 亮区压暗之后的 Rec.709 luma 上限:模糊封面的亮区(`NotchBackdropTone`)叠完黑色压暗不超过这个值,唱过的字(白)
    /// 对它的对比度 ≥ 4.5,没唱到的字(半透明)也跟深色风格下差不多看得清。
    public static let notchCoverArtBackdropLumaCap: Double = 0.30

    /// coverArt 背景该叠多深的黑色压暗:亮区 luma 为 `brightLuma` 时压到 `notchCoverArtBackdropLumaCap`,不低于
    /// `notchCoverArtOverlayOpacity`(暗、中等亮度的封面不变)。纯白封面是 0.70。见 05 章决策 84。
    public static func notchCoverArtOverlayOpacity(brightLuma: Double) -> Double {
        guard brightLuma > 0 else { return notchCoverArtOverlayOpacity }
        return max(notchCoverArtOverlayOpacity, 1 - notchCoverArtBackdropLumaCap / brightLuma)
    }

    /// coverArt 卡片风格下,给灵动岛文字保足够对比度。
    ///
    /// `accentForDarkBackdrop` 假设灵动岛背景永远接近纯黑(纯黑/深色渐变两种风格确实是),
    /// 但 coverArt 背景是「模糊封面 + `notchCoverArtOverlayOpacity` 黑叠加」——亮度**正比于
    /// 封面本身的亮度**,不是恒定的暗。亮封面(举例一张黄底专辑封面,均值
    /// #BBA45E、Rec.709 luma 0.645)已经在 accentForDarkBackdrop 的地板之上、不会被再提亮,
    /// 叠加 45% 黑之后背景仍有 luma 0.355(不暗),文字跟这个背景的 WCAG 对比度实测只有
    /// 2.78,连大号文字的门槛(3.0)都够不到,灵动岛字号(9~13.5pt)按 WCAG 还够不上"大号
    /// 文字"这一档,该按 4.5 的门槛要求。
    ///
    /// 跟 accentAgainstStroke 修桌面悬浮歌词描边对比度是同一个哲学:量**真实相邻色**的
    /// 对比度,不是赌一个"背景反正很暗"的假设——这里直接复用 accentAgainstStroke,把
    /// "描边色"换成按封面自身算出来的 coverArt 背景色估计值。只在 `.coverArt` 风格时调用,
    /// 纯黑/深色渐变两种风格背景是真的暗,原有的 accentForDarkBackdrop 地板已经够用,
    /// 不该为它们多算一次。
    ///
    /// - Parameters:
    ///   - r/g/b: `accentForDarkBackdrop` 处理过的候选文字色。
    ///   - rawR/rawG/rawB: 封面**原始**均值色(未经 brightenedAccent/accentForDarkBackdrop
    ///     提亮)——背景是拿这份原始色乘 `(1 - notchCoverArtOverlayOpacity)` 得出的,不能拿
    ///     已经被提亮过的文字色去算,那样估出来的背景会比实际渲染的亮得多。
    ///   - overlayOpacity: 背景实际叠的黑色压暗,按 `NotchBackdropTone.overlayOpacity` 传;raw 传的是亮区色时两者配套。
    public static func accentForCoverArtBackground(
        r: Double, g: Double, b: Double,
        rawR: Double, rawG: Double, rawB: Double,
        overlayOpacity: Double = notchCoverArtOverlayOpacity,
        minContrast: Double = 4.5
    ) -> (r: Double, g: Double, b: Double) {
        let dim = 1 - overlayOpacity
        return accentAgainstStroke(
            r: r, g: g, b: b,
            strokeR: rawR * dim, strokeG: rawG * dim, strokeB: rawB * dim,
            minContrast: minContrast)
    }

    // MARK: - 桌面悬浮歌词的封面取色(跟描边拉开对比)

    /// 把封面均值色调成"在描边包围下一定看得清"的文字色。桌面悬浮歌词专用,纯函数。
    ///
    /// ### 为什么不能沿用 brightenedAccent
    ///
    /// 那条规则保证"够亮",前提是背景永远深(灵动岛)。桌面悬浮歌词压在壁纸和任意窗口上,
    /// 背景可能是任何颜色 —— 近黑封面被兜底成 0.72 的浅灰,用户又开着不透明
    /// 白描边,于是浅灰字被白描边整个吃掉,压在浅色窗口上几乎看不见(实测:屏幕上最暗的
    /// 不透明像素 #ADABA6,相对亮度 0.671,而描边是纯白)。 别在这一侧套那条亮度地板:
    /// 不兜底时同一张近黑封面算出来是 #160B21,深字配白边非常清楚。
    ///
    /// ### 判据是"跟描边的对比度"
    ///
    /// 描边是紧贴字形外沿的那一圈,字**直接相邻**的永远是它,不是背景 —— 字幕类显示靠
    /// 描边在任意背景上都能读,正是这个道理。所以这一侧要保证的不是"够亮"而是"跟描边
    /// 够对比":只要这一条成立,背景是白墙纸还是黑墙纸都不影响可读性。
    ///
    /// 对比度用 WCAG 的定义(相对亮度做 sRGB 线性化后取 (L₁+0.05)/(L₂+0.05))。这里
    /// **要**做线性化,跟 accentForDarkBackdrop 里那句"设个下限用 gamma 空间近似就够"
    /// 不一样 —— 那边只要一个单调的阈值,这边要的是两色之间的真实可读性判据。
    /// 默认 3.0 取 WCAG 对**大号文字**的门槛,歌词字号(默认 31pt 粗体)远在其上。
    ///
    /// ### 怎么调
    ///
    /// 1. 近黑先换成**同亮度的中性灰**:三个通道都低到这个程度时色相完全来自压缩噪点
    ///    (brightenedAccent 那条注释里的老问题),但"它很暗"这个信息是真的,不该像那边
    ///    一样连亮度一起丢掉换成固定浅灰。
    /// 2. 已经够对比就原样返回 —— 绝大多数封面走这一条,不动用户看惯的颜色。
    /// 3. 不够就沿"离开描边亮度"的方向走到**刚好达标**为止:描边偏亮就压暗(RGB 整体
    ///    乘系数,保色相保饱和;压暗不像提亮那样刺眼),描边偏暗就朝白混合(同
    ///    accentForDarkBackdrop,天然降饱和)。两个方向都够不到时取更好的那个端点。
    ///
    /// 目标亮度是解析求出的,沿着方向找系数用二分 —— sRGB 的分段传递函数没有好看的
    /// 闭式反解,而这个函数每首歌只跑一次,24 次二分的开销可以忽略。
    ///
    /// - Parameter minContrast: 目标对比度,默认 3.0(WCAG 大号文字门槛)。
    public static func accentAgainstStroke(
        r: Double, g: Double, b: Double,
        strokeR: Double, strokeG: Double, strokeB: Double,
        minContrast: Double = 3.0
    ) -> (r: Double, g: Double, b: Double) {
        // ① 近黑去噪:保留亮度,只丢掉不可信的色相。
        var (r, g, b) = (r, g, b)
        if r < 0.03, g < 0.03, b < 0.03 {
            let mean = (r + g + b) / 3
            (r, g, b) = (mean, mean, mean)
        }

        let strokeLum = relativeLuminance(r: strokeR, g: strokeG, b: strokeB)
        let ownLum = relativeLuminance(r: r, g: g, b: b)

        // ② 够对比就别动。
        if contrastRatio(strokeLum, ownLum) >= minContrast { return (r, g, b) }

        // ③ 解析出两侧的目标相对亮度:比描边亮要到 upper,比描边暗要到 lower。
        //    (L+0.05)/(S+0.05) = minContrast → L = (S+0.05)*minContrast - 0.05
        let upper = (strokeLum + 0.05) * minContrast - 0.05
        let lower = (strokeLum + 0.05) / minContrast - 0.05

        // 优先往"自己本来就在的那一侧"走,动得最少;那一侧够不到(比如描边是纯白,
        // 再亮也不可能比它亮 3 倍)才换另一侧。两侧都够不到时取端点里更好的那个。
        let canGoUp = upper <= 1.0
        let canGoDown = lower >= 0.0
        let preferUp = ownLum >= strokeLum
        if preferUp, canGoUp {
            return blendToLuminance(r: r, g: g, b: b, target: upper, towardWhite: true)
        }
        if !preferUp, canGoDown {
            return blendToLuminance(r: r, g: g, b: b, target: lower, towardWhite: false)
        }

        // 优先方向差一点点够不到边界(灵动岛「封面偏白、歌词却是全黑」很突兀):贴着边界(纯白/纯黑)已经接近达标时,宁可就地
        // 收下这个"差一点点"的结果,也不要为了凑够数值目标翻到对面走极端。翻方向在几何上总能精确命中 minContrast,数值上永远
        // "更好",但对一张偏白的封面,翻过去意味着把文字砸成近乎纯黑。
        //
        // 容忍度取 80%,不取 95%:大面积白底配一角深色人像的真实封面,coverArt 背景估出来 luma≈0.207,贴纯白只能到对比度 4.08,
        // 是 minContrast=4.5 的 90.7%,95% 会把它卡在外面、照样翻成近黑(selftest 钉着这组真实数字和一组假设场景)。
        //
        // 判据双重限定,不能只看"离目标够不够近":① 贴边界的实际对比度必须先过 WCAG 大号文字基线 3.0(所有调用方字号都够格用这条
        // 基线),这保证 minContrast 本来就是默认值 3.0 的调用方(比如下面的全区间扫描)永远不会走进这条分支:canGoUp 为 false 在
        // minContrast==3.0 时数学上等价于贴边界对比度 <3.0,必然过不了这道闸,这条关系不随下面这个比例常数变化。② 贴边界还要接近
        // minContrast 本身(取 80%):只有 minContrast 明显高于基线(比如 coverArt 那条路的 4.5)、且贴边界的结果离那个更高目标也
        // 没差太远时才生效;selftest 的 mid-gray 反例(minContrast=7.0,贴边界只够到目标的 57%)离得足够远,仍然老实翻方向或取更好
        // 端点。80% 卡在两者中间,两头都留了余量。
        let closeEnoughFloor = 3.0
        let closeEnoughRatio = 0.80
        if preferUp, !canGoUp {
            let clamped = contrastRatio(strokeLum, 1)
            if clamped >= closeEnoughFloor, clamped >= minContrast * closeEnoughRatio {
                return blendToLuminance(r: r, g: g, b: b, target: 1.0, towardWhite: true)
            }
        }
        if !preferUp, !canGoDown {
            let clamped = contrastRatio(strokeLum, 0)
            if clamped >= closeEnoughFloor, clamped >= minContrast * closeEnoughRatio {
                return blendToLuminance(r: r, g: g, b: b, target: 0.0, towardWhite: false)
            }
        }

        if canGoUp {
            return blendToLuminance(r: r, g: g, b: b, target: upper, towardWhite: true)
        }
        if canGoDown {
            return blendToLuminance(r: r, g: g, b: b, target: lower, towardWhite: false)
        }
        // 两侧都够不到 —— 取黑/白里对比更好的那个端点,别返回一个"差一点点"的中间值。
        //
        // 默认的 minContrast = 3.0 走不到这里:两侧都够不到要同时满足
        // strokeLum < 0.05(mc−1) 和 strokeLum > 1.05/mc − 0.05,有解的条件是
        // mc > √21 ≈ 4.58。这条分支是给传更严目标的调用方留的,不是死代码,
        // selftest 里用 7.0 显式覆盖它。
        return contrastRatio(strokeLum, 0) >= contrastRatio(strokeLum, 1)
            ? (0, 0, 0) : (1, 1, 1)
    }

    /// WCAG 相对亮度:先把 sRGB 分量线性化,再按 Rec.709 加权。
    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            let c = min(1, max(0, c))
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG 对比度,恒 ≥ 1。参数顺序无关。
    public static func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let hi = max(l1, l2), lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// 沿"朝白"或"朝黑"的方向混合，直到相对亮度达到 target。二分求混合比例。
    ///
    /// 朝白 = 线性插值到 (1,1,1)(提亮同时天然降饱和);朝黑 = RGB 整体乘系数
    /// (等价于线性插值到 (0,0,0),保色相保饱和)。两者沿方向都是单调的,二分成立。
    private static func blendToLuminance(
        r: Double, g: Double, b: Double, target: Double, towardWhite: Bool
    ) -> (r: Double, g: Double, b: Double) {
        func at(_ t: Double) -> (Double, Double, Double) {
            towardWhite
                ? (r + t * (1 - r), g + t * (1 - g), b + t * (1 - b))
                : (r * (1 - t), g * (1 - t), b * (1 - t))
        }
        var lo = 0.0, hi = 1.0
        for _ in 0 ..< 24 {
            let mid = (lo + hi) / 2
            let c = at(mid)
            let lum = relativeLuminance(r: c.0, g: c.1, b: c.2)
            // 朝白亮度递增、朝黑亮度递减 —— 两种方向下"还没到 target"的判据正好相反。
            if towardWhite ? (lum < target) : (lum > target) { lo = mid } else { hi = mid }
        }
        let c = at(hi)
        return (c.0, c.1, c.2)
    }

    /// 色相(0~1)。maxC==minC(灰)时色相无意义,返回 0。
    private static func hueOf(
        r: Double, g: Double, b: Double, maxC: Double, minC: Double
    ) -> Double {
        let delta = maxC - minC
        guard delta > 0 else { return 0 }
        let h: Double
        switch maxC {
        case r: h = (g - b) / delta + (g < b ? 6 : 0)
        case g: h = (b - r) / delta + 2
        default: h = (r - g) / delta + 4
        }
        return h / 6
    }

    private static func hsbToRGB(
        hue: Double, saturation: Double, brightness: Double
    ) -> (r: Double, g: Double, b: Double) {
        guard saturation > 0 else { return (brightness, brightness, brightness) }
        let sector = (hue - hue.rounded(.down)) * 6
        let i = Int(sector)
        let f = sector - Double(i)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        switch i % 6 {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }
}
