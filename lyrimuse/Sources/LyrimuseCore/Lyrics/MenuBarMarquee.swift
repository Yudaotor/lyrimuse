import CoreGraphics
import Foundation
import LyrimuseCoreBase

// 菜单栏歌词的跑马灯取窗算法(加,点子来自 FlowX/Kadxy/FlowX——它的菜单栏
// 歌词超宽时会横向滚动,而不是像我们原来那样直接截断成"前 N 个字…")。
//
// 历史(~ 08-16):这里原来只有 scrollOffset 一个函数,因为那时菜单栏还是
// SwiftUI 的 MenuBarExtra —— 它 .menu 样式的 label **挂不住任何动画**(实测坐实 `.task`
// 从来不触发;后来用探针读出根因:MenuBarExtra 是把 label **快照成一张 NSImage** 塞进
// NSStatusBarButton.image 的,所以视图侧根本没有活的图层可动)。于是当时只能反过来做:
// 由模型层每帧算出"此刻该偏移多少"、换一张图,靠 @Published 驱动 label 重渲染。
//
// 菜单栏改成自建 NSStatusItem 之后,滚动交给 Core Animation 在渲染层插值,
// 主线程每句只干一次活 —— 见下面 scrollKeyframes 和 MenuBarScrollingLabel。
//
// 纯函数、无状态,selftest 直接覆盖。
public enum MenuBarMarquee {
    // 按像素连续平移:偏移由下面的 scrollOffset 算,取窗/截断由 MenuBarMarqueeRenderer
    // 按真实文字宽度做 —— 不能按字符数固定取窗,字符宽度差着一倍(中文 128pt vs
    // 英文 65pt 同为 10 个字),菜单栏项会跟着内容忽宽忽窄。

    // ---- 像素级滚动 ----
    //
    // 上面那个按字符取窗的版本实测"显得很卡顿",原因不是性能,是两件
    // 事叠在一起:
    //   1. 每 0.25 秒整体平移**一个字**,这是肉眼可辨的大跨度跳变,本质上就是 4fps 的动画;
    //   2. 窗口固定 maxChars 个**字符**,而字符的显示宽度并不相等(英文 'i' 和 'm' 差一倍、
    //      中文又比拉丁宽得多)。于是每跳一次,这段文字的像素宽度也跟着变 —— 菜单栏项宽度
    //      随之伸缩,把右边其它 App 的图标一起顶得左右晃。
    //
    // 所以改成:窗口宽度按**像素**钉死(菜单栏不再抖),文字在这个窗口里按像素连续平移
    // (真正的平滑)。渲染那一半必须落在 AppKit 那边(要测字宽、要画图),但"此刻该偏移多少"
    // 仍然是纯函数,留在这里给 selftest 覆盖。
    //
    // 一个完整周期跟按字符那版一致:先停 holdSeconds(开头最该看清)→ 匀速滚过 maxOffset →
    // 末尾再停 holdSeconds → 回到开头循环。
    //
    // 用「已过去的秒数」而不是「第几帧」当输入,是有意的:计时器回调会被主线程上别的活儿
    // (逐字高亮那套 60fps 的重绘)推迟,累加式计帧会把这些延迟原样变成忽快忽慢的滚动 ——
    // 那正是"卡顿"的另一半来源。按墙钟时间算,延迟只表现为丢帧,节奏始终是匀的。
    /// 首尾停留时长可以不一样 —— 见 pacing:知道这一句会显示多久时,尾部那一停几乎没有
    /// 价值(读到末尾之后就该换句了),把时间让给滚动本身。
    public static func scrollOffset(
        elapsed: Double, maxOffset: CGFloat, pointsPerSecond: CGFloat,
        headHoldSeconds: Double, tailHoldSeconds: Double
    ) -> CGFloat {
        // 装得下(maxOffset<=0)就不滚。速度非正是调用方算错了,同样退化成不滚,不要除零。
        guard maxOffset > 0, pointsPerSecond > 0 else { return 0 }
        let head = max(0, headHoldSeconds)
        let tail = max(0, tailHoldSeconds)
        let travel = Double(maxOffset / pointsPerSecond)
        let cycle = head + travel + tail
        // cycle 恒 > 0(travel > 0),不用防除零。
        var t = elapsed.truncatingRemainder(dividingBy: cycle)
        if t < 0 { t += cycle } // elapsed 传负数(时钟回拨)也不会跳到奇怪的位置
        if t < head { return 0 }
        if t < head + travel {
            // 夹一次上界:浮点乘法在末尾那一帧可能算出比 maxOffset 大一丁点,越界会露出
            // 右边的空白。
            return min(maxOffset, CGFloat(t - head) * pointsPerSecond)
        }
        return maxOffset
    }

