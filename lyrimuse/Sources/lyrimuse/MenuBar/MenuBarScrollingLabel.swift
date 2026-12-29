import AppKit
import LyrimuseCore
import QuartzCore
import SwiftUI

// 菜单栏里那一行滚动歌词的**渲染层**——一句歌词排版成一张长图,交给
// Core Animation 在渲染层平移。主线程每句只干一次活,之后一帧都不碰。
//
// ---- 为什么非得走这条路 ----
//
// 画图从来不是瓶颈(离线基准:逐帧重排 0.057ms/帧,整句排版一次后每帧只 CGImage.cropping 是 0.002ms),
// 决定顺不顺的是**驱动方式**:每一帧都走"模型侧换图 → label 重渲染 → 系统状态栏更新"的话,帧与帧之间
// 的间隔完全取决于主线程什么时候轮得到它,主线程上还跑着逐字高亮重绘、2 秒一次的播放轮询,一旦被挤,
// 滚动就跟着一顿一顿。灵动岛歌名滚得顺,是因为 offset 交给 Core Animation 在渲染层插值,主线程零参与。
//
// SwiftUI 的 MenuBarExtra **注定**只能走逐帧换图那条路:它把 label **快照成一张 NSImage** 塞进
// button.image(title 为空、image 是 16x13 的模板图),视图侧根本没有活的图层可以挂动画(`.task` 挂在
// label 上也从来不触发)。所以自建 NSStatusItem,拿到一个真的 NSView 和它的 CALayer,让滚动变成一条
// CAKeyframeAnimation。装好之后主线程不再参与任何一帧。见 06 章决策 1。
//
// ---- 图层结构 ----
//
//   self.layer
//     ├ clipLayer   (masksToBounds,尺寸/位置 = NSStatusBarButton 画 image 的那一块)
//     │    └ mirrorLayer  (从右往左的句子左右翻转整格,其余时候恒等)
//     │         └ contentLayer  (滚动动画动的是它的 position.x)
//     │              ├ baseClipLayer  (masksToBounds,只露出**未唱**区 [边界, 句尾])
//     │              │    └ textLayer      (MenuBarDrawnLayer,现画整句,基础色)
//     │              └ fillClipLayer  (masksToBounds,只露出**已唱**区 [0, 边界])
//     │                   └ fillTextLayer (同一句的强调色版)
//     └ iconHostLayer (歌词旁那枚带播放进度的图标;关掉时整层 isHidden)
//          ├ iconBaseClipLayer (masksToBounds,只露出**还没放到**的那截 [边界, 顶])
//          │    └ iconBaseLayer (图标模板图,基础色)
//          └ iconFillClipLayer (masksToBounds,只露出**已经放过**的那截 [底, 边界])
//               └ iconFillLayer (同一枚图标的强调色版)
//     liveIconBase / liveIconFill (子视图,`MenuBarLiveIconView`;律动那一态才出场,这时 iconHostLayer 藏着)
//          各戴一张蒙版(liveIconBaseMask / liveIconFillMask),几何和进度动画跟上面那对裁剪层同一套
//     └ secondaryClipLayer (masksToBounds,副行那一格,双排;单行时 isHidden;装不下时 mask 尾部渐隐)
//          └ secondaryTextLayer (副行,**不滚**;opacity 按档位压淡)
//
// 开了彩虹(`AppSettings.menuBarLyricsRainbow`,反白时不算)时 textLayer / fillTextLayer / secondaryTextLayer 各从裁剪层里
// 摘下来,当一个宿主层的蒙版,宿主下面挂一条横向循环平移的彩虹渐变(`RainbowGradientDriver`);字用白色画、透明度表示
// 深浅。进度图标、间奏三点不跟彩虹,照旧用文字色 / 已唱色。
//
// 图标那一支**挂在 self.layer 上、不挂在 clipLayer/contentLayer 里** —— 它不跟着歌词滚,
// 也不该被歌词那一格的裁剪窗切掉;它跟歌词是并排的两块,只在 layout() 里一起排位。
//
// 用多层而不是"直接给 self.layer 设 contents":文字要能滚出可视区并被裁掉,而可视区
// 的位置得跟按钮里 image 的绘制位置对齐(见 layout())。分层之后,layout 只碰
// clipLayer、滚动只碰 contentLayer、染色只碰两个裁剪层,互不干扰 —— 尤其是
// **换颜色时不能打断正在跑的滚动/染色**(见 rebuildImage:只换 contents 和 bounds,
// 绝不碰 position/动画)。
//
// 逐字染色:基础色/强调色两张同字形长图做**互补裁剪**——已唱区只显示强调色那张、未唱区只显示基础色
// 那张,像经典 KTV 字幕那样在边界处硬切。不能做成"强调色叠在基础色上面":两张图的字形抗锯齿覆盖率
// 相同,叠着画时边缘半透明像素会让底下的基础色透出来,深色菜单栏上蓝字四周就镶一圈白晕。互补裁剪让
// 每个区域的字形只与背景合成一次,哪里都没有叠色。
// 整行的填色进程编成三条**同步**的 CAKeyframeAnimation(fillClip 的宽 + baseClip 的
// position.x/bounds,共享 beginTime/keyTimes,按逐字时间轴生成,见
// MenuBarMarquee.karaokeFillKeyframes),装好后主线程一帧都不碰,跟滚动同一哲学。
// 两个裁剪层都挂在 contentLayer 里,滚动时天然跟文字焊在一起。
//
// 从右往左的句子(`LyricTextDirection`):两张长图各自左右镜像着画,mirrorLayer 再把整格翻回来。
// 字形翻两次是正的,句首落在格子右端,填色、滚动、对齐的算式一行不改就都变成从右往左。
@MainActor
final class MenuBarScrollingLabel: NSView {
    private static let scrollAnimationKey = "lyrimuse.marquee"
    private static let fillAnimationKey = "lyrimuse.karaoke-fill"
    private static let basePositionAnimationKey = "lyrimuse.karaoke-base-pos"
    private static let baseBoundsAnimationKey = "lyrimuse.karaoke-base-bounds"
    private static let iconFillAnimationKey = "lyrimuse.progress-fill"
    private static let iconBasePositionAnimationKey = "lyrimuse.progress-base-pos"
    private static let iconBaseBoundsAnimationKey = "lyrimuse.progress-base-bounds"
    private static let gapDotsBreatheAnimationKey = "lyrimuse.gapdots-breathe"
    private static let gapDotsOpacityAnimationKey = "lyrimuse.gapdots-opacity"
    /// 一个呼吸周期 / 一段点亮爬升各采几个关键帧。曲线是平滑的三角函数与线性段,
    /// 采密了只是白占内存;48 帧摊在 7s 上约 7Hz,肉眼已经看不出折线。
    private static let gapDotsSampleCount = 48

    private let clipLayer = CALayer()
    private let mirrorLayer = CALayer()
    private let contentLayer = CALayer()
    /// 当前这句从右往左排(见头注「从右往左的句子」)。
    private var rightToLeft = false
    private let baseClipLayer = CALayer()
    private let textLayer = MenuBarDrawnLayer()
    private let fillClipLayer = CALayer()
    private let fillTextLayer = MenuBarDrawnLayer()
    private let iconHostLayer = CALayer()
    private let iconBaseClipLayer = CALayer()
    private let iconBaseLayer = MenuBarDrawnLayer()
    private let iconFillClipLayer = CALayer()
    private let iconFillLayer = MenuBarDrawnLayer()
    /// 律动那一态(`IconBadge.animates`)的两份活体图标:未唱色、已唱色各一份,都不压淡(同静态那两张位图)。
    /// 两份必须同一轮搭台、同一轮退场,动画起点才相同,拼缝处的字形对得上。
    private let liveIconBase = MenuBarLiveIconView()
    private let liveIconFill = MenuBarLiveIconView()
    private let liveIconBaseMask = CALayer()
    private let liveIconFillMask = CALayer()
    private var liveIconActive = false
    private let secondaryClipLayer = CALayer()
    private let secondaryTextLayer = MenuBarDrawnLayer()
    /// 彩虹:三个宿主(蒙版 = 对应那层字)各挂一条渐变,见头注。
    private let baseRainbowHost = CALayer()
    private let fillRainbowHost = CALayer()
    private let secondaryRainbowHost = CALayer()
    private let baseRainbow = CAGradientLayer()
    private let fillRainbow = CAGradientLayer()
    private let secondaryRainbow = CAGradientLayer()
    private let rainbowDriver = RainbowGradientDriver()
    private let secondaryRainbowDriver = RainbowGradientDriver()
    /// 前奏/间奏那三颗呼吸圆点。**挂在 `contentLayer` 里**,跟(这一档里是空白的)文字长图
    /// 同一个坐标系 —— 静止落位、对齐方式、槽宽让位这些都由既有的文字那条路算好了,圆点
    /// 只要贴着那张空白位图画就天然落在对的地方,不用再写一套摆位。
    private let gapDotsHostLayer = CALayer()
    private var gapDotLayers: [CALayer] = []
    /// 副行装不下时右端渐隐用的遮罩(只在装不下时挂到 secondaryClipLayer.mask 上,见 placeSecondaryText)。
    private let secondaryFadeMask = CAGradientLayer()
    /// 主行装不下时两头淡出用的遮罩,只在装不下时挂到 `mirrorLayer.mask` 上(跟着从右往左的句子一起翻)。
    /// 四个色标:两端各 `MenuBarLyricRows.tailFadeWidth` 宽,淡多少由两头那两个色标的不透明度定,跟着滚动走
    /// (`setEdgeFade` / `animateEdgeFade`),凡是动 `contentLayer.position.x` 的地方都要一起调。
    private let edgeFadeMask = CAGradientLayer()
    private static let edgeFadeAnimationKey = "lyrimuse.marquee.edgeFade"

    /// 歌词旁边那枚带播放进度的图标要不要画、画哪一款、摆哪边(nil = 关着)。
    ///
    /// 存的是**款式枚举**而不是画好的 NSImage:NSImage 没有值语义的相等性,放进 `Plan` 会让
    /// "同参数重复调用是空操作"这条失效(每次都判定成变了 → 每次重排位图 + 重启动画)。
    /// 真正的图从 `MenuBarProgressIcon`(内部走 `MenuBarIconStyle.cachedImage`)现取。
    /// 封面原图按实例比:同一首歌的封面是同一个实例,换图才是新的。
    struct IconBadge: Equatable {
        let style: MenuBarIconStyle
        /// 只会是 `.leading` / `.trailing` —— `.off` 由调用方转成 `icon: nil`。
        let position: MenuBarLyricsIconPosition
        /// 「封面当图标」开着没有:定占位尺寸,跟这一刻有没有封面无关(见 `MenuBarIconArtwork` 头注)。
        var showsArtwork = false
        /// 这一刻画的封面原图;nil = 画款式图标。
        var artwork: NSImage?
        /// 画的是「App 图标」那一款时,此刻的那张图(读好、进出节日会换实例);画封面或单色款时 nil。
        var appIcon: NSImage?
        /// 「图标大小」。
        var size: MenuBarIconSize = .standard
        /// 律动(`MenuBarSlotPolicy.lyricsIconAnimates`):两份 `MenuBarLiveIconView` 叠着演,进度照样裁在上面。
        var animates = false

        static func == (a: IconBadge, b: IconBadge) -> Bool {
            a.style == b.style && a.position == b.position && a.showsArtwork == b.showsArtwork
                && a.artwork === b.artwork && a.size == b.size && a.animates == b.animates && a.appIcon === b.appIcon
        }

        /// 按此刻的设置和封面拼一枚;`position == .off` 时 nil。菜单栏本体和设置页预览都调这一份。
        @MainActor static func current(position: MenuBarLyricsIconPosition) -> IconBadge? {
            guard position != .off else { return nil }
            let settings = AppSettings.shared
            let artwork = MenuBarIconArtwork.currentSource()
            let appIcon = artwork == nil && settings.menuBarIconStyle == .appIcon
                ? MenuBarAppIcon.shared.image(size: settings.menuBarIconSize) : nil
            return IconBadge(style: settings.menuBarIconStyle, position: position,
                             showsArtwork: settings.menuBarIconShowsArtwork,
                             artwork: artwork, appIcon: appIcon, size: settings.menuBarIconSize,
                             animates: MenuBarSlotPolicy.lyricsIconAnimates(
                                 iconAnimates: settings.menuBarIconAnimates,
                                 playing: PlaybackCoordinator.shared.isPlayingNow,
                                 drawsPicture: artwork != nil || !settings.menuBarIconStyle.hasAnimation))
        }
    }

