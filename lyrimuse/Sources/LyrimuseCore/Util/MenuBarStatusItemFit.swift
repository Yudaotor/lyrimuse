import CoreGraphics

/// 状态栏那一格此刻在不在菜单栏上,被系统藏掉时歌词那一格收窄到多宽、还是只留图标,地方回来了怎么放宽。见 06 章决策 114、117、118。
///
/// 系统放不下一项时不报任何事件,按钮窗口照样存在、`occlusionState`、`isVisible` 照样报可见:要么被挪到屏幕外(落在主屏
/// 下沿外 `(0, -33)`、`screen` 为 nil),要么摆在菜单栏那一行却压在刘海后面。由 MenuBarAgent 排菜单栏的系统上还有第三种:
/// 窗口和辅助功能报的位置都在菜单栏上,画面上却没有它,系统在可见的那一串左边摆一颗「显示隐藏菜单栏项目」按钮,
/// 藏掉的项右缘对齐到这颗按钮的右缘、压在它底下。所以看窗口的 frame,读得到那颗按钮时再跟它比。
public enum MenuBarStatusItemFit {
    public enum Placement: String, Sendable {
        /// 窗口还没排好(高 0,冷启动头几秒),不下结论。
        case pending
        case onMenuBar
        /// 不在任何一块屏的菜单栏那一行里。
        case offScreen
        /// 在菜单栏那一行,内容压到了刘海。
        case underNotch
        /// 在菜单栏那一行,内容左缘在「显示隐藏菜单栏项目」按钮右缘的左边。
        case overflowed

        public var isHidden: Bool { self == .offScreen || self == .underNotch || self == .overflowed }
    }

    public struct Screen: Equatable, Sendable {
        public var frame: CGRect
        /// 刘海横跨的那一段(全局横坐标),没有刘海时 nil。
        public var notch: ClosedRange<CGFloat>?

        public init(frame: CGRect, notch: ClosedRange<CGFloat>?) {
            self.frame = frame
            self.notch = notch
        }
    }

    public enum Fallback: Equatable, Sendable {
        /// 整格(含歌词旁图标和余量)收窄到这个长度再建一次。
        case narrow(CGFloat)
        /// 不再显示歌词,只留图标。
        case iconOnly
    }

    /// 收窄过或只留图标时怎么放宽。
    public enum Widening: Equatable, Sendable {
        /// 撤掉上限,歌词那一格按「最大宽度」排。
        case uncap
        /// 上限放宽到这个长度。
        case cap(CGFloat)
    }

    /// 歌词格最窄多宽,跟「最大宽度」滑杆的下限相同。
    public static let minimumLyricsWidth: CGFloat = 80

    /// 状态栏项内容左缘离界线(「显示隐藏菜单栏项目」按钮右缘、刘海右沿、App 菜单右缘)至少留的距离。按钮右缘 864.5 时,
    /// 内容从 880 起放得下、从 875 起被藏掉。
    public static let edgeGap: CGFloat = 16
    /// 由 MenuBarAgent 排菜单栏的系统上,刘海右沿到「显示隐藏菜单栏项目」按钮右缘的距离(刘海 645.5～824.5,按钮 847～864.5):
    /// 有项被藏掉时这颗按钮占着这一截。
    public static let overflowButtonReserve: CGFloat = 40
    /// 放宽时上限至少多出这么多才重建一次,免得跟着几点的挪动反复重建。别家的项让出的宽度变了这么多才算邻居变了。
    public static let widenStep: CGFloat = 16
    /// 别家状态栏项每一项除了自己的宽,还要算上跟下一项之间的间距(本机辅助功能读数:系统那几组、LemonMonitor 两两隔 15～16pt)。
    public static let neighborSpacing: CGFloat = 16
    /// 按钮窗口的竖直中线离屏幕上沿不到这么多就算在菜单栏那一行上。窗口跟菜单栏中线对齐,中线离上沿约是菜单栏高的一半;
    /// 刘海屏缩放到最多空间时菜单栏 40pt 上下,留足余量。
    public static let menuBarRowDepth: CGFloat = 44

    /// 按钮窗口此刻落在哪。`length` 是状态栏项的长度(内容宽),窗口比它宽出系统留的两侧边距,判刘海只看内容那一段。
    /// `overflowButton`:「显示隐藏菜单栏项目」按钮的 frame(AppKit 坐标),没有这颗按钮或读不到时 nil;
    /// 不在同一块屏的菜单栏那一行上时不看它。
    public static func placement(window: CGRect, length: CGFloat, screens: [Screen], overflowButton: CGRect? = nil) -> Placement {
        guard window.height > 0, window.width > 0 else { return .pending }
        guard let screen = screens.first(where: { isOnMenuBarRow(window, of: $0.frame) }) else { return .offScreen }
        let content = contentRect(window: window, length: length)
        if let notch = screen.notch, content.minX < notch.upperBound, content.maxX > notch.lowerBound {
            return .underNotch
        }
        // 整颗在内容右边的按钮不是压着它的那一颗。
        if let button = overflowButton, isOnMenuBarRow(button, of: screen.frame),
           content.minX < button.maxX, button.minX < content.maxX {
            return .overflowed
        }
        return .onMenuBar
    }