    /// 首尾等长的便利写法(不知道这句会显示多久时就走它)。
    public static func scrollOffset(
        elapsed: Double, maxOffset: CGFloat, pointsPerSecond: CGFloat, holdSeconds: Double
    ) -> CGFloat {
        scrollOffset(elapsed: elapsed, maxOffset: maxOffset, pointsPerSecond: pointsPerSecond,
                     headHoldSeconds: holdSeconds, tailHoldSeconds: holdSeconds)
    }

    // ---- 同一段运动的**声明式**写法 ----
    //
    // 上面 scrollOffset 是"给我一个时刻,我告诉你此刻偏移多少",要有人每帧来问才动得起来。
    // 把菜单栏从 MenuBarExtra 换成原生 NSStatusItem 之后,滚动交给 Core Animation
    // 在渲染层插值(见 MenuBarScrollingLabel),而 CA 要的是另一种形状的输入:整个周期多长、
    // 在哪几个归一化时刻、各自停在哪个偏移量上。这个函数就是把同一段运动翻译成那个形状。
    //
    // 两者**必须**描述同一段运动 —— selftest 里直接拿这里的关键帧做线性插值,逐点跟
    // scrollOffset 对答案(见"菜单栏跑马灯:关键帧与逐帧采样必须描述同一段运动")。这样
    // 换驱动方式没有偷偷改变观感,而不是靠"我记得参数抄对了"。
    //
    // 保留 scrollOffset 不删:它是这段运动的可读定义,也是关键帧的验收标准。
    public struct ScrollKeyframes: Equatable, Sendable {
        /// 一个完整周期的秒数(停 → 滚 → 停)。CA 那边 repeatCount = .infinity。
        public let duration: Double
        /// 归一化时刻(0...1),跟 offsets 一一对应。
        public let keyTimes: [Double]
        /// 各时刻的偏移量(点,>= 0,越大表示文字越往左走)。
        public let offsets: [CGFloat]
    }

    /// nil = 这一句不用滚(装得下,或者调用方把速度算成了非正数)。
    public static func scrollKeyframes(
        maxOffset: CGFloat, pointsPerSecond: CGFloat,
        headHoldSeconds: Double, tailHoldSeconds: Double
    ) -> ScrollKeyframes? {
        guard maxOffset > 0, pointsPerSecond > 0 else { return nil }
        let head = max(0, headHoldSeconds)
        let tail = max(0, tailHoldSeconds)
        let travel = Double(maxOffset / pointsPerSecond)
        let cycle = head + travel + tail
        // travel > 0 保证 cycle > 0,不用防除零。
        return ScrollKeyframes(
            duration: cycle,
            keyTimes: [0, head / cycle, (head + travel) / cycle, 1],
            offsets: [0, 0, maxOffset, maxOffset]
        )
    }

    /// 首尾等长的便利写法。
    public static func scrollKeyframes(
        maxOffset: CGFloat, pointsPerSecond: CGFloat, holdSeconds: Double
    ) -> ScrollKeyframes? {
        scrollKeyframes(maxOffset: maxOffset, pointsPerSecond: pointsPerSecond,
                        headHoldSeconds: holdSeconds, tailHoldSeconds: holdSeconds)
    }

    // ---- 配速:让这一句在换到下一句**之前**滚完 ----
    //
    // 现象是:"一句歌词比较长的时候滚动太慢,还没滚到底就切到下一行了"。
    // 根因是速度一直写死成"每秒 4 个字",跟这一句实际会显示多久**完全脱钩** —— 句子越长,
    // 走完需要的时间越长,而它能显示的时间并不会跟着变长,于是越长的句子越看不到后半截。
    //
    // 现在按这一句的停留时长倒推速度:留出首尾停顿之后,剩下的时间正好把 maxOffset 走完。
    //
    // 三条约束:
    //   1. **只加速,不减速**。停留时间很长的句子仍按原来的每秒 4 个字走,走完就停在末尾 ——
    //      那是现有观感,没人抱怨,不动它。
    //   2. **有速度上限**。再快就成了一片糊影,读不到等于没显示。上限取每秒 12 个字
    //      (中文字幕公认的舒适上限附近,约为基准速度的 3 倍)。撞到上限仍然滚不完的极长句子
    //      就是滚不完 —— 这是**明知的取舍**:比起把字甩成残影,宁可少看几个字。
    //   3. **首尾停顿跟着句子时长缩,而且尾部先缩**。一句只显示 3 秒时,首尾各停 1.5 秒
    //      等于根本没滚。开头那一停优先保住 —— 一句歌词最该看清的就是开头;句尾那一停
    //      时间不够时先让路。
    // ( 句尾价值**不能**判成 0、让滚动恰好在换句那一刻走完 ——
    //      那样"一到最后一个字就马上到下一句了",末尾几个字根本
    //      来不及读。句尾按 tailReadSeconds 预留一段读完时间,滚动相应加速。)
    //   4. **开唱之前不滚**。单行展示面会在上一句唱完、本句还没开唱
    //      之前就把本句亮出来(提前量,见 CompactLyricLead.revealMs),那段时间里它是
    //      **没有染色**的。原来 head 只看 baseHoldSeconds(最多 1.5 秒),提前量一超过它,
    //      一句还没开唱的歌词就自己先滚了起来。
    //      现在 head 以提前量为下限(leadInSeconds),滚动永远从"开始染色"那一刻才起步。
    //      因为 travel 本来就是从 dwell 里扣掉 head 算的,抬高 head **自动**把不能滚的
    //      那段时间从行程里去掉了,不会重蹈那个"按偏大的 dwell 配速、
    //      长句只滚出开头一小截"的坑。
    public struct ScrollPacing: Equatable, Sendable {
        public let pointsPerSecond: CGFloat
        public let headHoldSeconds: Double
        public let tailHoldSeconds: Double