    /// 一句歌词的滚动参数。只有它变了才重排版 + 重启动画;换颜色不动它。
    private struct Plan: Equatable {
        var text: String
        var windowWidth: CGFloat
        /// 静止(装得下)时短句在格子里靠哪边。由 present() 现读 AppSettings、过 `restingAlignment` 填进来 ——
        /// 不让调用方传:两个调用点(MenuBarStatusItem.showFixedWidth、设置页预览的
        /// Representable)都只关心"画哪句话多宽",对齐是纯样式,从这里读一次比在两处各传
        /// 一遍少一个漂的机会。
        var alignment: LyricsRestingAlignment
        /// 字重。跟 alignment 一样由 present() 现读 AppSettings。它同时改变**位图内容**
        /// 和**文字宽度**(滚动距离),所以下面 bitmapsUnchanged / scrollUnchanged 两道判定都要看它,
        /// 否则用户在设置里换了粗细,菜单栏要等到下一次换句才变。
        var fontWeight: OverlayFontWeight
        /// 字号,0 = 跟随系统。同 fontWeight:位图、行高、滚动距离都随它变。
        var fontSize: CGFloat
        /// 字体族,空串 = 跟随系统菜单栏。同 fontWeight:位图、宽度都随它变。
        var fontFamily: String
        /// nil = 这一句装得下,静止显示。格子宽度照样是 windowWidth(固定宽度,见
        /// MenuBarMarqueeRenderer.presentation)。
        var pacing: MenuBarMarquee.ScrollPacing?
        /// 逐字染色的填色边界路径(nil = 这句没有逐字数据 / 开关关着,不染)。
        /// 路径是词时间轴的纯翻译,不含播放位置 —— 时钟另走 updateKaraokeClock。
        var fillPath: [MenuBarMarquee.KaraokeFillPoint]?
        /// 跟唱滚动的阅读位置路径(nil = 这句没有逐字数据,滚动走时间配速)。
        /// 跟 fillPath 一样是词时间轴的纯翻译、不含播放位置,时钟同走 updateKaraokeClock。
        /// 跟 fillPath 是两条路径:fillPath 在词间空隙是平的,这条把空隙吸收进运动里
        /// (见 MenuBarMarquee.followReadingPath);而且这条**不看**卡拉OK开关 —— 不染色也要
        /// 跟着唱到的位置滚。偏移路径不在这里存:它还依赖格子宽和长图宽,装动画时现算。
        var followPath: [MenuBarMarquee.KaraokeFillPoint]?
        /// 没有逐字时间轴、要滚的句子按播放时钟配速(`MenuBarMarquee.pacedScrollPath`,起点见 `pacedStart`):
        /// 暂停就停、倍速跟着变、走完停在句尾不循环。false = 按墙钟循环滚(设置页预览、「♪ 歌名」兜底这类
        /// 没有显示时长的文字)。
        var clockPaced: Bool
        /// 这一句在展示面里的下标(nil = 调用方给不出)。只给按播放时钟配速的起点认句用(`pacedStart`)。
        var lineIndex: Int?
        /// 歌词旁那枚带播放进度的图标(nil = 关着)。跟 fillPath 一样只描述"画什么",
        /// 进度到哪儿了是另一条时钟通道(updateProgressClock)。
        var icon: IconBadge?
        /// 副行(双排):主行下面那一行的文字;nil = 这一句没有可显示的副行(位置照留)。
        var secondaryText: String?
        /// 副行四选一。`.off` = 单行排法;其余 = 双排,主行换成 10pt、副行 9pt
        /// (见 MenuBarLyricRows)。它同时决定副行图层的透明度(译文 / 罗马音 / 下一句各一档)。
        var secondaryKind: LyricSecondaryLine
        /// 副行排在主行上面(副行是整行读音、「注音位置」选上方,`LyricSecondaryLine.readingSitsAboveMain`)。
        /// 只换两行上下,位图、宽度、字号都不变。
        var secondaryOnTop = false
        /// 主行接着译文排成一行时,译文那段(含分隔符)从第几个 UTF-16 单元起,那段画淡(`MenuBarLyricText`);nil = 没有。
        var inlineTranslationStart: Int?
        /// 这一档是前奏/间奏三点时,那段间奏的起止(歌词时间轴毫秒)。点亮进度按它算。
        /// nil = 这一档不是三点,或者拿不到窗口(那时三颗点只呼吸、不推进点亮)。
        var gapWindow: GapWindow?
        /// 播放暂停着、这句是歌词:不按时钟走时不装墙钟循环,停在对齐位置(见 06 章决策 108)。按时钟走的滚动跟时钟一起停,不看它。
        var holdsStill = false
    }

    /// 一段间奏的起止。跟 Core 的 `LyricsGapWindow` 同形但**不复用**:那个住在歌词引擎里,
    /// 这里只是把两个数捎给图层,不想为此让菜单栏渲染层依赖引擎的类型。
    struct GapWindow: Equatable {
        let startMs: Int
        let endMs: Int
    }

    private var plan: Plan?
    private var prepared: MenuBarMarqueeRenderer.PreparedLine?
    /// 副行排好的长图(双排且这一句有副行文字时才有)。
    private var preparedSecondary: MenuBarMarqueeRenderer.PreparedLine?
    private var highlighted = false

    /// 逐字染色的播放时钟快照:外面(MenuBarStatusItem)对表时存底,内部要重装填色动画
    /// (换句/换色重建)时按墙钟外推,不用等下一次对表。
    private struct KaraokeClock {
        let baseMs: Int
        let rate: Double
        let playing: Bool
        let capturedAt: Date

        func positionMs(at date: Date = Date()) -> Int {
            guard playing, rate > 0 else { return baseMs }
            return baseMs + Int(date.timeIntervalSince(capturedAt) * 1000 * rate)
        }
    }

    private var karaokeClock: KaraokeClock?

    /// 按播放时钟配速的那一句从哪个时刻起算(歌词时间轴毫秒)。按文字 + `Plan.lineIndex` 认句:同一句只换槽宽、
    /// 悬停接管后放回来都接着走,不从句首重滚;换了一句(含文字相同的下一句)、或 `clear()` 才重记。
    private var pacedStart: MenuBarMarquee.PacedScrollStart?

    /// 整首歌的播放时钟快照(进度图标用)。跟上面那份 `KaraokeClock` 长得像但**不是**
    /// 同一份,刻意不合并:
    ///   * 这一份多一个 `durationMs`(逐字染色不需要曲长,它的终点是这一行唱完);
    ///   * 喂进来的位置**不含歌词时间轴偏移**(那份含)—— 见
    /// `MenuBarMarquee.progressFillLength` 上面那段 和调用点
    ///     `MenuBarStatusItem.syncProgressClock`。
    /// 合并成一个类型只会让"这个位置到底加没加偏移"变成一个要靠记忆回答的问题。
    private struct ProgressClock {
        let baseMs: Int
        let durationMs: Int
        let rate: Double
        let playing: Bool
        let capturedAt: Date

        func positionMs(at date: Date = Date()) -> Int {
            guard playing, rate > 0 else { return baseMs }
            return baseMs + Int(date.timeIntervalSince(capturedAt) * 1000 * rate)
        }
    }

    private var progressClock: ProgressClock?

    /// 进度图标染好色的两张位图(基础色 / 强调色)。nil = 这一刻不画图标。
    private var preparedIcon: (base: MenuBarProgressIcon.Prepared,
                               fill: MenuBarProgressIcon.Prepared)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipLayer.masksToBounds = true
        // 视图自身的 layer 也裁(硬保证):存在一种启动时序,文字会越过状态栏槽位压到左右邻居的图标上
        // (几何模型里 clip 是对的,屏上却溢出;竞态没钉死)。这一层兜底让任何内容**物理上**画不出 label
        // 自己的 frame —— frame 由 autoresizing 跟着按钮走,最坏情况是文字被裁短,绝不再盖到别人头上。
        layer?.masksToBounds = true
        // anchorPoint 归零之后 position 就等于左下角,layout/动画里算坐标不用再折算半个尺寸。
        // baseClipLayer 靠"position.x = bounds.origin.x = 边界"这组关系露出 [边界, 句尾]
        // 而让里面的 textLayer 在 contentLayer 坐标系里纹丝不动(见 applyKaraokeFill)。
        clipLayer.anchorPoint = .zero
        mirrorLayer.anchorPoint = .zero
        contentLayer.anchorPoint = .zero
        baseClipLayer.anchorPoint = .zero
        textLayer.anchorPoint = .zero
        fillClipLayer.anchorPoint = .zero
        fillTextLayer.anchorPoint = .zero
        baseClipLayer.masksToBounds = true
        fillClipLayer.masksToBounds = true
        baseClipLayer.addSublayer(textLayer)
        contentLayer.addSublayer(baseClipLayer)
        fillClipLayer.addSublayer(fillTextLayer)
        contentLayer.addSublayer(fillClipLayer)
        // 三颗圆点跟文字长图同住 contentLayer(理由见 gapDotsHostLayer 声明处)。每颗的
        // anchorPoint 是**中心**而不是零 —— 呼吸是绕自己中心缩放,归零的话会朝右上角鼓出去。
        gapDotsHostLayer.anchorPoint = .zero
        gapDotsHostLayer.isHidden = true
        for _ in 0 ..< GapDotsCurve.dotCount {
            let dot = CALayer()
            dot.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            gapDotsHostLayer.addSublayer(dot)
            gapDotLayers.append(dot)
        }
        contentLayer.addSublayer(gapDotsHostLayer)
        mirrorLayer.addSublayer(contentLayer)
        clipLayer.addSublayer(mirrorLayer)
        layer?.addSublayer(clipLayer)
        // 进度图标那一支。几何关系跟上面那对裁剪层**逐条对称**,只是把横向换成纵向:
        // fillClip 露出 [底, 边界]、baseClip 露出 [边界, 顶](下→上,像水位涨上来)。
        for l in [iconHostLayer, iconBaseClipLayer, iconBaseLayer, iconFillClipLayer, iconFillLayer] {
            l.anchorPoint = .zero
        }
        iconBaseClipLayer.masksToBounds = true
        iconFillClipLayer.masksToBounds = true
        iconHostLayer.isHidden = true
        iconBaseClipLayer.addSublayer(iconBaseLayer)
        iconHostLayer.addSublayer(iconBaseClipLayer)
        iconFillClipLayer.addSublayer(iconFillLayer)
        iconHostLayer.addSublayer(iconFillClipLayer)
        layer?.addSublayer(iconHostLayer)
        for (view, mask) in [(liveIconBase, liveIconBaseMask), (liveIconFill, liveIconFillMask)] {
            // 声波款的系统符号动效不吃这张蒙版,改走图层逐帧(见 `MenuBarLiveIconView.waveformInLayer`)。
            view.waveformInLayer = true
            mask.anchorPoint = .zero
            mask.backgroundColor = NSColor.black.cgColor
            view.layer?.mask = mask
            addSubview(view)
        }
        // 副行那一支(双排)。跟主行的 clipLayer 是上下叠的两格,**不进 contentLayer**:
        // 主行滚、副行不滚,挂进去就跟着一起平移了。默认隐藏,双排时 layout() 露出来。
        for l in [secondaryClipLayer, secondaryTextLayer, secondaryFadeMask] { l.anchorPoint = .zero }
        secondaryClipLayer.masksToBounds = true
        secondaryClipLayer.isHidden = true
        secondaryClipLayer.addSublayer(secondaryTextLayer)
        layer?.addSublayer(secondaryClipLayer)
        for (host, gradient) in [(baseRainbowHost, baseRainbow), (fillRainbowHost, fillRainbow),
                                 (secondaryRainbowHost, secondaryRainbow)] {
            for l in [host, gradient] as [CALayer] {
                l.anchorPoint = .zero
                l.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
            }
            host.addSublayer(gradient)
        }
        // 渐隐遮罩:从左到右 不透明 → 不透明 → 透明,中间那个 location 在 placeSecondaryText 里按格宽算。
        secondaryFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        secondaryFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        secondaryFadeMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        edgeFadeMask.anchorPoint = .zero
        edgeFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 不使用") }

    // 这一层只负责画。点击必须落到底下的 NSStatusBarButton 上去弹菜单,否则点了没反应。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // 状态栏项的宽度会随 button.image 的尺寸变(用户拖宽度滑杆、或者在"图标/文字/滚动"
    // 三种模式之间切换),这一层靠 autoresizing 跟着变;尺寸一变就得重新摆 clipLayer,
    // 否则可视窗口还停在旧的居中位置上。
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    // MARK: - 对外

    /// 静止的短句在格子里靠哪边:两种宽度模式都按「对齐方式」。自适应的格子从整首的起步宽度起、同一首里不回缩
    /// (06 章决策 34),短句在格里同样有空位。按钮自己画字那条路不认对齐,格子比文字宽的句子都改走图层
    /// (`MenuBarSlotPolicy.adaptiveDrawsWithLayers`),格子正好等于文字宽时三种对齐是同一个位置。见 06 章决策 71。
    static func restingAlignment(setting: LyricsRestingAlignment) -> LyricsRestingAlignment {
        setting
    }

    /// 不按设置、固定靠这一边。「菜单栏正中」那份标签用(`MenuBarCenterLyrics`):窗口宽跟着内容走、以屏幕中线居中,
    /// 双排里窄的那一行也得居中;宽度模式与「对齐方式」两项管的是状态栏那一格。
    var alignmentOverride: LyricsRestingAlignment?

    /// 暂停时按时钟滚的长句回到句首:暂停 `MarqueeMath.pausedRestDelay` 秒后从滚到的地方缓回开头,恢复播放按位置接着走。
    /// 只给设置页预览(`Representable`)开;状态栏那一格和菜单栏正中暂停时停在滚到的地方(06 章决策 108、123)。
    var restsAtStartWhenPaused = false
    /// 已经缓回句首的那一句(`Plan.text`):同一句暂停期间再对表不重装,不然每次重算都从半截再缓一遍。
    private var pausedRestText: String?