    /// 窗口里真正画内容的那一段:窗口两侧多出来的边距平分。
    public static func contentRect(window: CGRect, length: CGFloat) -> CGRect {
        let inset = max(0, (window.width - length) / 2)
        return window.insetBy(dx: inset, dy: 0)
    }

    /// 竖直中线在这块屏上沿往下 `menuBarRowDepth` 以内、左右都在屏里,就是在它的菜单栏那一行上。
    /// 别按顶边贴着上沿判:状态栏窗口全机一个高度,摆到菜单栏更矮的那块屏上时上下各探出一截、顶边高出上沿,
    /// 那样判会把摆好的项当成屏外。见 06 章决策 118。
    static func isOnMenuBarRow(_ rect: CGRect, of screen: CGRect) -> Bool {
        rect.midY < screen.maxY && rect.midY > screen.maxY - menuBarRowDepth
            && rect.minX >= screen.minX - 1 && rect.maxX <= screen.maxX + 1
    }

    /// 内容摆在 `content` 这个位置时整格最多能多长:内容右缘(这一格往左长,右缘不动)减去左边的界线和 `edgeGap`。
    /// 界线是刘海右沿,没有刘海是前台 App 菜单的右缘(`menusMaxX`,读不到按屏幕左缘),由 MenuBarAgent 排菜单栏时
    /// (`reservesOverflowButton`)再让出「显示隐藏菜单栏项目」按钮要占的 `overflowButtonReserve`。
    /// 那颗按钮贴着可见的最左那一项摆,别拿它的右缘当界线:那样估出来跟现在一样长。
    /// 不在任何一块屏的菜单栏上时 nil。`neighbors` 是左边还得让给别家的宽度(`neighbors(itemsByOwner:…)`),再减掉它。
    public static func fittingLength(content: CGRect, screens: [Screen], menusMaxX: CGFloat?,
                                     reservesOverflowButton: Bool = false, neighbors: CGFloat = 0) -> CGFloat? {
        guard let screen = screen(of: content, in: screens) else { return nil }
        let base = screen.notch?.upperBound ?? menusMaxX ?? screen.frame.minX
        let limit = base + (reservesOverflowButton ? overflowButtonReserve : 0)
        return (content.maxX - limit - edgeGap - neighbors).rounded(.down)
    }

    /// 自己左边要让给别家状态栏项的宽度(每项宽加 `neighborSpacing`),以及这一次认出是哪几家。见 06 章决策 119。
    ///
    /// `itemsByOwner`:别家的状态栏项,按进程分(AppKit 全局坐标,不含自己)。只数跟自己在同一块屏的菜单栏上、
    /// 右缘不过自己右缘、左缘不在刘海右沿(没有刘海是屏幕左缘)以左的项。
    /// - 自己左边有「显示隐藏菜单栏项目」按钮时:收进按钮的那几家(右缘对齐按钮、压在它底下)不数,只数按钮右边的 ——
    ///   系统藏掉自己时也没收它们,自己变宽它们照样占着地方。`kept` 报这几家,调用方记下来。
    /// - 没有那颗按钮(此刻一项都没收)时看不出系统肯为自己收起谁:只数 `remembered`(上次有按钮时记下的那几家),
    ///   没记过是 0;`kept` 为 nil。
    public static func neighbors(itemsByOwner: [Int32: [CGRect]], content: CGRect, screens: [Screen],
                                 overflowButton: CGRect?, remembered: Set<Int32>?) -> (width: CGFloat, kept: Set<Int32>?) {
        guard let screen = screen(of: content, in: screens) else { return (0, nil) }
        let button = overflowButton.flatMap { isOnMenuBarRow($0, of: screen.frame) && $0.maxX <= content.maxX + 1 ? $0 : nil }
        let edge = screen.notch?.upperBound ?? screen.frame.minX
        let floor = max(edge, button?.maxX ?? edge) - 1
        func width(_ frames: [CGRect]) -> CGFloat {
            frames.filter { $0.width > 0 && isOnMenuBarRow($0, of: screen.frame) && $0.minX >= floor && $0.maxX <= content.maxX + 1 }
                .reduce(0) { $0 + $1.width + neighborSpacing }
        }
        guard button != nil else {
            return ((remembered ?? []).reduce(0) { $0 + width(itemsByOwner[$1] ?? []) }, nil)
        }
        var kept = Set<Int32>()
        var total: CGFloat = 0
        for (owner, frames) in itemsByOwner {
            let w = width(frames)
            guard w > 0 else { continue }
            kept.insert(owner)
            total += w
        }
        return (total, kept)
    }

