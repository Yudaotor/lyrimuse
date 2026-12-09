import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 自适应宽度模式下,槽宽在**同一首歌内基本只涨不缩**:小幅回缩吸收掉,换歌重置。
///
/// **为什么要它。** 自适应模式的槽宽跟着每一句的文字宽走,而 macOS 26 的菜单栏只在项**出生
/// 那一刻**给邻居排位 —— 所以每一次槽宽变化都是一次整项重建,左边所有图标跟着挪一次
/// (见 `MenuBarStatusItem.present` 头注)。光靠"少改几次"(6pt 死区、活不过静默窗的行不改几何、
/// 3 秒节流)不够:实测 25 分钟仍有 94 次放行,平均 **16 秒一次**,而且方向来回摆,三秒内
/// `106.1 → 113.1 → 106.1` 一个来回最刺眼。
///
/// 一首歌之内不缩,于是:
///   · 「缩了又扩」的乒乓没有了;
///   · 重建只发生在"出现了比之前都长的句子"那几次,而且**永远同一个方向**;
///   · 暂停 / 间隙 / 假暂停期间目标宽度 ≤ 已达最大值,`needsRebuild` 恒假 → 零重建。
/// 句长差异大的歌里几乎每一次回缩都越过下面的收缩容差、照缩,重建会回到每 2.8s 一次 —— 这是在
/// "不空"和"不晃"之间选了**不空**(见 06 章「宽度模式与占位」)。
///
/// **不能"同曲内一律不缩"**,必须留收缩容差:一旦某一句把槽顶到「最大宽度」(默认 250pt),
/// 一律不缩就让它**整首歌都顶满**,短句的时候槽里空一大片。所以只吸收**小幅回缩**:要治的本来就是
/// "小幅来回摆"(实测 7pt、17pt 两种),而不是"内容真的短了很多"。超过 `shrinkTolerance` 的收缩
/// 照缩(连着窄够了才缩,见下面「撑宽之后不急着缩」)—— 那时候占着不放纯属浪费,用户一眼就看得见。
///
/// 容差取**绝对值**不取百分比:用户感知的是"菜单栏被占了多少",那是绝对量;
/// 30pt ≈ 两个汉字,比它小的空隙肉眼基本看不出来,而它换掉的是一次整项重建 + 邻居重排。
///
/// **换歌才重置,不是换行**。拿 `trackKey`(歌名+歌手)判:同一首歌内任何时候都不缩,
/// 包括间奏、暂停回来、「♪ 歌名」占位。换歌那一次缩窄是预期内的 —— 边界上本来就该变。
/// 只管**自适应**模式。固定宽度模式的槽宽本来就是常量,轮不到这里。
///
/// **撑宽之后不急着缩**:比地板窄过收缩容差的句子要连着 `shrinkAfterLines` 句、或者连着窄满
/// `shrinkAfterSeconds` 秒才缩回;中间夹一句用得上这个宽度的(差不到容差)就重新数。要滚的长句
/// (`.fixed`)同样记进地板。离群长句和整首的起步宽度交替出现时,槽停在撑宽后的宽度,不再一涨一缩。
/// 见 06 章决策 126。
///
/// **缩回之前往后看**(`aheadPeak`):窄够了要缩的那一刻,往后 `MenuBarSlotPolicy.lookaheadSecs` 秒里还有句子
/// 用得上当前槽宽(差不到容差)就不缩、重新数;副歌长句隔十几秒就回来的歌不再缩一次、撑一次。缩回要等菜单栏
/// 那头真会为它改槽宽的一句(`MenuBarSlotPolicy.skipsResize` 不跳过)才落定,往后看也在那一刻看。
/// 换歌重置时起步宽度同样取这段里最宽的那句。见 06 章决策 127。
///
/// **换歌时歌词还在路上**(`holdsForPendingLyrics`):地板先不重置,调用方保持原来的歌词槽,
/// 等歌词出来按真实宽度只建一次。
public struct MenuBarSlotFloor: Sendable, Equatable {
    private var trackKey: String?
    private var floor: CGFloat = 0
    /// 这一串比地板窄过容差的句子(按句数,同一句反复求值只算一次)和它开始的时刻。
    private var narrowLines: Set<String> = []
    private var narrowSince: Date?
    /// 已经窄够了、但这一句缩不下去(菜单栏那头不会为它改槽宽),等下一句再定。
    private var shrinkDeferred = false
    /// 正在为哪首新歌等歌词、从什么时候开始等。
    private var holdKey: String?
    private var holdBegan: Date?

    public init() {}

    /// 比这个数还小的回缩才吸收;超过它说明内容是真的短了,照缩。理由见类型头注。
    public static let shrinkTolerance: CGFloat = 30

    /// 窄过容差的句子连着几句才缩回。
    public static let shrinkAfterLines = 2

    /// 窄过容差连着多少秒才缩回(一句很长时不必等到下一句)。调用方要在这个时刻自己醒一次(`nextDecisionAt`)。
    public static let shrinkAfterSeconds: TimeInterval = 10