        public init(pointsPerSecond: CGFloat, headHoldSeconds: Double, tailHoldSeconds: Double) {
            self.pointsPerSecond = pointsPerSecond
            self.headHoldSeconds = headHoldSeconds
            self.tailHoldSeconds = tailHoldSeconds
        }
    }

    /// 基准速度:每秒 4 个字。换过两次驱动方式都没动过。
    public static let baseCharsPerSecond: CGFloat = 4
    /// 速度上限:每秒 12 个字。中文字幕的舒适阅读速度公认在每秒 9~12 字附近,再快就只是
    /// 一片糊影、读不到等于没显示。这是**故意**不为了"滚完"而突破的一道线。
    public static let maxCharsPerSecond: CGFloat = 12
    /// 开头那一停:最多这么久。
    public static let baseHoldSeconds: Double = 1.5
    /// 开头那一停最多占这一句时长的多少 —— 短句上 1.5 秒会把整句时间吃光。
    public static let headHoldMaxFraction: Double = 0.25
    /// 句尾那一停:滚完之后至少让末尾**在换句之前**可见这么久(现象是
    /// "一到最后一个字就马上到下一句了"——原来滚动被规划成恰好在换句那一刻走完,
    /// 句尾零停留)。为此滚动会相应加速,但仍不越过 maxCharsPerSecond。
    public static let tailReadSeconds: Double = 1.0
    /// 句尾那一停最多占这一句时长的多少 —— 短句给足 1 秒会挤掉滚动本身。
    public static let tailHoldMaxFraction: Double = 0.2
    /// 走完之后额外多停一会儿再回到开头。停留时长是**估**出来的(歌词时间轴校准、播放
    /// 位置外推都有误差),留这点余量,循环就永远不会赶在换句之前发生 —— 否则末尾那几个字
    /// 会闪一下跳回开头。
    public static let loopGuardSeconds: Double = 0.5

    // ---- 逐字染色:填色边界的声明式运动(加,"像酷狗菜单栏歌词") ----
    //
    // 跟上面滚动完全同一套哲学:把"填色边界此刻在哪个 x"编成一条 CA 关键帧,装好之后
    // 主线程一帧都不碰 —— 逐帧驱动那条路(20/30Hz 改遮罩宽度)正是被实测
    // 判死的驱动方式(帧间隔受主线程调度摆布),不重蹈。
    //
    // 输入拆成两半:词的时间轴(SyncedLyricWord,来自歌词引擎)在这里,词画出来的横向
    // 边界(要测字宽)只能在 AppKit 侧(MenuBarMarqueeRenderer.wordEndXs)——所以路径
    // 构造函数收测好的累计宽度数组,本身保持纯函数,selftest 直接覆盖。

    /// 填色边界路径上的一个点:播放到 ms 时,已染色区域的右边界应该在 x(点,内容坐标系,
    /// 0 = 整句长图的左缘)。点之间线性插值;词与词之间的时间空隙表现为一段平的保持。
    public struct KaraokeFillPoint: Equatable, Sendable {
        public let ms: Int
        public let x: CGFloat

        public init(ms: Int, x: CGFloat) {
            self.ms = ms
            self.x = x
        }
    }

