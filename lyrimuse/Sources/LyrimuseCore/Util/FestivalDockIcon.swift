import Foundation

/// 节日里程序坞图标换成哪一张、什么时候设、什么时候还原(14 章决策 361),以及 App 里跟着换的那几处此刻画哪张(14 章决策 363)。
///
/// 只记状态、给出下一步,不碰界面:读图和设图标在 App 一侧(`Settings/FestivalDockIconController.swift`)。
/// 哪天是哪个节日由 `SeasonalEasterEgg.activeFestival` 判。
public struct FestivalDockIcon: Equatable, Sendable {
    /// App 一侧接下来要做的事。
    public enum Step: Equatable, Sendable {
        /// 什么都不做。
        case none
        /// 在后台读这个节日的图,读完调 `loaded`。
        case load(SeasonalEasterEgg.Festival)
        /// 把读好的这张设成程序坞图标。
        case show(SeasonalEasterEgg.Festival)
        /// 换回原图标。
        case restore
    }

    /// 程序坞此刻是哪个节日的图,nil 是原图标。
    public private(set) var shown: SeasonalEasterEgg.Festival?
    /// 正在后台读哪个节日的图。
    public private(set) var loading: SeasonalEasterEgg.Festival?
    /// 读不出图的节日,本进程里不再试。
    public private(set) var unavailable: Set<SeasonalEasterEgg.Festival> = []
    /// 本进程里头一次的结果定下来没有(图读好了、读不出来,或者本来就不在节日里)。
    private var settled = false

    public init() {}

    /// App 里跟着换的那几处(关于页、软件更新页、更新内容窗口、灵动岛空闲图标)此刻画什么。
    public enum InAppIcon: Equatable, Sendable {
        case original
        /// 启动后第一张节日图还没读好:那一格先空着,不先画原图标再换。
        case pending
        case festival(SeasonalEasterEgg.Festival)
    }

    /// 跟程序坞同一份状态。换节日、跨进节日时新图没读好,照旧画着手上那张。
    public var inAppIcon: InAppIcon {
        if let shown { return .festival(shown) }
        return loading != nil && !settled ? .pending : .original
    }

    /// 此刻该是哪个节日(nil = 哪个都不是)。启动、跨天、唤醒、改时区或系统时间、调试深链都走这里,重复调无害。
    ///
    /// 没换过图标时绝不给 `.restore`:还原是把 `applicationIconImage` 设成 nil,设过一次,程序坞图标在本进程里就不再跟随
    /// 系统的图标样式(深色、着色)。
    /// 从一个节日直接到另一个时旧图留到新图读好,中间不闪原图标。
    public mutating func update(to festival: SeasonalEasterEgg.Festival?) -> Step {
        guard let festival, !unavailable.contains(festival) else {
            loading = nil
            settled = true
            return restoreIfShown()
        }
        if festival == shown {
            loading = nil
            return .none
        }
        guard festival != loading else { return .none }
        loading = festival
        return .load(festival)
    }

    /// `festival` 的图读完了,`ok` 是读出来没有。读的期间节日又变了的,这份结果不用。
    public mutating func loaded(_ festival: SeasonalEasterEgg.Festival, ok: Bool) -> Step {
        guard ok else {
            unavailable.insert(festival)
            guard loading == festival else { return .none }
            loading = nil
            settled = true
            return restoreIfShown()
        }
        guard loading == festival else { return .none }
        loading = nil
        settled = true
        shown = festival
        return .show(festival)
    }

    /// 「在程序坞显示」从关变开:系统给的是一块新的程序坞图块,换过的图标要再设一次。没换过的不碰。
    public func dockTileAppeared() -> Step {
        shown.map(Step.show) ?? .none
    }

    private mutating func restoreIfShown() -> Step {
        guard shown != nil else { return .none }
        shown = nil
        return .restore
    }

    /// 随包图片的名字(`Contents/Resources/<名字>.png`,512 像素见方、透明底,自带投影)。
    /// 图由 `scripts/festival-dock-icons/render.sh` 画。
    public static func resourceName(for festival: SeasonalEasterEgg.Festival) -> String {
        "FestivalDockIcon-\(festival.rawValue)"
    }

    /// 圆角方块在原图标(`AppIcon.icns` 的 1024 画布)和节日图(程序坞网格的 1024 画布)里各多宽,两边都居中。
    /// selftest 拿图量着核对,换图标或改网格要同步改。
    public static let originalBodySide: Double = 1012
    public static let festivalBodySide: Double = 824

    /// 在边长 `side` 的一格里画节日图时,整张图该画多大(跟那一格同一个中心):圆角方块的边跟原图标落在同一位置,
    /// 多出来的一圈是投影和探出方块的配件,伸到格子外面。
    public static func inAppCanvasSide(forIconSide side: Double) -> Double {
        side * originalBodySide / festivalBodySide
    }

    /// 灵动岛那枚逐像素贴的位图:四边比 `pixelSide` 各多出整数个像素装下探出去的部分,居中贴上去才跟原图标一样对齐像素。
    public struct RasterLayout: Equatable, Sendable {
        /// 位图边长。
        public let canvas: Int
        /// 居中时节日图离位图各边多远,和它画多大。
        public let origin: Double
        public let side: Double
        /// 整张往下挪几个像素。元旦的派对帽比别的配件高,不挪会顶到灵动岛上沿;1pt 左右,圆角方块只低这么一点。
        public let drop: Int
    }

    public static func rasterLayout(pixelSide: Int, festival: SeasonalEasterEgg.Festival) -> RasterLayout {
        let side = inAppCanvasSide(forIconSide: Double(pixelSide))
        let margin = max(0, Int(((side - Double(pixelSide)) / 2).rounded(.up)))
        let canvas = pixelSide + 2 * margin
        let drop = festival == .newYear ? max(1, Int((Double(pixelSide) / 32).rounded())) : 0
        return RasterLayout(canvas: canvas, origin: (Double(canvas) - side) / 2, side: side, drop: drop)
    }
}