    /// 显示(或更新)一句要滚动的歌词。同一句用同样的参数重复调用是空操作 ——
    /// 否则每次 recompute 都会把滚动打回开头,用户永远看不到后半句。
    /// - Parameter secondaryText / secondaryKind: 副行(双排),见 Plan 里两个字段的注释。
    ///   默认 nil / .off = 单行。
    /// - Parameter clockPaced / lineIndex / inlineTranslationStart: 见 Plan 同名字段。
    /// - Returns: 参数跟正显示着的一样、什么都没动时为 false。
    @discardableResult
    func present(text: String, windowWidth: CGFloat, pacing: MenuBarMarquee.ScrollPacing?,
                 fillPath: [MenuBarMarquee.KaraokeFillPoint]? = nil,
                 followPath: [MenuBarMarquee.KaraokeFillPoint]? = nil,
                 clockPaced: Bool = false,
                 lineIndex: Int? = nil,
                 icon: IconBadge? = nil,
                 secondaryText: String? = nil,
                 secondaryKind: LyricSecondaryLine = .off,
                 inlineTranslationStart: Int? = nil,
                 gapWindow: GapWindow? = nil,
                 holdsStill: Bool = false) -> Bool {
        let next = Plan(text: text, windowWidth: windowWidth,
                        alignment: alignmentOverride
                            ?? Self.restingAlignment(setting: AppSettings.shared.menuBarLyricsAlignment),
                        fontWeight: AppSettings.shared.menuBarLyricsFontWeight,
                        fontSize: AppSettings.shared.menuBarLyricsFontSize,
                        fontFamily: AppSettings.shared.menuBarLyricsFontFamily,
                        pacing: pacing, fillPath: fillPath, followPath: followPath,
                        clockPaced: clockPaced, lineIndex: lineIndex, icon: icon,
                        secondaryText: secondaryText, secondaryKind: secondaryKind,
                        secondaryOnTop: secondaryKind.readingSitsAboveMain(
                            AppSettings.shared.perWordReadingPosition),
                        inlineTranslationStart: inlineTranslationStart,
                        gapWindow: gapWindow, holdsStill: holdsStill)
        guard next != plan else {
            let wasHidden = isHidden
            isHidden = false
            return wasHidden
        }
        // 起点按存底时钟记;还没对过表就等 updateKaraokeClock 第一次喂进来时补记。
        if clockPaced, pacedStart?.belongs(toText: text, line: lineIndex) != true {
            pacedStart = karaokeClock.map { .init(text: text, line: lineIndex, ms: $0.positionMs()) }
        }
        // 只有**位图内容会变**时才重排(PreparedLine.color 注释说的那类幂等):位图内容只由 text+解析色+
        // 要不要染色决定,几何推迟落地这类"同一句只换槽宽/配速"的调用(interim → 重建落地)不该把逐像素
        // 相同的长图白排一遍。颜色在本路径不变(highlighted/appearance 变化各有自己的入口,那两处照旧重画)。
        // fillPath 的**有无**参与判定(强调色那张图要不要排),路径数值本身不影响位图。
        // 图标也进这道判定:换款式(用户在设置里一款款点着挑)、开关这一项、换边,
        // 三件事都要重出位图。不带它的话换款式在菜单栏上要等下一次换句才生效。
        let bitmapsUnchanged = prepared != nil && plan?.text == next.text
            && (plan?.fillPath != nil) == (next.fillPath != nil)
            && plan?.icon == next.icon
            && plan?.fontWeight == next.fontWeight
            && plan?.fontSize == next.fontSize
            && plan?.fontFamily == next.fontFamily
            // 副行文字 / 档位变了要重出位图(副行那张,以及单双排切换时主行那张 —— 字号变了)。
            // 两行上下对调(`secondaryOnTop`)**不进**这道判定,也不算滚动参数:两张位图一个像素都没变、
            // 滚动距离也没变,只是落位换了 —— 下面那句 `needsLayout = true` 会把两格重摆一遍。
            && plan?.secondaryText == next.secondaryText
            && plan?.secondaryKind == next.secondaryKind
            && plan?.inlineTranslationStart == next.inlineTranslationStart
        // 滚动动画只在**滚动参数**(文字/槽宽/配速)真的变了时才重启。fillPath 从 nil 变成
        // 非 nil **不算**(逐字数据在这一句中途才补上时就是这样;提前量里亮出的那句一出场就带着
        // 填色路径,见 MenuBarStatusItem.karaokeFillPath)。算进来的话会把正在滚的这一句打回开头、
        // 重走一遍首停,长句更滚不完。
        // followPath 跟 fillPath 不同,它**算**滚动参数:跟唱滚动的关键帧就是
        // 从它算出来的,开唱那一刻它从 nil 变非 nil 必须把跟唱动画装上。这不会重蹈上面那个坑:
        // 此刻阅读位置还没到锚点、偏移是 0,位置无跳变;跟唱模式也没有首停可以被白等。
        let scrollUnchanged = prepared != nil && (plan.map {
            $0.text == next.text && $0.windowWidth == next.windowWidth && $0.pacing == next.pacing
                && $0.followPath == next.followPath && $0.clockPaced == next.clockPaced
                && $0.lineIndex == next.lineIndex
                && $0.fontWeight == next.fontWeight && $0.fontSize == next.fontSize
                && $0.fontFamily == next.fontFamily
                // 单双排切换主行字体从 13 变 10,滚动距离跟着变 → 算滚动参数;只换副行文字 / 在译文和
                // 罗马音之间切档不算 —— 主行一个数都没动,别把正在滚的句子打回开头。
                && $0.secondaryKind.showsSecondaryRow == next.secondaryKind.showsSecondaryRow
                // 暂停 / 恢复时 holdsStill 翻转,不按时钟走的那句要在墙钟循环和静止之间切,算滚动参数。
                // 按时钟走的那句不受影响:restartAnimation 先走 applyFollowScroll,按存底时钟落在原位(见 06 章决策 108)。
                && $0.holdsStill == next.holdsStill
        } ?? false)
        plan = next
        isHidden = false
        if !bitmapsUnchanged { rebuildImage() }
        // 自愈那一半:参数没变但动画不在(首次装上、clear 之后、或者这一句本来就不用滚)
        // 照样得跑一趟 restartAnimation —— 它对"不用滚"的情况就是把位置复位到开头。
        if !scrollUnchanged || contentLayer.animation(forKey: Self.scrollAnimationKey) == nil {
            restartAnimation()
        }
        // 换句/换路径后按存底时钟重装填色(时钟按墙钟外推,不用等下一次对表)。
        applyKaraokeFill()
        // 进度图标同理。 它跟换句**没关系**(整首歌一条匀速动画),但重排位图会把
        // contents 换掉、裁剪层的 bounds 也被重设,所以每次走到这儿都得按存底时钟重装一次,
        // 否则换句那一下进度会跳回 0 停在那儿。
        applyProgressFill()
        // 三点同理:换档 / 换间奏窗口都要按存底时钟重装。
        applyGapDots()
        // 彩虹一圈的上限是槽宽:只换槽宽、不重排位图时也要重摆(全局相位,重装不跳色)。
        if bitmapsUnchanged { applyRainbow() }
        needsLayout = true
        return true
    }

    /// 逐字染色对表:MenuBarStatusItem 在锚点/暂停位置/时间轴偏移变化时喂进来。
    /// - force: 跳过漂移门(时间轴偏移那种"小步但必须立刻生效"的变化用;seek 的大跳
    ///   本来就过不了漂移门,不用 force)。
    ///
    /// 漂移门:动画在跑、播放状态没变、且新旧时钟推算的位置差 < 250ms 时**不打断动画**,
    /// 只换存底 —— 锚点每次 poll(~2s)都会重发,位置只差外推误差,逐次重装动画会让
    /// 填色边界肉眼可见地小跳一下。250ms 跟位置伺服的容差同量级,seek 必然超过。
    func updateKaraokeClock(positionMs: Int?, rate: Double, playing: Bool, force: Bool = false) {
        guard let positionMs else {
            karaokeClock = nil
            applyKaraokeFill()
            applyFollowScroll()
            applyGapDots()
            applyRainbow()
            return
        }
        let next = KaraokeClock(baseMs: positionMs, rate: rate, playing: playing, capturedAt: Date())
        // 按播放时钟配速、present 时还没对过表的那一句:这一刻就是它的起点,紧接着把墙钟那条换下来。
        var startsPacedScroll = false
        if let plan, plan.clockPaced, pacedStart?.belongs(toText: plan.text, line: plan.lineIndex) != true {
            pacedStart = .init(text: plan.text, line: plan.lineIndex, ms: positionMs)
            startsPacedScroll = true
        }
        if !force, !startsPacedScroll, playing, let old = karaokeClock, old.playing, old.rate == rate,
           hasClockDrivenAnimation,
           abs(old.positionMs() - positionMs) < 250 {
            karaokeClock = next
            return
        }
        let playingChanged = karaokeClock?.playing != playing
        karaokeClock = next
        applyKaraokeFill()
        applyFollowScroll()
        applyGapDots()
        if playingChanged { applyRainbow() }
    }

    /// 漂移门看的"动画在跑":填色那三条,或按时钟走的滚动那一条(跟唱 / 按时钟配速;卡拉OK关着时只有
    /// 后者)。两者都没有说明这一刻没有可动的东西,重装也只是把静止位置再对一遍,门开着无妨。
    private var hasClockDrivenAnimation: Bool {
        fillClipLayer.animation(forKey: Self.fillAnimationKey) != nil
            || (clockScrollPath() != nil
                && contentLayer.animation(forKey: Self.scrollAnimationKey) != nil)
            // 三点这一档没有文字、既不染色也不滚,上面两条都判不出"有东西在动";不带它的话
            // 漂移门会一直放行重装,锚点每 ~2s 例行重发就把呼吸打回相位起点、看着一顿一顿。
            || gapDotLayers.first?.animation(forKey: Self.gapDotsBreatheAnimationKey) != nil
    }

    /// 整首歌的进度对表(进度图标用)。跟上面那条逐字染色的对表是**两条独立通道**,由
    /// `MenuBarStatusItem` 在同一批订阅里各喂各的。
    ///
    /// - Parameter positionMs: 当前播放位置,**不含**歌词时间轴偏移(见 ProgressClock)。
    /// - Parameter durationMs: 曲长。nil / 非正 = 不知道这首歌多长(有些播放器不报),
    ///   那就整枚图标只用基础色,不假装有进度。
    /// - Parameter force: 跳过漂移门。
    ///
    /// 漂移门比逐字染色那道**宽得多(1s,那边 250ms)**,而且这是算出来的不是拍的:整首歌
    /// 的进度铺在图标那 ~15pt 高上,一首 4 分钟的歌里 1 秒 = 15 × 1/240 ≈ **0.06pt**,
    /// 肉眼绝无可能看出来。而锚点每 ~2s 例行重发一次,门太窄就会没事重装动画。
    func updateProgressClock(positionMs: Int?, durationMs: Int?, rate: Double, playing: Bool,
                             force: Bool = false) {
        guard let positionMs, let durationMs, durationMs > 0 else {
            progressClock = nil
            applyProgressFill()
            return
        }
        let next = ProgressClock(baseMs: positionMs, durationMs: durationMs, rate: rate,
                                 playing: playing, capturedAt: Date())
        if !force, playing, let old = progressClock, old.playing, old.rate == rate,
           old.durationMs == durationMs,
           iconFillClipLayer.animation(forKey: Self.iconFillAnimationKey) != nil,
           abs(old.positionMs() - positionMs) < 1000 {
            progressClock = next
            return
        }
        progressClock = next
        applyProgressFill()
    }

    /// 看不见的时候把整棵图层树上的动画冻住,恢复时接着走(见 `MenuBarAnimation`)。跟播放进度绑定的
    /// 染色 / 进度图标恢复后要由调用方强制对一次表(`updateKaraokeClock` / `updateProgressClock` 传 force)。
    func setAnimationsPaused(_ paused: Bool) {
        if paused { layer?.pauseMenuBarAnimations() } else { layer?.resumeMenuBarAnimations() }
    }

    /// 律动图标单独冻 / 放:看不见时跟着整层冻,系统开了「减弱动态效果」时也冻(纯装饰,同只剩图标那一态);
    /// 声波款是符号动效,冻图层时间停不住,`MenuBarLiveIconView.setAnimationsPaused` 自己摘、自己加。
    func setIconAnimationsPaused(_ paused: Bool) {
        liveIconBase.setAnimationsPaused(paused)
        liveIconFill.setAnimationsPaused(paused)
    }

    /// 退出滚动模式(这一句装得下、菜单栏歌词关掉、或者没在播放)。
    /// 必须真的把动画摘掉:留一条 repeatCount = .infinity 的动画在隐藏图层上,
    /// 渲染层会一直为它做无用功。返回值:原本就没在显示时为 false。
    @discardableResult
    func clear() -> Bool {
        guard plan != nil || !isHidden else { return false }
        plan = nil
        prepared = nil
        pacedStart = nil
        contentLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        fillClipLayer.removeAnimation(forKey: Self.fillAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.basePositionAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.baseBoundsAnimationKey)
        // 进度图标那条也必须真的摘掉(同一条理由:留一条 fillMode=forwards 的动画在
        // 隐藏图层上,渲染层会一直为它做无用功)。
        iconFillClipLayer.removeAnimation(forKey: Self.iconFillAnimationKey)
        iconBaseClipLayer.removeAnimation(forKey: Self.iconBasePositionAnimationKey)
        iconBaseClipLayer.removeAnimation(forKey: Self.iconBaseBoundsAnimationKey)
        removeEdgeFade()
        removeLiveIconMaskAnimations()
        setLiveIcon(nil)
        removeGapDotsAnimations()
        removeRainbowAnimations()
        preparedIcon = nil
        preparedSecondary = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.painter = nil
        fillTextLayer.painter = nil
        fillClipLayer.isHidden = true
        gapDotsHostLayer.isHidden = true
        secondaryTextLayer.painter = nil
        secondaryClipLayer.isHidden = true
        iconBaseLayer.painter = nil
        iconFillLayer.painter = nil
        iconHostLayer.isHidden = true
        CATransaction.commit()
        isHidden = true
        return true
    }