    /// 别家的项让出的宽度跟上次比变了 `widenStep` 以上(有项退出、变窄、换了一批),放宽失败的记录不再作数。
    public static func neighborsChanged(_ now: CGFloat, since then: CGFloat) -> Bool {
        abs(now - then) >= widenStep
    }

    /// `rect` 在哪块屏的菜单栏那一行上,都不在时 nil。
    public static func screen(of rect: CGRect, in screens: [Screen]) -> Screen? {
        screens.first(where: { isOnMenuBarRow(rect, of: $0.frame) })
    }

    /// 歌词那一格被藏掉之后怎么退:还没收窄过、估得出的长度够放 `minimumLength` 又比现在短,就收窄到它;
    /// 估出来不比现在短(估长不可信:读不到别家的项,或系统另有原因藏它)就试整格减半。收窄过的那一格也被藏掉
    /// (估长偏大)再减半一次;减过半(`halvedBefore`)还藏掉、估不出或放不下,只留图标。减半不窄于 `minimumLength`,
    /// 它是歌词格 `minimumLyricsWidth` 加上歌词旁图标和余量的整格长度。
    public static func fallback(hiddenLength: CGFloat, fittingLength: CGFloat?, narrowedBefore: Bool, halvedBefore: Bool,
                                minimumLength: CGFloat) -> Fallback {
        if narrowedBefore {
            return halvedBefore ? .iconOnly : halved(hiddenLength, minimumLength: minimumLength)
        }
        guard let fittingLength else { return .iconOnly }
        if fittingLength >= hiddenLength { return halved(hiddenLength, minimumLength: minimumLength) }
        return fittingLength >= minimumLength ? .narrow(fittingLength) : .iconOnly
    }

    private static func halved(_ length: CGFloat, minimumLength: CGFloat) -> Fallback {
        let half = max(minimumLength, (length / 2).rounded(.down))
        return half < length ? .narrow(half) : .iconOnly
    }

    /// 收窄过(`cap`)或只留图标时,这一格停稳在菜单栏上,按此刻的位置估出还能放 `room`:放得下整格(`fullLength`,
    /// 「最大宽度」排满时的长度)就撤掉上限;放得下最窄的歌词格(`minimumLength`)又比现在多出 `widenStep` 就放宽到 `room`。
    /// 之前失败过的由调用方再按 `widenBlocked` 筛。
    public static func widening(room: CGFloat?, cap: CGFloat?, iconOnly: Bool, fullLength: CGFloat,
                                minimumLength: CGFloat) -> Widening? {
        guard iconOnly || cap != nil, let room else { return nil }
        if room >= fullLength { return .uncap }
        let shown = iconOnly ? 0 : cap ?? 0
        guard room >= minimumLength, room >= shown + widenStep else { return nil }
        return .cap(room)
    }

    /// 放宽这一下要排的整格长度:撤掉上限是整格,放宽到估长就是估长。
    public static func attemptLength(_ widening: Widening, fullLength: CGFloat) -> CGFloat {
        switch widening {
        case .uncap: return fullLength
        case .cap(let cap): return cap
        }
    }

    /// 同一块屏上 `failed` 那次(排的长度、当时的估长、扣的别家宽度)放不下,这一次先不试:要排的不比它短出
    /// `widenStep`、估长没比它多出 `widenStep`、别家让出的宽度也没变 `widenStep`。
    public static func widenBlocked(attempt: CGFloat, room: CGFloat, neighbors: CGFloat,
                                    failed: (length: CGFloat, room: CGFloat, neighbors: CGFloat)) -> Bool {
        attempt > failed.length - widenStep && room < failed.room + widenStep
            && !neighborsChanged(neighbors, since: failed.neighbors)
    }

    /// 同一块屏上同样的估长放宽失败第 `failures` 次之后,等多久按时间再试一次:头一次 1 分钟;
    /// 两次起 nil,不再按时间试,只等别家的项让出地方、换屏或改设置(见 06 章决策 119)。
    public static func widenRetryDelay(failures: Int) -> Double? {
        failures < 2 ? 60 : nil
    }

    /// 歌词那一格最终的长度:不短于调试撑宽(`debug/menubar-slot?min-width=`,0 = 不撑),不长于收窄后的上限。
    public static func slotLength(_ natural: CGFloat, debugMinimum: CGFloat, cap: CGFloat?) -> CGFloat {
        let widened = max(natural, debugMinimum)
        guard let cap else { return widened }
        return min(widened, cap)
    }

    /// 收窄后歌词格(不含歌词旁图标和余量)最多多宽,用来夹「最大宽度」:装不下的句子在收窄的格里滚。
    public static func lyricsWidth(maxWidth: CGFloat, cap: CGFloat?, reserved: CGFloat) -> CGFloat {
        guard let cap else { return maxWidth }
        return min(maxWidth, max(cap - reserved, minimumLyricsWidth))
    }
}