    /// 把一行的逐字时间轴翻译成填色边界路径。
    /// - Parameter wordEndXs: 第 i 个词画完时的累计宽度(点)。必须按**前缀整段测宽**
    ///   (kerning 与最终渲染一致),跟 words 一一对应。
    /// 脏数据防御:时间戳乱序/重叠钳成严格递增(CA keyTimes 不许相等),x 钳成单调不减。
    public static func karaokeFillPath(
        words: [SyncedLyricWord], wordEndXs: [CGFloat]
    ) -> [KaraokeFillPoint] {
        guard !words.isEmpty, words.count == wordEndXs.count else { return [] }
        var points: [KaraokeFillPoint] = []
        points.reserveCapacity(words.count * 2)
        var prevMs = Int.min
        var prevX: CGFloat = 0
        func append(ms rawMs: Int, x rawX: CGFloat) {
            let ms = prevMs == Int.min ? rawMs : max(rawMs, prevMs + 1)
            let x = max(rawX, prevX)
            points.append(KaraokeFillPoint(ms: ms, x: x))
            prevMs = ms
            prevX = x
        }
        var startX: CGFloat = 0
        for (i, w) in words.enumerated() {
            // 词起点:边界停在上一个词的末端(词间空隙=平的保持段,由这两点自然构成)。
            append(ms: w.startMs, x: startX)
            append(ms: w.startMs + max(1, w.durationMs), x: wordEndXs[i])
            startX = wordEndXs[i]
        }
        return points
    }

    /// 播放到 ms 时填色边界在哪(线性插值;路径外两端取端点值)。
    /// 静态取值用(暂停/已唱完/装动画前的初值),动画期间由 CA 自己插值、不走这里。
    public static func karaokeFillX(atMs ms: Int, path: [KaraokeFillPoint]) -> CGFloat {
        guard let first = path.first, let last = path.last else { return 0 }
        if ms <= first.ms { return first.x }
        if ms >= last.ms { return last.x }
        for i in 1..<path.count where ms < path[i].ms {
            let a = path[i - 1], b = path[i]
            let t = Double(ms - a.ms) / Double(b.ms - a.ms) // b.ms > a.ms(构造时钳过)
            return a.x + CGFloat(t) * (b.x - a.x)
        }
        return last.x
    }

    /// 从"此刻"起、到这行唱完为止的剩余填色关键帧。
    public struct KaraokeFillFrames: Equatable, Sendable {
        /// 各时刻的边界 x(点),第一个值就是此刻的位置。
        public let widths: [CGFloat]
        /// 归一化时刻(0...1),严格递增,跟 widths 一一对应。
        public let keyTimes: [Double]
        /// 整段剩余动画的秒数(已按播放速率折算)。
        public let duration: Double
    }

    /// nil = 没有可动的余量:这行已经唱完(边界停在末端)、速率非正(暂停),或路径为空 ——
    /// 调用方直接静置在 karaokeFillX 的取值上。
    public static func karaokeFillKeyframes(
        path: [KaraokeFillPoint], nowMs: Int, rate: Double
    ) -> KaraokeFillFrames? {
        guard rate > 0, let last = path.last, nowMs < last.ms else { return nil }
        let total = Double(last.ms - nowMs)
        var widths: [CGFloat] = [karaokeFillX(atMs: nowMs, path: path)]
        var keyTimes: [Double] = [0]
        for p in path where p.ms > nowMs {
            widths.append(p.x)
            keyTimes.append(Double(p.ms - nowMs) / total)
        }
        return KaraokeFillFrames(widths: widths, keyTimes: keyTimes,
                                 duration: total / 1000 / rate)
    }