    /// 换歌后为新歌的歌词最多等多久:歌词一般 3~4 秒出来;过了这个时长还没出来(引擎没跑、断网)就按占位宽度建。
    public static let pendingLyricsHoldSecs: TimeInterval = 10

    /// 这一句想要 `target` 这么宽,实际给多宽。
    ///
    /// `trackKey` 变了就把地板重置成 `max(target, aheadPeak)`(新歌按它自己的句子定宽,不继承上一首的);
    /// 没变就取 `max(地板, target)`;回缩超过 `shrinkTolerance` 的,连着 `shrinkAfterLines` 句(`lineKey` 不同才算
    /// 新的一句)或连着 `shrinkAfterSeconds` 秒才缩到这一句的宽。
    ///
    /// `aheadPeak`:往后 `MenuBarSlotPolicy.lookaheadSecs` 秒里最宽那句要的槽宽(同 `target` 的口径),nil = 不往后看。
    /// `dwellSeconds` / `quietSecs`:这一句显示多久、菜单栏的重建静默窗,同 `MenuBarSlotPolicy.skipsResize`;
    /// 这一句菜单栏那头不会为它改槽宽时先不缩,等下一句。
    public mutating func width(target: CGFloat, trackKey: String, lineKey: String, now: Date,
                               aheadPeak: CGFloat? = nil, dwellSeconds: Double? = nil, quietSecs: Double = 0) -> CGFloat {
        holdKey = nil
        holdBegan = nil
        if trackKey != self.trackKey {
            self.trackKey = trackKey
            floor = max(target, aheadPeak ?? 0)
            resetNarrow()
            didResetOnLastCall = true
            return floor
        }
        didResetOnLastCall = false
        if target >= floor {
            floor = target                              // 更宽:涨
            resetNarrow()
        } else if floor - target <= Self.shrinkTolerance {
            resetNarrow()                               // 小幅回缩:保持,这一句还用得上这个宽度
        } else {
            let since = narrowSince ?? now              // 明显变窄:连着窄够了才缩
            narrowSince = since
            narrowLines.insert(lineKey)
            if narrowLines.count >= Self.shrinkAfterLines
                || now.timeIntervalSince(since) >= Self.shrinkAfterSeconds {
                if MenuBarSlotPolicy.skipsResize(currentLength: floor, targetLength: target,
                                                 dwellSeconds: dwellSeconds, quietSecs: quietSecs) {
                    shrinkDeferred = true                   // 这一句缩不下去:地板先不动,等下一句
                } else if let aheadPeak, floor - aheadPeak <= Self.shrinkTolerance {
                    resetNarrow()                           // 后面不远还有用得上这个宽度的句子:不缩,重新数
                } else {
                    floor = target
                    resetNarrow()
                }
            }
        }
        return floor
    }

    private mutating func resetNarrow() {
        narrowLines = []
        narrowSince = nil
        shrinkDeferred = false
    }

    /// 换歌后新歌的歌词还在路上(`waiting`,判据见 `MenuBarSlotPolicy.waitsForLyrics`)时返回 true:
    /// 调用方保持原来的歌词槽、不调 `width`,地板也就不重置。同一首歌、不在等、或已经等满
    /// `pendingLyricsHoldSecs` 时返回 false,调用方照常走 `width`。
    public mutating func holdsForPendingLyrics(trackKey: String, waiting: Bool, now: Date) -> Bool {
        guard waiting, self.trackKey != nil, trackKey != self.trackKey else {
            holdKey = nil
            holdBegan = nil
            return false
        }
        if holdKey != trackKey {
            holdKey = trackKey
            holdBegan = now
        }
        return now.timeIntervalSince(holdBegan ?? now) < Self.pendingLyricsHoldSecs
    }

    /// 地板下一次可能自己改主意的时刻:窄句连着满 `shrinkAfterSeconds`、或者等歌词等满 `pendingLyricsHoldSecs`。
    /// 那一刻不一定有别的变化触发重算,调用方按它自己醒一次;nil = 不用醒。缩回在等下一句时不报
    /// (那一刻已经过了,报出来调用方会一直醒)。
    public var nextDecisionAt: Date? {
        let shrink = shrinkDeferred ? nil : narrowSince.map { $0.addingTimeInterval(Self.shrinkAfterSeconds) }
        let hold = holdBegan.map { $0.addingTimeInterval(Self.pendingLyricsHoldSecs) }
        switch (shrink, hold) {
        case let (a?, b?): return min(a, b)
        case let (a, b): return a ?? b
        }
    }

    /// 上一次调用是不是**换歌重置**了地板。
    ///
    /// 给调用方判「这一刻的目标还不作数」用:换歌那一瞬 `currentLineIndex` 已经清空、而 `currentLine`
    /// 还停在旧值,算出来的目标宽度是个过渡值,真实内容十几毫秒后才到;当场建的话第二次就撞进节流窗、
    /// 3 秒后才跳到位。重置这一刻跟「占位内容」是同一类东西:先别建,等落定窗。
    public private(set) var didResetOnLastCall = false

    /// 当前地板(给断言和诊断看;没定过是 0)。
    public var currentFloor: CGFloat { floor }
}