    /// 只把**歌词**收掉、那枚进度图标留在原地(悬停三键接管时用)。
    /// "如果有开启左右侧图标的话,悬浮之后图标依旧保留,只是歌词部分变为控制键"。
    ///
    /// 跟 `clear()` 的差别只有两处,但都要紧:
    ///  - **`isHidden` 不置真** —— 图标就画在这一层上,整层藏了图标也没了;
    ///  - **`preparedIcon` / `iconHostLayer` / 三条进度动画全部留着** —— `syncProgressClock`
    ///    那条通道在接管期间照常喂进来(它不经 `refresh()`),图标上的进度会继续涨。
    ///
    /// `plan` **照样置 nil**:留着的话退出接管后 `present()` 拿同一句进来会被 `next != plan`
    /// 那道去重当成空操作直接 return,而文字层已经被清空了 —— 表现是"移开鼠标之后歌词一片
    /// 空白,要等换下一句才回来"。置 nil 之后 `layout()` 会早退,图标的 frame 就停在接管前
    /// 那一次算好的位置上,而接管期间几何本来就是冻住的,正好。
    func clearLyricsKeepingIcon() {
        guard plan != nil else { return }
        plan = nil
        prepared = nil
        removeRainbowAnimations()
        contentLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        fillClipLayer.removeAnimation(forKey: Self.fillAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.basePositionAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.baseBoundsAnimationKey)
        // 三点那条呼吸是无限循环,图层藏起来它也照跑(同 clear() 头注那条理由)。
        removeGapDotsAnimations()
        removeEdgeFade()
        preparedSecondary = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.painter = nil
        fillTextLayer.painter = nil
        fillClipLayer.isHidden = true
        gapDotsHostLayer.isHidden = true
        // 副行是歌词的一部分,跟主行一起收(图标留着)。
        secondaryTextLayer.painter = nil
        secondaryClipLayer.isHidden = true
        CATransaction.commit()
    }

    /// 菜单打开/关闭。只换文字颜色,**不碰**正在跑的滚动动画 —— 点开菜单看一眼再关掉,
    /// 歌词该滚到哪儿还在哪儿。反白期间逐字染色整个隐掉(基础字已换成选中色,强调色叠在
    /// 选中背景上要么撞色要么看不清,索性回到整行统一色,关掉菜单再恢复)。
    func setHighlighted(_ on: Bool) {
        guard on != highlighted else { return }
        highlighted = on
        lastColorKey = nil // 反白换的是文字色,绕过了 refreshColors 的判重键
        rebuildImage()
        applyKaraokeFill()
        // 反白期间进度填色也整个隐掉(同逐字染色:基础图已换成选中色,强调色叠在选中
        // 背景上要么撞色要么看不清)。关掉菜单恢复。
        applyProgressFill()
        // 三点只换颜色(上一行的 rebuildImage 已经换好了),动画照跑 —— 点开菜单看一眼
        // 再关掉,呼吸不该被打回相位起点。
    }