    /// - Parameter dwellSeconds: 这一句会显示多久。nil = 不知道(没有下一句的时间信息),
    ///   此时完全维持之前的行为(固定速度、首尾各停 1.5 秒)。
    /// - Parameter leadInSeconds: 这一句**出现之后、开唱之前**那段还没染色的提前量
    ///   (`CompactLyricLead.leadInMs`)。滚动不得在它走完之前起步 —— 见上面约束 4。
    ///   0(默认)= 出现即开唱,也就是之前的行为。
    public static func pacing(
        maxOffset: CGFloat, averageCharWidth: CGFloat, dwellSeconds: Double?,
        leadInSeconds: Double = 0
    ) -> ScrollPacing {
        // 兜一个正数下限:字宽算成 0 的话速度也会是 0,关键帧那边会当成"不滚"。
        let base = max(1, baseCharsPerSecond * averageCharWidth)
        // 提前量钳在 revealMs 以内:按构造它不可能更长(那是单行展示面亮出下一句的
        // 上限),真更长就是上游时钟/时间轴出了错 —— 而 head 是**死等**,不钳的话一次
        // 脏数据就能把跑马灯钉住不动。
        let lead = min(max(0, leadInSeconds), Double(CompactLyricLead.revealMs) / 1000)
        guard let dwell = dwellSeconds, dwell > 0, maxOffset > 0 else {
            return ScrollPacing(pointsPerSecond: base,
                                headHoldSeconds: max(baseHoldSeconds, lead),
                                tailHoldSeconds: baseHoldSeconds)
        }
        let cap = max(1, maxCharsPerSecond * averageCharWidth)
        // 两个端点:最慢(基准速度)和最快(上限速度)各要走多久。
        let travelAtBase = Double(maxOffset / base)
        let travelAtCap = Double(maxOffset / cap)

        // 开头那一停**按需让路**:时间够就给足,不够就一路让到 0 —— 让"看得到整句"优先于
        // "看清开头"。 首停**不能**按固定比例扣,那样长句会
        // 白白撞上速度上限、依然滚不完。
        // 提前量是硬下限,三个上限那一拨管不了它:那三个管的是"自愿多停一会儿",
        // 而提前量里根本**不允许**滚。也因此 headHoldMaxFraction 那道 25% 封顶在提前量
        // 很长的句子上会被穿过 —— 是对的:封顶防的是"短句被首停吃光时间",而提前量
        // 不是被吃掉的时间,它从一开始就不可用。
        let head = max(lead, min(baseHoldSeconds, dwell * headHoldMaxFraction,
                                 max(0, dwell - travelAtCap)))

        // 句尾也预留一段读完时间:原来 travel 直接吃满 dwell - head,滚动
        // 恰好在换句那一刻走完、末尾零停留,"一到最后一个字就马上到下一句"。时间不够时
        // 尾停**先于**首停让路 —— 首停关系到开头能不能读到,尾停只是末尾多看一眼。
        let tailReserve = min(tailReadSeconds, dwell * tailHoldMaxFraction,
                              max(0, dwell - head - travelAtCap))

        // 剩下的时间全部拿来走。够慢就慢(不比基准速度快,免得短句被无谓地甩快),
        // 不够就加速,但不越过上限。
        let travel = min(max(dwell - head - tailReserve, travelAtCap), travelAtBase)
        let pointsPerSecond = min(cap, max(base, maxOffset / CGFloat(travel)))

        // 走完之后一直停在末尾,直到这一句被换掉 —— 所以一句歌词**只滚一轮**,
        // 不会在时间充裕时反复从头再来(那样会显得很闹)。
        let tail = max(0, dwell - head - travel) + loopGuardSeconds
        return ScrollPacing(pointsPerSecond: pointsPerSecond,
                            headHoldSeconds: head, tailHoldSeconds: tail)
    }

    /// 没有逐字时间轴的一行按**显示时长**配速的滚动路径(时间 到 偏移),形状跟 `followScrollPath`
    /// 一样,静态取值 / 剩余关键帧直接复用 `karaokeFillX` / `karaokeFillKeyframes`。
    /// 三个点:开头停 `pacing.headHoldSeconds` → 匀速走到 `maxOffset` → 之后停在句尾(路径外取末值)。
    /// - Parameter startMs: 这一行开始显示的时刻(歌词时间轴毫秒,跟调用方喂的 nowMs 同一个基准)。
    /// - Parameter dwellMs: 这一行会显示多久;nil = 不知道,`pacing` 退回固定速度。
    /// 空数组 = 装得下,不用滚。
    public static func pacedScrollPath(
        startMs: Int, dwellMs: Int?, maxOffset: CGFloat, averageCharWidth: CGFloat
    ) -> [KaraokeFillPoint] {
        guard maxOffset > 0 else { return [] }
        let p = pacing(maxOffset: maxOffset, averageCharWidth: averageCharWidth,
                       dwellSeconds: dwellMs.map { Double($0) / 1000 })
        return pacedScrollPath(startMs: startMs, pacing: p, maxOffset: maxOffset)
    }

    /// 同上,配速已经算好(状态栏那一格按 `MenuBarMarqueeRenderer.presentation` 给的那份)。
    public static func pacedScrollPath(
        startMs: Int, pacing p: ScrollPacing, maxOffset: CGFloat
    ) -> [KaraokeFillPoint] {
        guard maxOffset > 0, p.pointsPerSecond > 0 else { return [] }
        let moveStart = startMs + max(1, Int((p.headHoldSeconds * 1000).rounded()))
        let travelMs = max(1, Int((Double(maxOffset / p.pointsPerSecond) * 1000).rounded()))
        return [KaraokeFillPoint(ms: startMs, x: 0),
                KaraokeFillPoint(ms: moveStart, x: 0),
                KaraokeFillPoint(ms: moveStart + travelMs, x: maxOffset)]
    }

    /// 按播放时钟配速那一句的起点(`pacedScrollPath` 的 `startMs`)记给了哪一句。按文字加这一句在展示面里的下标认:
    /// 同一句只换槽宽、重画都接着走;相邻两句文字相同(副歌重复)时下标不同,第二句要重记起点。
    /// `line` 为 nil = 调用方给不出下标,只按文字认。
    public struct PacedScrollStart: Equatable, Sendable {
        public let text: String
        public let line: Int?
        public let ms: Int

        public init(text: String, line: Int?, ms: Int) {
            self.text = text
            self.line = line
            self.ms = ms
        }

        public func belongs(toText text: String, line: Int?) -> Bool {
            self.text == text && self.line == line
        }
    }

    // MARK: - 跟唱滚动:有逐字时间轴时,滚动跟着正在唱的字走

    // 有逐字时间轴的句子,滚动跟着正在唱的字走。上面那套按 dwell 倒推速度的配速不知道这一句唱到哪儿,只能假设匀速,
    // 再拿首停 / 尾停 / 速度上限 / 提前量去补"开头要看清、末尾来得及读、不能甩成残影、开唱前别动"。知道此刻唱到
    // 哪个字时这些都不用补:
    //   * 开唱之前不滚:没唱到锚点之前偏移就是 0,不需要 leadInSeconds;
    //   * 句尾来不及读:最后几个字唱到时文本尾部已经在格子里,读者是跟着唱的;
    //   * 速度上限:跟唱速走,说唱段快是因为唱得快,不是滚得快;
    //   * 极长句滚不完:唱到哪滚到哪,不存在。
    // 没有逐字时间轴的句子(纯 LRC 的源)仍走上面的时间配速,两套按句切换、同一句不混。
    //
    // 两步纯函数:
    //   1. followReadingPath:词时间轴 → "阅读位置"随时间的折线(x = 正在唱的词的左缘)。
    //      不直接用 karaokeFillPath 那条填色边界:边界在词间空隙是平的保持段,滚动跟着它会
    //      "唱一个字动一下、词间停一下",英文歌词空隙长尤其明显。这里用词起点连线:从本词起唱到
    //      下词起唱之间匀速走过本词的宽度,空隙被吸收进运动里,整句连续不停顿,速度随唱速自然变化。
    //   2. followScrollPath:阅读位置 → 滚动偏移,offset = clamp(x − 锚点, 0, maxOffset)。
    //      钳位会让折线出现新的折点(穿过两道钳位的时刻),这里显式把它们补进路径,线性插值后逐点
    //      等于钳位函数 —— CA 那边仍然是 .linear,不用改驱动方式。
    // 两步都是"时间 → 值"的折线,跟填色边界同一形状,静态取值和剩余关键帧直接复用
    // karaokeFillX / karaokeFillKeyframes(见下面两个薄封装),不另写一份插值。

    /// 锚点:正在唱的字停在格子宽的这个比例处。取 0.45 让它略偏左 —— 右边留更多还没唱的字
    /// (跟唱时更需要看到接下来要唱什么,已经唱过的只留一小截当上下文)。要调手感先调它。
    public static let followAnchorFraction: CGFloat = 0.45

    /// 阅读位置路径:x = 正在唱的词的左缘(点,内容坐标系,0 = 整句长图的左缘),词间空隙被吸收。
    /// - Parameter wordEndXs: 同 karaokeFillPath,按**前缀整段测宽**,与 words 一一对应。
    /// 脏数据防御同 karaokeFillPath:时间钳严格递增,x 钳单调不减。
    public static func followReadingPath(
        words: [SyncedLyricWord], wordEndXs: [CGFloat]
    ) -> [KaraokeFillPoint] {
        guard !words.isEmpty, words.count == wordEndXs.count else { return [] }
        var points: [KaraokeFillPoint] = []
        points.reserveCapacity(words.count + 1)
        var prevMs = Int.min
        var prevX: CGFloat = 0
        func append(ms rawMs: Int, x rawX: CGFloat) {
            let ms = prevMs == Int.min ? rawMs : max(rawMs, prevMs + 1)
            let x = max(rawX, prevX)
            points.append(KaraokeFillPoint(ms: ms, x: x))
            prevMs = ms
            prevX = x
        }
        for (i, w) in words.enumerated() {
            // 本词起唱时,阅读位置在它的左缘 = 上一个词的末端。
            append(ms: w.startMs, x: i == 0 ? 0 : wordEndXs[i - 1])
        }
        // 最后一个词唱完,阅读位置到整句末端。
        if let last = words.last {
            append(ms: last.startMs + max(1, last.durationMs), x: wordEndXs[wordEndXs.count - 1])
        }
        return points
    }