    // 位图比例跟着按钮所在窗口走:状态项在不同 DPI 的显示器之间迁移、或第一次挂进
    // 窗口时,当前比例可能跟上次排版用的不一样 —— 只换 contents 重排一遍,不碰滚动和填色动画
    // (跟 refreshColors 同一条安全边界)。prepared.scale 是上次实际用的比例,相等就什么都不做,
    // 所以单屏下这两个回调等于空操作。
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildIfScaleChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuildIfScaleChanged()
    }

    private func rebuildIfScaleChanged() {
        guard let prepared, prepared.scale != menuBarBitmapScale else { return }
        refreshColors()
    }

    // 系统在浅色/深色之间切换时,labelColor 解析出来的是另一个值,得重画。
    //
    // 别在这里无条件 `rebuildImage()`:这个回调**不等于外观真的变了**。状态栏项在系统里
    // 有多份 replicant 快照(实测 5 个窗口),AppKit 每重绘一份就对源视图 `setAppearance:`
    // 一次,于是内容和外观都没动时回调照样连发。一次 rebuildImage 是三整行文字栅格化
    // (主行/染色行/副行)加两张图标,全在主线程 —— 连发几次就是换句那一拍一段看得见的卡顿,
    // 而且悬浮歌词/灵动岛/菜单栏/歌词窗口共用这条主线程,会一起停。
    // 输入一个字节都没变时排出来的图逐像素相同,直接复用。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let now = currentBitmapInputs, now != lastBitmapInputs else { return }
        rebuildImage()
    }

    /// 系统强调色换了(`NSColor.systemColorsDidChangeNotification`)。跟随强调色的染色在浅色菜单栏上是动态色
    /// `controlAccentColor`,颜色判重键、位图缓存都认不出它变了,整份作废再重排。
    func systemColorsDidChange() {
        lastColorKey = nil
        lastBitmapInputs = nil
        bitmapCache.removeAll()
        refreshColors()
        liveIconBase.systemColorsDidChange()
        liveIconFill.systemColorsDidChange()
    }

    // MARK: - 内部

    /// 这一层里两块内容各自的矩形(视图坐标):歌词那一格、以及可选的那枚进度图标。
    ///
    /// 抽出来是因为**第二个消费者**:悬停三键要正好落在「歌词那一格」里(开着图标时那一格
    /// 比整个按钮窄,图标那一块要留着,见 MenuBarStatusItem 的 hover 那一段)。各算一份迟早
    /// 漂开,而这套算式跟状态栏项**出生时**算槽宽的那份本来就是配对的
    /// (`MenuBarProgressIcon.reservedWidth`,对不上就是歌词画到槽外压邻居)。
    struct ContentGeometry {
        /// 歌词格:滚动裁剪窗的位置和大小(高度是这一句的行高,不是整个按钮高;双排时是主行那一格)。
        let lyrics: CGRect
        /// 副行那一格(双排时才有;单行 nil)。跟歌词格同 x / 同宽,纵向按 MenuBarLyricRows.layout 落位。
        let secondary: CGRect?
        /// 那枚进度图标;没开就是 nil。
        let icon: CGRect?
    }

    func contentGeometry() -> ContentGeometry? {
        guard let plan else { return nil }
        // 双排(副行开着):主行位图高 = 10pt 字面高取整,副行同理;两行纵向按 MenuBarLyricRows.layout
        // 落位(10/9pt 实测 12 + 11 = 23 > 22,上面那行贴顶、下面那行贴底、中间重叠 1pt;副行是读音、
        // 「注音位置」选上方时两行对调)。副行**没有文字**时那一格
        // 照样占位(高度按副行字体算),主行不会因为这一句缺译文就上下跳。单行:主行在按钮里垂直居中。
        let twoRows = plan.secondaryKind.showsSecondaryRow
        let height = prepared?.pointHeight
            ?? (twoRows ? MenuBarMarqueeRenderer.boxHeight(for: MenuBarMarqueeRenderer.doubleRowMainFont)
                        : MenuBarMarqueeRenderer.lineHeight)
        let rows: MenuBarLyricRows.Layout? = twoRows ? MenuBarLyricRows.layout(
            mainHeight: height,
            secondaryHeight: preparedSecondary?.pointHeight
                ?? MenuBarMarqueeRenderer.boxHeight(for: MenuBarMarqueeRenderer.doubleRowSecondaryFont),
            buttonHeight: bounds.height, secondaryOnTop: plan.secondaryOnTop) : nil
        // 可视窗口跟 NSStatusBarButton 画 image 的位置对齐:水平居中 + 垂直居中。
        // 宽度用 plan.windowWidth 而不是 bounds.width —— 按钮比它宽一圈(系统给状态栏项
        // 留的左右内边距),文字必须落在中间那一块,否则会顶到相邻图标上。
        // 裁剪窗钳制在自身 bounds 内:bounds 短暂陈旧(启动竞态/尺寸切换
        // 的一拍)时,直接居中会算出大负数/大偏移,把可视窗甩到槽位外。
        // 开着进度图标时,这一格里是**并排的两块**:图标 + 间距 + 歌词格。整块一起在按钮里
        // 居中,图标按设置落在左端或右端;歌词格的宽度**不受影响**(图标占的是额外让出来的
        // 地方,用户设的「最大宽度」仍然全是歌词的)。
        //
        // 让出多宽用 `MenuBarProgressIcon.reservedWidth` —— 跟状态栏项**出生时**算槽宽
        // 用的是同一个函数。这里另算一遍的后果不是"差几个点":macOS 26 起项的宽度只在出生
        // 那一刻算数,两边对不上就是歌词画到槽外、压在邻居图标上(见 MenuBarStatusItem
        // .present 头注)。
        let iconSize = plan.icon.map { MenuBarProgressIcon.size(of: $0) } ?? .zero
        let reserved = MenuBarProgressIcon.reservedWidth(for: plan.icon)
        // 横向那一半交给 `MenuBarHoverControls.lyricsSlot` —— 悬停三键要落在**同一格**里,
        // 而它拿不到 `plan`(易失),只能从槽宽反推。两个入口共用一份算式,别在这儿再写一遍
        // (两份算式长歪,悬停三键的点击就会落到隔壁键上,见那个函数的头注)。
        guard let slot = MenuBarHoverControls.lyricsSlot(
            buttonWidth: bounds.width, contentWidth: plan.windowWidth + reserved,
            reservedIconWidth: reserved, iconLeading: plan.icon?.position == .leading)
        else { return nil }
        let clipW = slot.width
        // 单行:没补墨迹时的框在按钮里居中,补的上下两截往外伸、基线不动;伸出按钮时整格挪回按钮里。
        let padTop = rows == nil ? prepared?.inkPadTop ?? 0 : 0
        let padBottom = rows == nil ? prepared?.inkPadBottom ?? 0 : 0
        let centered = ((bounds.height - (height - padTop - padBottom)) / 2).rounded() - padBottom
        let y = rows?.mainY
            ?? (padTop + padBottom > 0 ? min(max(0, centered), max(0, bounds.height - height)) : centered)
        // 左沿取整点:图标宽可以是小数(「经典」20.5pt),落在半个点上的歌词格在 1x 屏(含外接屏菜单栏的
        // 复制品)上就是半个像素,整行字被插值、发软。向上取,图标和歌词之间的间距只会多、不会挤。
        let lyricsX = slot.x.rounded(.up)
        // 图标的 x **也从 slot 推**,不许自己再算一份居中:两份算式一旦不同步(比如 lyricsSlot 改成贴前缘),
        // 歌词会当场压进图标那一块。
        //
        // 反解关系(跟 lyricsSlot 的定义互为逆运算):
        //   · 图标在左:slot.x = 图标块左沿 + reserved  → 图标块左沿 = slot.x − reserved
        //   · 图标在右:slot.x 就是歌词格左沿          → 图标块左沿 = slot.x + 歌词宽 + gap
        let iconX: CGFloat
        switch plan.icon?.position {
        case .leading:
            iconX = max(0, (lyricsX - reserved).rounded(.down))
        case .trailing:
            iconX = (lyricsX + clipW + MenuBarProgressIcon.gap).rounded()
        default:
            iconX = 0
        }
        return ContentGeometry(
            lyrics: CGRect(x: lyricsX, y: y, width: clipW, height: height),
            secondary: rows.map { CGRect(x: lyricsX, y: $0.secondaryY, width: clipW, height: $0.secondaryHeight) },
            // 图标按自己的高度在按钮里垂直居中 —— 跟"图标独占那一格"时按钮自己居中画
            // 模板图的落点一致,两态之间切换时图标不会上下跳。
            icon: plan.icon == nil ? nil : CGRect(
                x: iconX, y: ((bounds.height - iconSize.height) / 2).rounded(),
                width: iconSize.width, height: iconSize.height))
    }

    // 别在这里加"歌词格在哪"给悬停三键用:这一层按 `plan` 算,而 `plan` 是易失的(悬停接管时被清、
    // 暂停收成图标时又被清),同一格会算出两套位置,三个键的矩形来回跳 12.5pt,正好够点到隔壁键。
    // 悬停三键由 `MenuBarStatusItem.currentLyricsSlot()` 从槽宽(`item.length`,这一项的硬事实)反推,
    // 横向算式两边共用 `MenuBarHoverControls.lyricsSlot`。

    /// 这一刻画着那枚进度图标没有。悬停三键要据此决定收歌词时能不能连图标一起收
    /// (答案是不能,见 `clearLyricsKeepingIcon`)。读这一层的**实际状态**而不是去读设置:
    /// 设置刚改完、还没走到重画时两者会短暂不一致。
    var showsIconBadge: Bool { plan?.icon != nil }

    override func layout() {
        super.layout()
        guard let geometry = contentGeometry() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipLayer.frame = geometry.lyrics
        mirrorLayer.position = .zero
        mirrorLayer.bounds = CGRect(origin: .zero, size: geometry.lyrics.size)
        mirrorLayer.transform = rightToLeft
            ? CATransform3DConcat(CATransform3DMakeScale(-1, 1, 1),
                                  CATransform3DMakeTranslation(geometry.lyrics.width, 0, 0))
            : CATransform3DIdentity
        placeEdgeFade()
        // 只写 y。x 由滚动动画接管(动的是 contentLayer),这里碰它会跟滚动打架。
        contentLayer.position = CGPoint(x: contentLayer.position.x, y: 0)
        if let secondary = geometry.secondary {
            secondaryClipLayer.frame = secondary
            secondaryClipLayer.isHidden = false
            placeSecondaryText()
        } else {
            secondaryClipLayer.isHidden = true
        }
        if let icon = geometry.icon {
            iconHostLayer.frame = icon
            liveIconBase.frame = icon
            liveIconFill.frame = icon
        }
        CATransaction.commit()
    }

    /// 副行的横向落点 + 尾部渐隐。装得下按「对齐方式」落位 —— 跟主行静止分支
    /// (restartAnimation 里的 slack / alignedX)同一套算式;装不下贴左、右端 `MenuBarLyricRows.tailFadeWidth`
    /// 渐隐,**不滚**(两行各滚各的会乱;副行是辅助信息,尾部看不全可以接受;灵动岛副行同一条规则)。
    /// layout() 每次都调它:格宽(槽宽 / 图标让位)一变,落点和遮罩都要重算。调用方负责套 CATransaction。
    private func placeSecondaryText() {
        guard let plan, let built = preparedSecondary else {
            secondaryClipLayer.mask = nil
            return
        }
        let clipW = secondaryClipLayer.bounds.width
        let slack = clipW - built.textWidth
        let x: CGFloat
        if slack >= 0 {
            switch plan.alignment {
            // `.automatic` 菜单栏不提供(`LyricsRestingAlignment.menuBarOptions`),真进来当左对齐兜底。
            case .leading, .automatic: x = 0
            case .center: x = (slack / 2).rounded()
            case .trailing: x = slack.rounded()
            }
            secondaryClipLayer.mask = nil
        } else {
            // 装不下时露出句首、句尾那端渐隐:从右往左的句子句首在右,贴右、渐隐在左端。
            let rightToLeft = LyricTextDirection.isRightToLeft(plan.secondaryText ?? "")
            x = rightToLeft ? slack.rounded() : 0
            secondaryFadeMask.startPoint = CGPoint(x: rightToLeft ? 1 : 0, y: 0.5)
            secondaryFadeMask.endPoint = CGPoint(x: rightToLeft ? 0 : 1, y: 0.5)
            let fade = min(MenuBarLyricRows.tailFadeWidth, clipW)
            secondaryFadeMask.frame = secondaryClipLayer.bounds
            secondaryFadeMask.locations = [
                0, NSNumber(value: Double(clipW > 0 ? (clipW - fade) / clipW : 1)), 1,
            ]
            secondaryClipLayer.mask = secondaryFadeMask
        }
        secondaryMovable.position = CGPoint(x: x, y: 0)
    }

    /// 「未唱到 / 整行」文字色的**唯一口径**。设置页那个色块也从这里取(定型在菜单栏那一档
    /// 的 appearance 下,见 MenuBarAppearanceStore)—— 各写一份的后果就是用户
    /// 报的"菜单栏上是白字,设置里的色块是黑的"。
    ///
    /// 返回的可能是**动态色**(`labelColor` / `selectedMenuItemTextColor`),真正解析成 RGB
    /// 是在绘制那一刻按当前 appearance 决定的 —— 调用方负责套 `performAsCurrentDrawingAppearance`
    /// 或 `resolved(in:)`。
    static func textColor(hex: String, highlighted: Bool) -> NSColor {
        // 菜单打开时状态栏项整块反白,文字得跟着变 —— 模板图会由系统代办,自己拿图层之后要自己做。
        // 反白优先于自定义色:选中蓝底上什么自定义色都可能看不清。
        if highlighted { return .selectedMenuItemTextColor }
        guard !hex.isEmpty else { return .labelColor }
        return NSColor(Color(hexWithAlpha: hex, fallback: Color(nsColor: .labelColor)))
    }

    /// 「已唱到」那一半的颜色的**唯一口径**(理由同上)。`darkMenuBar` 显式传进来而不是在里面
    /// 读 `effectiveAppearance`:设置页那个色块问的是"**菜单栏**上会是什么色",而它自己身处
    /// 浅色的设置窗口里。
    static func fillColor(hex: String, darkMenuBar: Bool) -> NSColor {
        if !hex.isEmpty {
            return NSColor(Color(hexWithAlpha: hex, fallback: Color(nsColor: .controlAccentColor)))
        }
        let accent = NSColor.controlAccentColor
        guard darkMenuBar else { return accent }
        return accent.blended(withFraction: 0.4, of: .white) ?? accent
    }

    private var tintColor: NSColor {
        Self.textColor(hex: AppSettings.shared.menuBarLyricsTextColorHex, highlighted: highlighted)
    }

    /// 染色用的颜色。用户设了自定义色(设置 › 菜单栏 › 染色颜色)就**原样用**;没设则跟随
    /// 系统强调色,但**深色菜单栏上向白提亮四成** —— 系统强调色按浅底设计,直接压在深底上
    /// 亮度低于旁边的白色基础字,染过的反而更难读。
    /// 浅色菜单栏保持原样:深色文字旁边的饱和强调色本来就够跳。动态色,必须在
    /// performAsCurrentDrawingAppearance 里取值。
    private var karaokeFillColor: NSColor {
        Self.fillColor(
            hex: AppSettings.shared.menuBarLyricsFillColorHex,
            darkMenuBar: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    /// 颜色设置(文字色/染色色)变了:重排位图 + 重放填色几何,**不碰**滚动动画 ——
    /// 跟 setHighlighted 同一套安全边界。
    func refreshColors() {
        // 颜色没变就什么都不做:设置页预览每次重算 body 都会调到这里,无条件把填色和进度动画摘掉重装的话,
        // 紧随其后的漂移门就形同虚设,预览里每 ~2 秒小跳一下。
        // 位图比例也进键:换到不同 DPI 的屏幕时 rebuildIfScaleChanged 也走这里。
        let key = ColorKey(tint: tintColor, fill: karaokeFillColor, appearance: effectiveAppearance.name,
                           scale: menuBarBitmapScale, rainbow: rainbowActive)
        guard key != lastColorKey else { return }
        lastColorKey = key
        rebuildImage()
        applyKaraokeFill()
        applyProgressFill()
    }

    private struct ColorKey: Equatable {
        var tint: NSColor
        var fill: NSColor
        var appearance: NSAppearance.Name
        var scale: CGFloat
        var rainbow: Bool
    }

    private var lastColorKey: ColorKey?

    /// 上一次 `rebuildImage()` 真正排出来那张图对应的全部输入。
    ///
    /// 前七项跟 `present()` 里 `bitmapsUnchanged` 那道判定一一对应;后四项(两个解析色、
    /// 位图比例、外观)在那条路径上恒定,在外观回调这条路径上不是,所以一并记。
    private struct BitmapInputs: Equatable {
        var text: String
        var hasFill: Bool
        var icon: IconBadge?
        var fontWeight: OverlayFontWeight
        var fontSize: CGFloat
        var fontFamily: String
        var secondaryText: String?
        var secondaryKind: LyricSecondaryLine
        var inlineTranslationStart: Int?
        var tint: NSColor
        var fill: NSColor
        var scale: CGFloat
        var appearance: NSAppearance.Name
        var rainbow: Bool
    }

    private var lastBitmapInputs: BitmapInputs?

    /// 一组输入排出来的那几张图。
    private struct BuiltBitmaps {
        var main: MenuBarMarqueeRenderer.PreparedLine
        var fill: MenuBarMarqueeRenderer.PreparedLine?
        var secondary: MenuBarMarqueeRenderer.PreparedLine?
        var icon: (base: MenuBarProgressIcon.Prepared, fill: MenuBarProgressIcon.Prepared)?
    }

    /// 排过的图按输入存住,最近的在前。
    ///
    /// 只记一份"上次的输入"不够:AppKit 给每一份 replicant 快照设的外观**不一定相同**,
    /// 回调于是在两种外观之间交替到来,单值判重每次都打空、每次都整套重排。存住两种外观
    /// 各自那一份,第二轮起就全是命中。键里已经含文本/字体/颜色/比例/外观,换句换设置自然
    /// 落空,不需要另外失效,旧条目靠 `bitmapCacheLimit` 挤掉。
    private var bitmapCache: [(inputs: BitmapInputs, built: BuiltBitmaps)] = []
    private static let bitmapCacheLimit = 4

    private var currentBitmapInputs: BitmapInputs? {
        guard let plan else { return nil }
        return BitmapInputs(
            text: plan.text, hasFill: plan.fillPath != nil, icon: plan.icon,
            fontWeight: plan.fontWeight, fontSize: plan.fontSize, fontFamily: plan.fontFamily,
            secondaryText: plan.secondaryText, secondaryKind: plan.secondaryKind,
            inlineTranslationStart: plan.inlineTranslationStart,
            tint: tintColor, fill: karaokeFillColor, scale: menuBarBitmapScale,
            appearance: effectiveAppearance.name, rainbow: rainbowActive)
    }

    /// 按当前颜色重排这一句。**不重启动画**:图片尺寸只跟文字+字体有关,颜色变了尺寸不变,
    /// 所以换 contents 是安全的,position 和动画原封不动(滚动**和**填色两条都是)。
    private func rebuildImage() {
        guard let plan else { return }
        let color = tintColor
        // 位图按**这个视图所在窗口**的比例栅格化(见 NSView.menuBarBitmapScale);
        // 排完记在 prepared.scale 里,换屏时跟当前值比对决定要不要重排(rebuildIfScaleChanged)。
        let scale = menuBarBitmapScale
        // 先记下这一次要排的输入:下面的绘制会走 performAsCurrentDrawingAppearance,
        // 那期间再来的外观回调靠它判重(见 viewDidChangeEffectiveAppearance),否则会套娃。
        let inputs = currentBitmapInputs
        lastBitmapInputs = inputs
        var built: MenuBarMarqueeRenderer.PreparedLine?
        var fillBuilt: MenuBarMarqueeRenderer.PreparedLine?
        var secondaryBuilt: MenuBarMarqueeRenderer.PreparedLine?
        var iconBase: MenuBarProgressIcon.Prepared?
        var iconFill: MenuBarProgressIcon.Prepared?
        // 这组输入排过就直接复用(见 bitmapCache)。
        let cached = inputs.flatMap { i in bitmapCache.first(where: { $0.inputs == i })?.built }
        if let cached {
            built = cached.main
            fillBuilt = cached.fill
            secondaryBuilt = cached.secondary
            iconBase = cached.icon?.base
            iconFill = cached.icon?.fill
        }
        // 双排:主行按 10pt 那套字体画、位图不留富余;副行 9pt **同一个颜色**,压淡靠图层
        // opacity 而不是改颜色 —— labelColor 是动态色,改 alpha 再解析容易出错;而且反白态换成选中色时
        // 副行同样只需要压淡,不用另算一个色。
        let twoRows = plan.secondaryKind.showsSecondaryRow
        let mainFont = MenuBarMarqueeRenderer.mainFont(for: plan.text, twoRows: twoRows)
        // 彩虹时字只当蒙版:白色画,未唱(有逐字染色时)打 `RainbowLyrics.unsungOpacity` 的折;图标和三点照旧用 `color`。
        let rainbow = rainbowActive
        let textInk = rainbow
            ? NSColor.white.withAlphaComponent(plan.fillPath != nil ? CGFloat(RainbowLyrics.unsungOpacity) : 1) : color
        let fillInk = rainbow ? NSColor.white : karaokeFillColor
        // labelColor/selectedMenuItemTextColor 是**动态**颜色,真正解析成 RGB 是在
        // 绘制那一刻按"当前绘制 appearance"决定的。不套这一层的话,深色菜单栏上会画出
        // 一行几乎看不见的深色字(取决于 App 自己的 appearance,而不是菜单栏的)。
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard cached == nil else { return }
            built = MenuBarMarqueeRenderer.prepare(text: plan.text, color: textInk, scale: scale,
                                                   font: mainFont, exactBox: twoRows,
                                                   dimmedFrom: plan.inlineTranslationStart)
            if plan.fillPath != nil {
                fillBuilt = MenuBarMarqueeRenderer.prepare(text: plan.text, color: fillInk,
                                                           scale: scale, font: mainFont, exactBox: twoRows,
                                                           dimmedFrom: plan.inlineTranslationStart)
            }
            if twoRows, let secondary = plan.secondaryText {
                secondaryBuilt = MenuBarMarqueeRenderer.prepare(
                    text: secondary, color: rainbow ? .white : color, scale: scale,
                    font: MenuBarMarqueeRenderer.doubleRowSecondaryFont, exactBox: true,
                    translation: plan.secondaryKind == .translation)
            }
            // 图标跟歌词共用**同两个颜色**(未唱到的 / 已唱到的),所以它跟旁边的字永远
            // 是一套配色 —— 深浅色菜单栏、菜单反白、用户自定义色三件事一次都不用另写。
            // 强调色这一张跟 `plan.fillPath` **没有**关系:逐字染色关掉了(或者这首歌
            // 没有逐字数据)时,进度图标照样要染 —— 它的进度来自播放位置,不是歌词时间轴。
            if let icon = plan.icon {
                // 菜单开着时只露这一张、不画进度,「App 图标」这时不压淡。
                iconBase = MenuBarProgressIcon.tinted(icon: icon, color: color, played: highlighted && icon.appIcon != nil,
                                                      scale: scale)
                iconFill = MenuBarProgressIcon.tinted(icon: icon, color: karaokeFillColor, played: true,
                                                      scale: scale)
            }
        }
        if cached == nil, let inputs, let main = built {
            bitmapCache.insert(
                (inputs, BuiltBitmaps(
                    main: main, fill: fillBuilt, secondary: secondaryBuilt,
                    icon: iconBase.flatMap { b in iconFill.map { f in (base: b, fill: f) } })),
                at: 0)
            if bitmapCache.count > Self.bitmapCacheLimit { bitmapCache.removeLast() }
        }
        guard let built else {
            // 排版失败(宽度算成 0、内存分配失败)——宁可什么都不显示,也不要留半张旧图。
            isHidden = true
            // 这一次没排出来,判重记录必须清掉,否则下一次同样输入会被挡在门外、永远不重试。plan 也要清:
            // 留着的话下一次同参数 present() 在 `next != plan` 那道去重就早退、只取消隐藏,一直空白到换句。
            lastBitmapInputs = nil
            self.plan = nil
            return
        }
        prepared = built
        // 动态色(labelColor / 选中色)要在按钮当前 appearance 下解析成 CGColor,理由同下面
        // 那张位图 —— 不解析的话深色菜单栏上会画出一组几乎看不见的深色圆点。
        var dotCGColor = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { dotCGColor = color.cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutGapDots(boxWidth: built.textWidth, boxHeight: built.pointHeight, color: dotCGColor)
        rightToLeft = LyricTextDirection.isRightToLeft(plan.text)
        textLayer.mirrored = rightToLeft
        fillTextLayer.mirrored = rightToLeft
        textLayer.painter = built.paint
        textLayer.contentsScale = built.scale
        // 用 bounds 而不是 frame:frame 会连 position 一起写,那就把动画的落点冲掉了。
        textLayer.bounds = CGRect(x: 0, y: 0, width: built.textWidth, height: built.pointHeight)
        if let fillBuilt {
            fillTextLayer.painter = fillBuilt.paint
            fillTextLayer.contentsScale = fillBuilt.scale
            fillTextLayer.bounds = CGRect(x: 0, y: 0, width: fillBuilt.textWidth,
                                          height: fillBuilt.pointHeight)
            // 只动高,不碰宽 —— 宽是填色动画的领地(见 applyKaraokeFill)。
            fillClipLayer.bounds.size.height = fillBuilt.pointHeight
        } else {
            fillTextLayer.painter = nil
        }
        preparedSecondary = secondaryBuilt
        if let secondaryBuilt {
            secondaryTextLayer.painter = secondaryBuilt.paint
            secondaryTextLayer.contentsScale = secondaryBuilt.scale
            secondaryTextLayer.bounds = CGRect(x: 0, y: 0, width: secondaryBuilt.textWidth,
                                               height: secondaryBuilt.pointHeight)
            secondaryTextLayer.opacity = MenuBarLyricRows.secondaryOpacity(for: plan.secondaryKind)
        } else {
            secondaryTextLayer.painter = nil
        }
        // 副行的横向落点 / 渐隐在 layout() 里按最新格宽摆(下面 needsLayout = true 会带到)。
        if let iconBase, let iconFill {
            preparedIcon = (iconBase, iconFill)
            iconBaseLayer.painter = iconBase.paint
            iconBaseLayer.contentsScale = iconBase.scale
            iconBaseLayer.bounds = CGRect(origin: .zero, size: iconBase.size)
            iconFillLayer.painter = iconFill.paint
            iconFillLayer.contentsScale = iconFill.scale
            iconFillLayer.bounds = CGRect(origin: .zero, size: iconFill.size)
            // 只动宽,不碰高 —— 高是进度动画的领地(见 applyProgressFill)。
            iconFillClipLayer.bounds.size.width = iconFill.size.width
            iconHostLayer.isHidden = plan.icon?.animates == true
        } else {
            preparedIcon = nil
            iconBaseLayer.painter = nil
            iconFillLayer.painter = nil
            iconHostLayer.isHidden = true
        }
        mountRainbow(rainbow)
        CATransaction.commit()
        // 两张静态位图照排:进度几何(宽、高)取自它们,动画关掉、换回静止时也直接用。
        setLiveIcon(preparedIcon != nil && plan.icon?.animates == true ? plan.icon : nil,
                    base: color, fill: karaokeFillColor)
        applyRainbow()
        needsLayout = true
    }

    /// 彩虹这一刻算不算数:开着、而且菜单没打开(反白时字换成选中色,见 `setHighlighted`)。
    private var rainbowActive: Bool { AppSettings.shared.menuBarLyricsRainbow && !highlighted }

    /// 彩虹开着:三层字从裁剪层摘下来、当宿主的蒙版;关着:挂回裁剪层。副行的横向落点、压淡跟着搬到宿主上
    /// (`placeSecondaryText`、`secondaryMovable`)。调用方负责套 CATransaction。
    private func mountRainbow(_ on: Bool) {
        for (clip, text, host) in [(baseClipLayer, textLayer as CALayer, baseRainbowHost),
                                   (fillClipLayer, fillTextLayer as CALayer, fillRainbowHost),
                                   (secondaryClipLayer, secondaryTextLayer as CALayer, secondaryRainbowHost)] {
            host.bounds = text.bounds
            if on {
                if host.mask !== text {
                    let position = text.position
                    text.removeFromSuperlayer()
                    host.mask = text
                    clip.addSublayer(host)
                    host.position = text === secondaryTextLayer ? position : .zero
                }
                text.position = .zero
            } else if text.superlayer !== clip {
                let position = host.position
                host.mask = nil
                host.removeFromSuperlayer()
                clip.addSublayer(text)
                text.position = text === secondaryTextLayer ? position : .zero
            }
        }
        // 副行的压淡挂在真正画出来的那一层上:彩虹时是宿主(蒙版层自己的不透明度不一定算进遮罩)。
        guard let plan else { return }
        let secondaryOpacity = MenuBarLyricRows.secondaryOpacity(for: plan.secondaryKind)
        secondaryRainbowHost.opacity = on ? secondaryOpacity : 1
        secondaryTextLayer.opacity = on ? 1 : secondaryOpacity
    }

    /// 彩虹三条无限动画摘掉:字收起时别留着空转(同 `clear` 里别的几条)。
    private func removeRainbowAnimations() {
        for g in [baseRainbow, fillRainbow, secondaryRainbow] {
            g.removeAnimation(forKey: RainbowGradientDriver.animationKey)
        }
    }

    /// 副行横向挪的那一层:彩虹时是宿主,否则是字本身。
    private var secondaryMovable: CALayer {
        secondaryTextLayer.superlayer === secondaryClipLayer ? secondaryTextLayer : secondaryRainbowHost
    }

    /// 摆好彩虹渐变并按播放状态装 / 停流动:一圈按这一句的字宽(`RainbowLyrics.cycleWidth`),浅色菜单栏用压暗的那组色标。
    /// 换句、换色、对表(播放 / 暂停翻转)时调。
    private func applyRainbow() {
        let all = [baseRainbow, fillRainbow, secondaryRainbow]
        guard rainbowActive, let plan, let prepared else {
            all.forEach { $0.removeAnimation(forKey: RainbowGradientDriver.animationKey) }
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stops = dark ? RainbowLyrics.cycleStops : RainbowLyrics.lightBackgroundCycleStops
        let flowing = karaokeClock?.playing == true
        let view = Double(plan.windowWidth)
        rainbowDriver.apply(
            to: [baseRainbow, fillRainbow],
            period: CGFloat(RainbowLyrics.cycleWidth(textWidth: Double(prepared.textWidth), viewWidth: view)),
            width: prepared.textWidth, height: prepared.pointHeight, flowing: flowing, stops: stops)
        if let secondary = preparedSecondary {
            secondaryRainbowDriver.apply(
                to: [secondaryRainbow],
                period: CGFloat(RainbowLyrics.cycleWidth(textWidth: Double(secondary.textWidth), viewWidth: view)),
                width: secondary.textWidth, height: secondary.pointHeight, flowing: flowing, stops: stops)
        } else {
            secondaryRainbow.removeAnimation(forKey: RainbowGradientDriver.animationKey)
        }
    }

    // (错位排查用的 debugGeometryDescription 已删——排查结案、全仓零调用,
    // 要再看几何直接在这里临时打印,别恢复一个常驻的死函数。)

    /// 把这一层原样搬进 SwiftUI —— 设置页那条菜单栏预览用它。
    ///
    /// 预览不再"仿"一遍菜单栏的样子,而是**直接用菜单栏本体这个视图**:同一套字体、同一张
    /// 长图、同一条 CAKeyframeAnimation。滚动速度/停留时长也来自同一个
    /// MenuBarMarqueeRenderer.presentation ——想让预览跟实际不一样都难。
    struct Representable: NSViewRepresentable {
        let text: String
        let windowWidth: CGFloat
        /// nil = 这一句装得下,静止显示(格子宽度照样是 windowWidth)。
        let pacing: MenuBarMarquee.ScrollPacing?
        /// 逐字染色边界路径(加,给设置页预览用):nil = 这句不染
        /// (开关关着 / 没有逐字数据)。含义、构造方式跟 MenuBarStatusItem.karaokeFillPath
        /// 完全一样 —— 调用方(MenuBarPreviewBar)只在真的在播放且当前句有逐字数据时
        /// 才传非 nil,不为空闲时的示例句编造假时间轴(那样会跟其它预览的既有原则相悖,
        /// 见 SectionPreviewBars.swift 头注「不为示例句编造进度」那一段)。
        let fillPath: [MenuBarMarquee.KaraokeFillPoint]?
        /// 跟唱滚动的阅读位置路径:nil = 这句没有逐字数据。含义、构造方式跟
        /// MenuBarStatusItem.followReadingPath 完全一样,同样不为示例句编造。
        let followPath: [MenuBarMarquee.KaraokeFillPoint]?
        /// 染色对表用的播放时钟快照,含义同 MenuBarStatusItem.syncKaraokeClock 的三个参数。
        let karaokePositionMs: Int?
        let karaokeRate: Double
        let karaokePlaying: Bool
        /// 歌词旁那枚带播放进度的图标(nil = 关着)。跟本体一样由调用方现读 AppSettings 传
        /// 进来 —— 预览这条路没有 MenuBarStatusItem 的订阅可蹭。
        let icon: IconBadge?
        /// 进度对表:位置**不含**歌词时间轴偏移(跟上面 karaokePositionMs 的区别就在这儿),
        /// 曲长 nil = 不知道这首歌多长。速率和播放态两条时钟共用同一份,不再重复传。
        let progressPositionMs: Int?
        let progressDurationMs: Int?
        /// 副行(双排):文字与档位,含义同 `present(secondaryText:secondaryKind)`。预览里的示例句
        /// 没在播放时副行给的是档位名(「译文」「罗马音」「下一句」),跟"不为示例句编造进度"同一原则 ——
        /// 不编一句假译文。
        let secondaryText: String?
        let secondaryKind: LyricSecondaryLine
        /// 同 `present(inlineTranslationStart:)`。
        var inlineTranslationStart: Int? = nil
        /// 同 `MenuBarScrollingLabel.alignmentOverride`:演「菜单栏正中」时固定居中。
        var alignmentOverride: LyricsRestingAlignment? = nil

        func makeNSView(context: Context) -> MenuBarScrollingLabel { MenuBarScrollingLabel() }

        func updateNSView(_ view: MenuBarScrollingLabel, context: Context) {
            // 按**真实菜单栏**那一档的明暗渲染,不跟宿主(设置窗口)走。
            // 「跟随系统」的文字色是 `labelColor` 这个**动态色**,在浅色的设置窗口里解析出来
            // 是黑的,而菜单栏上是白的 —— 现象是"预览也是黑色"就是这个。
            // `NSView.appearance` 一设,内部那些 `effectiveAppearance` 取色的地方(rebuildImage /
            // karaokeFillColor)自然就换到这一档,不用给渲染路径另开参数。
            // 见 MenuBarAppearanceStore 头注。
            view.appearance = MenuBarAppearanceStore.shared.appearance
            view.alignmentOverride = alignmentOverride
            view.restsAtStartWhenPaused = true
            // present 对"参数没变"是空操作,所以设置页每次重算 body 都不会把滚动打回开头。
            view.present(text: text, windowWidth: windowWidth, pacing: pacing, fillPath: fillPath,
                         followPath: followPath, icon: icon,
                         secondaryText: secondaryText, secondaryKind: secondaryKind,
                         inlineTranslationStart: inlineTranslationStart)
            // 律动图标:预览不在 MenuBarStatusItem 的冻结覆盖范围内,「减弱动态效果」在这里自己看。
            view.setIconAnimationsPaused(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            // 预览实例不在 MenuBarStatusItem 的颜色订阅覆盖范围内,靠宿主 body 重算带一次
            // 重排 —— 用户在旁边拖「文字颜色」色轮时预览才跟手(重排一句位图 sub-ms 级)。
            view.refreshColors()
            // 对表同理:预览没有自己的 anchor/pausedPositionMs 订阅链,靠宿主 body 重算
            // 把最新播放时钟带进来 —— 内部漂移门保证这不会打断正在跑的填色动画。
            view.updateKaraokeClock(positionMs: karaokePositionMs, rate: karaokeRate,
                                    playing: karaokePlaying)
            view.updateProgressClock(positionMs: progressPositionMs,
                                     durationMs: progressDurationMs,
                                     rate: karaokeRate, playing: karaokePlaying)
        }
    }

    private func restartAnimation() {
        contentLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        guard let plan, let prepared else { return }
        let maxOffset = prepared.textWidth - plan.windowWidth
        // 按时钟走优先:这句有逐字时间轴(跟唱)、或按播放时钟配速,且判定要滚,就按存底时钟装;
        // 下面的墙钟循环只给不按时钟配速的文字(预览、歌名兜底)和还没对过表的那一下兜底。
        if applyFollowScroll() { return }
        guard !plan.holdsStill, let pacing = plan.pacing,
              let frames = MenuBarMarquee.scrollKeyframes(
                maxOffset: maxOffset,
                pointsPerSecond: pacing.pointsPerSecond,
                headHoldSeconds: pacing.headHoldSeconds,
                tailHoldSeconds: pacing.tailHoldSeconds)
        else {
            // 三种情况会走到这儿:这一句本来就装得下(pacing == nil,固定宽度下这是常态),
            // 调用方判断"要滚"和这里算出来的不一致(比如宽度刚好卡在边界),或暂停着(holdsStill)。
            // 都是静止的,别留一条跑不起来的动画。
            //
            // 静止时的横向落点 = 「对齐模式」。slack 是格子比文字宽出来的那段;
            // maxOffset = textWidth - windowWidth,所以装得下时它是负的,slack 取 -maxOffset。
            // **放不下时 slack 恒为 0**,三个选项都退回 x=0 —— 文字比格子宽,没有位置可挪
            // (这也正是设置界面只在固定宽度模式下露出这一行的同一个道理,见
            // LyricsRestingAlignment 头注)。
            //
            // 只动 contentLayer 就够了:染色那两个裁剪层(baseClipLayer/fillClipLayer)是
            // 它的**子层**(见文件头「图层结构」),跟着一起平移,填色几何一个数都不用改。
            let slack = max(0, -maxOffset)
            let alignedX: CGFloat
            // 从右往左的句子整格翻转过(见头注),左右两档在翻转前的坐标里对调,翻回来仍在用户选的那一侧。
            switch plan.alignment {
            // `.automatic` 菜单栏不提供(见 LyricsRestingAlignment.menuBarOptions),真进来当左对齐兜底。
            case .leading, .automatic: alignedX = rightToLeft ? slack.rounded() : 0
            case .center: alignedX = (slack / 2).rounded()
            case .trailing: alignedX = rightToLeft ? 0 : slack.rounded()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentLayer.position = CGPoint(x: alignedX, y: contentLayer.position.y)
            CATransaction.commit()
            setEdgeFade(at: 0)
            return
        }
        let animation = CAKeyframeAnimation(keyPath: "position.x")
        // 偏移量是"文字往左走多少",落到 position.x 上就是负的。
        animation.values = frames.offsets.map { NSNumber(value: Double(-$0)) }
        animation.keyTimes = frames.keyTimes.map { NSNumber(value: $0) }
        animation.calculationMode = .linear
        animation.duration = frames.duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        MenuBarAnimation.capped(animation, fps: MenuBarAnimation.scrollFPS)
        contentLayer.add(animation, forKey: Self.scrollAnimationKey)
        animateEdgeFade(offsets: frames.offsets, matching: animation)
    }

    // MARK: - 滚动时两头淡出

    /// 主行比格子宽出多少;不到半点按装得下算(同 `MenuBarMarqueeRenderer.presentation`),返回 nil。
    private var edgeFadeOverflow: CGFloat? {
        guard let plan, let prepared, plan.text != MenuBarMarqueeRenderer.gapDotsToken else { return nil }
        let overflow = prepared.textWidth - plan.windowWidth
        return overflow > 0.5 ? overflow : nil
    }

    private static func edgeFadeColors(leading: Double, trailing: Double) -> [CGColor] {
        [CGColor(gray: 0, alpha: 1 - leading), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1),
         CGColor(gray: 0, alpha: 1 - trailing)]
    }

    /// 遮罩铺满歌词格。格子窄到放不下两段淡出时按三分之一收。
    private func placeEdgeFade() {
        let width = mirrorLayer.bounds.width
        guard width > 0 else { return }
        edgeFadeMask.frame = mirrorLayer.bounds
        let share = Double(min(MenuBarLyricRows.tailFadeWidth, width / 3) / width)
        edgeFadeMask.locations = [0, NSNumber(value: share), NSNumber(value: 1 - share), 1]
    }

    /// 静止停在 `offset` 时的两头淡出;装得下就把遮罩摘掉,短句不多一次离屏合成。
    private func setEdgeFade(at offset: CGFloat) {
        edgeFadeMask.removeAnimation(forKey: Self.edgeFadeAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let overflow = edgeFadeOverflow else {
            mirrorLayer.mask = nil
            return
        }
        let share = MenuBarMarquee.edgeFade(offset: offset, maxOffset: overflow, fade: MenuBarLyricRows.tailFadeWidth)
        edgeFadeMask.colors = Self.edgeFadeColors(leading: share.leading, trailing: share.trailing)
        if mirrorLayer.mask == nil { mirrorLayer.mask = edgeFadeMask }
    }

    /// 跟 `scroll` 这条滚动动画同起同止的两头淡出,`offsets` 是它各关键帧的偏移。模型值放终态,同滚动那条。
    private func animateEdgeFade(offsets: [CGFloat], matching scroll: CAKeyframeAnimation) {
        setEdgeFade(at: offsets.last ?? 0)
        guard let overflow = edgeFadeOverflow, let keyTimes = scroll.keyTimes?.map(\.doubleValue) else { return }
        let frames = MenuBarMarquee.edgeFadeKeyframes(
            offsets: offsets, keyTimes: keyTimes, maxOffset: overflow, fade: MenuBarLyricRows.tailFadeWidth)
        let animation = CAKeyframeAnimation(keyPath: "colors")
        animation.values = zip(frames.leading, frames.trailing).map { Self.edgeFadeColors(leading: $0, trailing: $1) }
        animation.keyTimes = frames.keyTimes.map { NSNumber(value: $0) }
        animation.calculationMode = .linear
        animation.duration = scroll.duration
        animation.repeatCount = scroll.repeatCount
        animation.beginTime = scroll.beginTime
        animation.timingFunction = scroll.timingFunction
        animation.fillMode = scroll.fillMode
        animation.isRemovedOnCompletion = scroll.isRemovedOnCompletion
        MenuBarAnimation.capped(animation, fps: MenuBarAnimation.scrollFPS)
        edgeFadeMask.add(animation, forKey: Self.edgeFadeAnimationKey)
    }

    private func removeEdgeFade() {
        edgeFadeMask.removeAnimation(forKey: Self.edgeFadeAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mirrorLayer.mask = nil
        CATransaction.commit()
    }

    // MARK: - 跟唱滚动

    /// 按播放时钟走的滚动路径(歌词时间轴毫秒 → 偏移)。有逐字时间轴时跟着唱到的字走
    /// (`MenuBarMarquee.followScrollPath`);没有时、这一句按播放时钟配速(`Plan.clockPaced`)且记下了起点,
    /// 按配速从起点排一条(`pacedScrollPath`)。nil = 不按时钟滚。
    private func clockScrollPath() -> [MenuBarMarquee.KaraokeFillPoint]? {
        guard let plan, let prepared, let pacing = plan.pacing else { return nil }
        let path: [MenuBarMarquee.KaraokeFillPoint]
        if let reading = plan.followPath {
            path = MenuBarMarquee.followScrollPath(
                reading: reading, windowWidth: plan.windowWidth, textWidth: prepared.textWidth)
        } else if plan.clockPaced, let start = pacedStart, start.belongs(toText: plan.text, line: plan.lineIndex) {
            path = MenuBarMarquee.pacedScrollPath(
                startMs: start.ms, pacing: pacing, maxOffset: prepared.textWidth - plan.windowWidth)
        } else {
            return nil
        }
        return path.isEmpty ? nil : path
    }

    /// 按存底时钟(重新)装滚动动画(路径见 `clockScrollPath`):偏移是播放位置的函数,所以它跟填色一样
    /// 挂在 karaokeClock 上,换句 / 对表 / 暂停都从这里重装。返回 false = 这一句不按时钟滚,调用方
    /// 回落到墙钟循环;此时**不碰**现有动画。
    ///
    /// 跟 restartAnimation 的墙钟循环那条同一个动画键:任一时刻内容层上只有一条滚动动画,
    /// clear() / clearLyricsKeepingIcon() 摘的也是它。播放中装从"此刻"到走完的剩余关键帧,
    /// fillMode=forwards 停在末端不循环(唱到哪滚到哪,唱完就该换句了);暂停 / 已走完 /
    /// 还没对表就静置在此刻该有的偏移上。
    @discardableResult
    private func applyFollowScroll() -> Bool {
        guard let path = clockScrollPath() else { return false }
        if restsAtStartWhenPaused, karaokeClock?.playing == false, pausedRestText != nil, pausedRestText == plan?.text {
            return true
        }
        pausedRestText = nil
        contentLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // 偏移量是"文字往左走多少",落到 position.x 上就是负的。
        func rest(at offset: CGFloat) {
            contentLayer.position = CGPoint(x: -offset, y: contentLayer.position.y)
            setEdgeFade(at: offset)
        }
        guard let clock = karaokeClock else {
            // 还没对表:停在开头。showFixedWidth 紧接着就会 force 对一次表,那时再装。
            rest(at: 0)
            return true
        }
        let nowMs = clock.positionMs()
        if clock.playing, clock.rate > 0,
           let frames = MenuBarMarquee.followScrollKeyframes(path: path, nowMs: nowMs,
                                                             rate: clock.rate) {
            // 模型值直接放终态(动画 fillMode=forwards 盖着;动画一旦被摘,这句也已唱完,
            // 终态正确)—— 跟 applyKaraokeFill 同一手法。
            rest(at: frames.widths.last ?? 0)
            let animation = CAKeyframeAnimation(keyPath: "position.x")
            animation.values = frames.widths.map { NSNumber(value: Double(-$0)) }
            animation.keyTimes = frames.keyTimes.map { NSNumber(value: $0) }
            animation.calculationMode = .linear
            animation.duration = frames.duration
            animation.beginTime = contentLayer.convertTime(CACurrentMediaTime(), from: nil)
            animation.isRemovedOnCompletion = false
            animation.fillMode = .forwards
            MenuBarAnimation.capped(animation, fps: MenuBarAnimation.scrollFPS)
            contentLayer.add(animation, forKey: Self.scrollAnimationKey)
            animateEdgeFade(offsets: frames.widths, matching: animation)
        } else if restsAtStartWhenPaused, !clock.playing,
                  case let offset = MenuBarMarquee.followScrollOffset(atMs: nowMs, path: path), offset > 0 {
            // 模型值放句首,一条延后起步的缓动盖着,延后的那一段停在滚到的地方。
            rest(at: 0)
            let ease = CAKeyframeAnimation(keyPath: "position.x")
            ease.values = [NSNumber(value: Double(-offset)), NSNumber(value: 0)]
            ease.keyTimes = [0, 1]
            ease.beginTime = contentLayer.convertTime(CACurrentMediaTime(), from: nil) + MarqueeMath.pausedRestDelay
            ease.duration = MarqueeMath.pausedRestDuration
            ease.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ease.fillMode = .backwards
            contentLayer.add(ease, forKey: Self.scrollAnimationKey)
            animateEdgeFade(offsets: [offset, 0], matching: ease)
            pausedRestText = plan?.text
        } else {
            rest(at: MenuBarMarquee.followScrollOffset(atMs: nowMs, path: path))
        }
        return true
    }

    // MARK: - 逐字染色

    /// 按当前 plan + 存底时钟(重新)装填色。所有出口都先摘旧动画:换句/暂停/对表重锚,
    /// 旧动画描述的都是过去那套时间轴。
    ///
    /// 两个裁剪层做**互补**运动(白边的理由见文件头注):fillClip 露出 [0, 边界],baseClip
    /// 露出 [边界, 句尾]。baseClip 的几何关系:anchorPoint 零 + position.x 与
    /// bounds.origin.x 同为边界值 —— frame 落在 [边界, 句尾],而 bounds 原点同步右移让
    /// 里面的 textLayer 在 contentLayer 坐标系里纹丝不动。
    ///
    /// 播放中:从"此刻"到这行唱完编成三条**共享 beginTime/keyTimes** 的 CAKeyframeAnimation
    /// (fillClip 的 bounds.size.width、baseClip 的 position.x 和 bounds),
    /// fillMode=forwards 停在全填,不循环 —— 一句只染一遍,染完保持,跟歌词语义一致。
    /// 暂停/时钟缺失/已唱完:静置在此刻该有的边界上(karaokeFillX)。
    /// 不染(开关关/无逐字/反白):fillClip 隐藏,baseClip 复位成全宽 —— 基础字永远经由
    /// baseClip 显示,这个复位是所有"不染"路径的必经出口。
    private func applyKaraokeFill() {
        fillClipLayer.removeAnimation(forKey: Self.fillAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.basePositionAnimationKey)
        baseClipLayer.removeAnimation(forKey: Self.baseBoundsAnimationKey)
        let textWidth = prepared?.textWidth ?? 0
        let height = prepared?.pointHeight ?? MenuBarMarqueeRenderer.lineHeight
        func baseRect(_ boundary: CGFloat) -> CGRect {
            CGRect(x: min(boundary, textWidth), y: 0,
                   width: max(0, textWidth - boundary), height: height)
        }
        func setBoundary(_ boundary: CGFloat) {
            fillClipLayer.bounds = CGRect(x: 0, y: 0, width: max(0, boundary), height: height)
            baseClipLayer.position = CGPoint(x: min(boundary, textWidth), y: 0)
            baseClipLayer.bounds = baseRect(boundary)
        }
        guard let plan, let path = plan.fillPath, !path.isEmpty,
              prepared != nil, !highlighted, let clock = karaokeClock else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillClipLayer.isHidden = true
            setBoundary(0)
            CATransaction.commit()
            return
        }
        let nowMs = clock.positionMs()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillClipLayer.isHidden = false
        if clock.playing, clock.rate > 0,
           let frames = MenuBarMarquee.karaokeFillKeyframes(path: path, nowMs: nowMs,
                                                            rate: clock.rate) {
            // 模型值直接放终态(动画 fillMode=forwards 盖着;动画一旦被摘,这行也已唱完,
            // 终态正确)。
            setBoundary(frames.widths.last ?? 0)
            let keyTimes = frames.keyTimes.map { NSNumber(value: $0) }
            // 三条动画显式共享同一个 beginTime:互补裁剪的两边要是差半帧,边界处会闪出
            // 一条双色缝或一条空缝。
            let start = fillClipLayer.convertTime(CACurrentMediaTime(), from: nil)
            func install(_ keyPath: String, _ values: [Any], on layer: CALayer, key: String) {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                animation.values = values
                animation.keyTimes = keyTimes
                animation.calculationMode = .linear
                animation.duration = frames.duration
                animation.beginTime = start
                animation.isRemovedOnCompletion = false
                animation.fillMode = .forwards
                MenuBarAnimation.capped(animation, fps: MenuBarAnimation.decorativeFPS)
                layer.add(animation, forKey: key)
            }
            install("bounds.size.width",
                    frames.widths.map { NSNumber(value: Double($0)) },
                    on: fillClipLayer, key: Self.fillAnimationKey)
            install("position.x",
                    frames.widths.map { NSNumber(value: Double(min($0, textWidth))) },
                    on: baseClipLayer, key: Self.basePositionAnimationKey)
            install("bounds",
                    frames.widths.map { NSValue(rect: baseRect($0)) },
                    on: baseClipLayer, key: Self.baseBoundsAnimationKey)
        } else {
            // 暂停 / 已唱完:静止停在此刻该有的边界。
            setBoundary(MenuBarMarquee.karaokeFillX(atMs: nowMs, path: path))
        }
        CATransaction.commit()
    }

    // MARK: - 前奏/间奏的三颗呼吸圆点

    /// 摆圆点。调用方(`rebuildImage`)负责套 CATransaction。
    ///
    /// 盒子就是那张**空白**文字长图的矩形(见 `MenuBarMarqueeRenderer.prepare` 对
    /// `gapDotsToken` 的分支)——静止落位、对齐方式、图标让位这些都由文字那条路算过了,
    /// 圆点贴着它画就天然落在对的地方。别把圆点挪去 `layout()` 里按 `geometry.lyrics`
    /// 自己摆一遍:那会绕开滚动/对齐那套坐标,短句靠边的设置对三点就失效了。
    private func layoutGapDots(boxWidth: CGFloat, boxHeight: CGFloat, color: CGColor) {
        guard let plan, plan.text == MenuBarMarqueeRenderer.gapDotsToken else {
            gapDotsHostLayer.isHidden = true
            return
        }
        let pointSize = MenuBarMarqueeRenderer
            .mainFont(for: plan.text, twoRows: plan.secondaryKind.showsSecondaryRow).pointSize
        let metrics = MenuBarMarqueeRenderer.gapDotsMetrics(fontSize: pointSize)
        gapDotsHostLayer.frame = CGRect(x: 0, y: 0, width: boxWidth, height: boxHeight)
        gapDotsHostLayer.isHidden = false
        let count = CGFloat(GapDotsCurve.dotCount)
        let span = count * metrics.dot + (count - 1) * metrics.spacing
        // 盒子比三颗点宽出的那一点是给呼吸留的余量(见 gapDotsWidth),居中摊到两侧。
        let left = ((boxWidth - span) / 2).rounded()
        let centerY = (boxHeight / 2).rounded()
        for (i, dot) in gapDotLayers.enumerated() {
            dot.bounds = CGRect(x: 0, y: 0, width: metrics.dot, height: metrics.dot)
            dot.cornerRadius = metrics.dot / 2
            dot.backgroundColor = color
            dot.position = CGPoint(x: left + CGFloat(i) * (metrics.dot + metrics.spacing) + metrics.dot / 2,
                                   y: centerY)
        }
    }

    private func removeGapDotsAnimations() {
        for dot in gapDotLayers {
            dot.removeAnimation(forKey: Self.gapDotsBreatheAnimationKey)
            dot.removeAnimation(forKey: Self.gapDotsOpacityAnimationKey)
        }
    }

    /// 装上三点的两条动画:整组同步的**呼吸**(缩放,无限循环)与逐颗的**点亮**(不透明度,
    /// 一次走完这段间奏)。跟这个文件里另外几条动画同一个哲学 —— 装好之后主线程一帧都不碰。
    ///
    /// 两条都从 `GapDotsCurve` 采样成关键帧,而不是用 CABasicAnimation 配缓动去"近似"那条
    /// 曲线:另外三个展示面是逐帧求值同一个函数的,近似一次就意味着同屏两处的节奏对不上。
    ///
    /// **相位要对齐播放位置**,不能让动画从周期起点开跑:菜单栏和悬浮歌词常常同屏,
    /// 各跑各的相位就是两组点各鼓各的。呼吸那条的 `beginTime` 因此往回挪"此刻在周期里
    /// 走了多少"。
    ///
    /// 暂停 / 没有时钟时只落静止值、不装动画 —— 位置冻住,三颗点就该跟着冻住。
    private func applyGapDots() {
        removeGapDotsAnimations()
        guard let plan, plan.text == MenuBarMarqueeRenderer.gapDotsToken else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let nowMs = karaokeClock?.positionMs() ?? plan.gapWindow?.startMs ?? 0
        // 拿不到间奏窗口时进度按 0(三颗点只呼吸、不推进点亮):占位判据(compactShowsPlaceholder)
        // 和间奏窗口是两条各自独立的口径,极短的那一拍可能只有前者成立。
        let progressNow = plan.gapWindow.map {
            GapDotsCurve.progress(posMs: nowMs, startMs: $0.startMs, endMs: $0.endMs)
        } ?? 0
        let breatheNow = GapDotsCurve.breathe(atMs: nowMs, reduceMotion: reduceMotion)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, dot) in gapDotLayers.enumerated() {
            dot.opacity = Float(GapDotsCurve.opacity(dot: i, progress: progressNow))
            dot.transform = CATransform3DMakeScale(breatheNow, breatheNow, 1)
        }
        CATransaction.commit()

        guard let clock = karaokeClock, clock.playing, clock.rate > 0 else { return }
        let samples = Self.gapDotsSampleCount
        let begin = gapDotsHostLayer.convertTime(CACurrentMediaTime(), from: nil)

        if !reduceMotion {
            let periodMs = GapDotsCurve.breathePeriodMs
            let duration = periodMs / 1000 / clock.rate
            let phase = Double(nowMs).truncatingRemainder(dividingBy: periodMs) / periodMs
            let breathe = CAKeyframeAnimation(keyPath: "transform.scale")
            breathe.values = (0...samples).map { k in
                NSNumber(value: GapDotsCurve.breathe(atMs: Int(periodMs * Double(k) / Double(samples))))
            }
            breathe.duration = duration
            breathe.calculationMode = .linear
            breathe.repeatCount = .infinity
            breathe.beginTime = begin - phase * duration
            breathe.isRemovedOnCompletion = false
            MenuBarAnimation.capped(breathe, fps: MenuBarAnimation.decorativeFPS)
            // 同一条动画对象 add 给三个图层没问题 —— CALayer.add 收的时候会自己拷一份。
            for dot in gapDotLayers { dot.add(breathe, forKey: Self.gapDotsBreatheAnimationKey) }
        }

        guard let window = plan.gapWindow, window.endMs > nowMs else { return }
        let remainMs = Double(window.endMs - nowMs)
        for (i, dot) in gapDotLayers.enumerated() {
            let lighting = CAKeyframeAnimation(keyPath: "opacity")
            lighting.values = (0...samples).map { k in
                let ms = nowMs + Int(remainMs * Double(k) / Double(samples))
                let p = GapDotsCurve.progress(posMs: ms, startMs: window.startMs, endMs: window.endMs)
                return NSNumber(value: GapDotsCurve.opacity(dot: i, progress: p))
            }
            lighting.duration = remainMs / 1000 / clock.rate
            lighting.calculationMode = .linear
            lighting.beginTime = begin
            // 走完停在最后一帧:间奏尾巴那一小段(窗口已满、还没切到下一句)不能闪回地板亮度。
            lighting.fillMode = .forwards
            lighting.isRemovedOnCompletion = false
            MenuBarAnimation.capped(lighting, fps: MenuBarAnimation.decorativeFPS)
            dot.add(lighting, forKey: Self.gapDotsOpacityAnimationKey)
        }
    }

    // MARK: - 整首歌的进度(歌词旁那枚图标)

    /// 按当前 plan + 存底时钟(重新)装进度填色。跟上面 `applyKaraokeFill` **逐条对称**,
    /// 只是两处换了:横向换成纵向(下→上,像水位),按词边界分段的关键帧换成
    /// **一条匀速动画**(整首歌的进度本来就是匀速的,不需要分段)。
    ///
    /// 两个裁剪层同样做**互补**运动 —— 文件头注那条"白边"的理由对图标同样成立:两张
    /// 同字形的图叠着画,边缘的半透明像素会让底下那张透出来,深色菜单栏上就镶一圈白晕。
    /// fillClip 露出 [底, 边界],baseClip 露出 [边界, 顶];baseClip 的几何关系 =
    /// anchorPoint 零 + position.y 与 bounds.origin.y 同为边界值,让里面的 iconBaseLayer
    /// 在 host 坐标系里纹丝不动。
    ///
    /// 播放中:一条从此刻到放完的线性动画,fillMode=forwards 停在满格、不循环。
    /// 暂停 / 曲长未知 / 菜单反白:静置(曲长未知就是 0,也就是整枚基础色,不假装有进度)。
    private func applyProgressFill() {
        iconFillClipLayer.removeAnimation(forKey: Self.iconFillAnimationKey)
        iconBaseClipLayer.removeAnimation(forKey: Self.iconBasePositionAnimationKey)
        iconBaseClipLayer.removeAnimation(forKey: Self.iconBaseBoundsAnimationKey)
        removeLiveIconMaskAnimations()
        guard let icon = preparedIcon else { return }
        let w = icon.base.size.width
        let h = icon.base.size.height
        let inset = icon.base.progressInset
        // 两对互补的裁剪:静态那对裁剪层,和律动那两份活体图标的蒙版。几何关系、动画逐条相同。
        let pairs = [(fill: iconFillClipLayer, base: iconBaseClipLayer),
                     (fill: liveIconFillMask, base: liveIconBaseMask)]
        func baseRect(_ boundary: CGFloat) -> CGRect {
            CGRect(x: 0, y: min(boundary, h), width: w, height: max(0, h - boundary))
        }
        func setBoundary(_ boundary: CGFloat) {
            for pair in pairs {
                pair.fill.bounds = CGRect(x: 0, y: 0, width: w, height: max(0, boundary))
                pair.base.position = CGPoint(x: 0, y: min(boundary, h))
                pair.base.bounds = baseRect(boundary)
            }
        }
        // 所有"不染"路径的必经出口:填色层隐掉、baseClip 复位成整枚 —— 基础图**永远**经由
        // baseClip 显示,漏了这一步就是"关掉进度之后图标只剩上半截"。律动那份同理:已唱色那份蒙版收成 0 高。
        guard !highlighted, let clock = progressClock, clock.durationMs > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            iconFillClipLayer.isHidden = true
            setBoundary(0)
            CATransaction.commit()
            return
        }
        let nowMs = clock.positionMs()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconFillClipLayer.isHidden = false
        if let ramp = MenuBarMarquee.progressFillRamp(
            positionMs: nowMs, durationMs: clock.durationMs,
            rate: clock.playing ? clock.rate : 0, fullLength: h - 2 * inset) {
            let from = inset + ramp.from, to = inset + ramp.to
            // 模型值直接放终态(动画 fillMode=forwards 盖着;动画一旦被摘,这首歌也已经
            // 放完了,终态正确)。
            setBoundary(to)
            func install(_ keyPath: String, from: Any, to: Any, on layer: CALayer, key: String, start: CFTimeInterval) {
                let animation = CABasicAnimation(keyPath: keyPath)
                animation.fromValue = from
                animation.toValue = to
                animation.duration = ramp.duration
                animation.beginTime = start
                // CABasicAnimation 默认曲线是 easeInEaseOut,**必须**显式给线性:这条
                // 动画一铺就是整首歌好几分钟,默认曲线会让进度开头爬得极慢、中间冲一下、
                // 结尾又慢下来 —— 那不是"进度条"。(逐字染色那三条是 CAKeyframeAnimation
                // 且显式设了 calculationMode = .linear,不吃这个默认值。)
                animation.timingFunction = CAMediaTimingFunction(name: .linear)
                animation.isRemovedOnCompletion = false
                animation.fillMode = .forwards
                MenuBarAnimation.capped(animation, fps: MenuBarAnimation.progressFPS)
                layer.add(animation, forKey: key)
            }
            for pair in pairs {
                // 每对的三条动画显式共享同一个 beginTime:互补裁剪的两边差半帧,边界处就会闪出一条
                // 双色缝或空缝(同逐字染色那三条)。蒙版挂在活体图标自己的图层上,时间按那一层换算。
                let start = pair.fill.convertTime(CACurrentMediaTime(), from: nil)
                install("bounds.size.height",
                        from: NSNumber(value: Double(from)),
                        to: NSNumber(value: Double(to)),
                        on: pair.fill, key: Self.iconFillAnimationKey, start: start)
                install("position.y",
                        from: NSNumber(value: Double(min(from, h))),
                        to: NSNumber(value: Double(min(to, h))),
                        on: pair.base, key: Self.iconBasePositionAnimationKey, start: start)
                install("bounds",
                        from: NSValue(rect: baseRect(from)),
                        to: NSValue(rect: baseRect(to)),
                        on: pair.base, key: Self.iconBaseBoundsAnimationKey, start: start)
            }
        } else {
            // 暂停 / 已放完:静止停在此刻该有的边界。
            setBoundary(inset + MenuBarMarquee.progressFillLength(
                positionMs: nowMs, durationMs: clock.durationMs, fullLength: h - 2 * inset))
        }
        CATransaction.commit()
    }

    private func removeLiveIconMaskAnimations() {
        liveIconFillMask.removeAnimation(forKey: Self.iconFillAnimationKey)
        liveIconBaseMask.removeAnimation(forKey: Self.iconBasePositionAnimationKey)
        liveIconBaseMask.removeAnimation(forKey: Self.iconBaseBoundsAnimationKey)
    }

    /// 律动那一态上场 / 退场(nil = 退场)。两份同一轮搭台,动画在这一轮的事务里一起提交、起点相同;
    /// 同款同大小再调是空操作,不打回相位起点。颜色跟静态那两张位图同两个(未唱色 / 已唱色),反白时 base 已是选中色。
    private func setLiveIcon(_ icon: IconBadge?, base: NSColor = .labelColor, fill: NSColor = .labelColor) {
        guard let icon else {
            guard liveIconActive else { return }
            liveIconActive = false
            liveIconBase.clear()
            liveIconFill.clear()
            return
        }
        liveIconActive = true
        liveIconBase.tintOverride = base
        liveIconFill.tintOverride = fill
        liveIconBase.present(style: icon.style, size: icon.size)
        liveIconFill.present(style: icon.style, size: icon.size)
    }
}