    /// 阅读位置 → 滚动偏移路径(x 字段在这里装的是偏移量,>= 0,越大表示文字越往左走)。
    /// 空数组 = 这一句不用滚(装得下)或输入无效。
    /// - Parameter textWidth: 整句长图的点宽;maxOffset = textWidth − windowWidth。
    public static func followScrollPath(
        reading: [KaraokeFillPoint], windowWidth: CGFloat, textWidth: CGFloat,
        anchorFraction: CGFloat = followAnchorFraction
    ) -> [KaraokeFillPoint] {
        let maxOffset = textWidth - windowWidth
        guard windowWidth > 0, maxOffset > 0, !reading.isEmpty else { return [] }
        let anchor = windowWidth * min(1, max(0, anchorFraction))
        // 两道钳位对应的阅读位置:x 走到 lo 之前偏移是 0,过了 hi 之后停在 maxOffset。
        let lo = anchor
        let hi = anchor + maxOffset
        func offset(_ x: CGFloat) -> CGFloat { min(maxOffset, max(0, x - anchor)) }

        var raw: [KaraokeFillPoint] = []
        raw.reserveCapacity(reading.count + 2)
        for (i, p) in reading.enumerated() {
            raw.append(KaraokeFillPoint(ms: p.ms, x: offset(p.x)))
            guard i + 1 < reading.count else { break }
            let q = reading[i + 1]
            // 这一段穿过钳位就补一个折点(严格在段内部;正好落在端点上的由端点自己表达)。
            for bound in [lo, hi] where p.x < bound && bound < q.x {
                let t = Double((bound - p.x) / (q.x - p.x))
                let ms = Int((Double(p.ms) + t * Double(q.ms - p.ms)).rounded())
                raw.append(KaraokeFillPoint(ms: ms, x: offset(bound)))
            }
        }
        // 时间钳严格递增(补出来的折点四舍五入到毫秒后可能跟邻点撞上),再把同值连跑的
        // 中间点删掉(首尾各留一个,线性插值不变,关键帧更少)。
        var points: [KaraokeFillPoint] = []
        points.reserveCapacity(raw.count)
        var prevMs = Int.min
        for p in raw {
            let ms = prevMs == Int.min ? p.ms : max(p.ms, prevMs + 1)
            prevMs = ms
            let n = points.count
            if n >= 2, points[n - 1].x == p.x, points[n - 2].x == p.x {
                points[n - 1] = KaraokeFillPoint(ms: ms, x: p.x)
            } else {
                points.append(KaraokeFillPoint(ms: ms, x: p.x))
            }
        }
        return points
    }

    /// 此刻的滚动偏移(静态取值:暂停 / 已唱完 / 装动画前的初值用)。跟填色边界同一条插值。
    public static func followScrollOffset(atMs ms: Int, path: [KaraokeFillPoint]) -> CGFloat {
        karaokeFillX(atMs: ms, path: path)
    }

    /// 从"此刻"起到这句唱完的剩余滚动关键帧(`widths` 字段在这里装的是偏移量)。
    /// nil 的三种情况同 karaokeFillKeyframes:已到路径末端、速率非正、路径为空 —— 调用方
    /// 静置在 followScrollOffset 的取值上。
    public static func followScrollKeyframes(
        path: [KaraokeFillPoint], nowMs: Int, rate: Double
    ) -> KaraokeFillFrames? {
        karaokeFillKeyframes(path: path, nowMs: nowMs, rate: rate)
    }

    // MARK: - 滚动时两头淡出

    /// 滚到 `offset` 时两头各淡出几成(0 = 不淡,1 = 边缘全透明)。那一端外面还藏着多少字就淡多少,
    /// 藏满 `fade` 点到顶:停在句首时左端不淡、停在句尾时右端不淡,头一个字和最后一个字都看得清。
    public static func edgeFade(offset: CGFloat, maxOffset: CGFloat, fade: CGFloat) -> (leading: Double, trailing: Double) {
        guard fade > 0, maxOffset > 0 else { return (0, 0) }
        func share(_ hidden: CGFloat) -> Double { Double(min(1, max(0, hidden / fade))) }
        return (share(offset), share(maxOffset - offset))
    }

    /// 跟一条滚动动画同起同止的两头淡出关键帧。
    public struct EdgeFadeFrames: Equatable, Sendable {
        public let keyTimes: [Double]
        public let leading: [Double]
        public let trailing: [Double]
    }

    /// 由滚动关键帧(偏移、时刻)算出两头淡出的关键帧。淡出只在贴着两端的那 `fade` 点里变,
    /// 所以一段滚动穿过那两处时各补一个折点,两条动画之间的线性插值才逐刻对得上。
    public static func edgeFadeKeyframes(
        offsets: [CGFloat], keyTimes: [Double], maxOffset: CGFloat, fade: CGFloat
    ) -> EdgeFadeFrames {
        var times: [Double] = [], leading: [Double] = [], trailing: [Double] = []
        func add(_ time: Double, _ offset: CGFloat) {
            let share = edgeFade(offset: offset, maxOffset: maxOffset, fade: fade)
            times.append(time)
            leading.append(share.leading)
            trailing.append(share.trailing)
        }
        let count = min(offsets.count, keyTimes.count)
        for i in 0 ..< count {
            add(keyTimes[i], offsets[i])
            guard i + 1 < count else { break }
            let from = offsets[i], to = offsets[i + 1]
            let bends = [fade, maxOffset - fade].filter { min(from, to) < $0 && $0 < max(from, to) }
            for bend in Set(bends).sorted(by: { from < to ? $0 < $1 : $0 > $1 }) {
                add(keyTimes[i] + Double((bend - from) / (to - from)) * (keyTimes[i + 1] - keyTimes[i]), bend)
            }
        }
        return EdgeFadeFrames(keyTimes: times, leading: leading, trailing: trailing)
    }

    // MARK: - 整首歌的播放进度(菜单栏歌词旁那枚图标的染色)

    // "仿照酷狗菜单栏歌词:可以选择在最左侧或者最右侧展示软件图标,
    // 图标上会逐渐染色代表当前歌曲进度条"。
    //
    // 跟上面那套逐字染色**不是**一回事,别合并:
    //   * 逐字染色的进度来自**歌词时间轴**(词起止),范围是**这一句**,方向横向(跟着字走),
    //     而且只有带 YRC 的歌才有;
    //   * 这里的进度来自**播放位置 / 曲长**,范围是**整首歌**,方向纵向(用户从
    //     "左→右"和"下→上"里选的后者,像水位),任何歌都有 —— 连没歌词的都有,只是那时候
    //     菜单栏本来就不显示歌词、这枚图标也就不出现。
    // 两边唯一共享的是"边界怎么装成 CA 动画"这个形状;共用的那点手法在
    // MenuBarScrollingLabel 的互补裁剪图层里,算法各写各的。
    //
    // 喂进来的位置**不含歌词时间轴偏移**:那个偏移把歌词往前/往后挪,歌本身放到哪儿
    // 没变。加上去的话用户把歌词调快 2 秒,进度也跟着虚报 2 秒(调用点
    // MenuBarStatusItem.syncProgressClock 有对照注释:染色那条**要**加、这条不加)。

    /// 此刻该填多长(0...fullLength)。曲长未知/非正、位置越界都夹住 —— 菜单栏上宁可画一个
    /// 空的或满的,也不要画出格子外面去。
    public static func progressFillLength(
        positionMs: Int, durationMs: Int, fullLength: CGFloat
    ) -> CGFloat {
        guard durationMs > 0, fullLength > 0 else { return 0 }
        let t = Double(positionMs) / Double(durationMs)
        return fullLength * CGFloat(min(1, max(0, t)))
    }

    /// 从此刻匀速涨到满的那一段。整首歌的进度是**匀速**的,一条线性动画就够,不像逐字
    /// 染色要按词边界分段成关键帧。
    public struct ProgressFillRamp: Equatable, Sendable {
        /// 起点长度(= 此刻的 `progressFillLength`)。
        public let from: CGFloat
        /// 终点长度(= fullLength,也就是放完)。
        public let to: CGFloat
        /// 走完剩下这段要几秒(已按播放速率折算)。
        public let duration: Double
    }

    /// nil = 没有可动的余量:暂停(rate <= 0)、曲长未知、或已经放到末尾 —— 调用方静置在
    /// `progressFillLength` 的取值上,别留一条跑不起来的动画。
    public static func progressFillRamp(
        positionMs: Int, durationMs: Int, rate: Double, fullLength: CGFloat
    ) -> ProgressFillRamp? {
        guard rate > 0, durationMs > 0, fullLength > 0, positionMs < durationMs else { return nil }
        let remainMs = Double(durationMs - max(0, positionMs))
        return ProgressFillRamp(
            from: progressFillLength(positionMs: positionMs, durationMs: durationMs,
                                     fullLength: fullLength),
            to: fullLength,
            duration: remainMs / 1000 / rate)
    }
}
