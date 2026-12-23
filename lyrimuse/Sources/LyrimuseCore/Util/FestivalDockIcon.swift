import Foundation

/// 节日里程序坞图标换成哪一张、什么时候设、什么时候还原(14 章决策 361)。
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

    public init() {}

    /// 此刻该是哪个节日(nil = 哪个都不是)。启动、跨天、唤醒、改时区或系统时间、调试深链都走这里,重复调无害。
    ///
    /// 没换过图标时绝不给 `.restore`:还原是把 `applicationIconImage` 设成 nil,设过一次,程序坞图标在本进程里就不再跟随
    /// 系统的图标样式(深色、着色)。
    /// 从一个节日直接到另一个时旧图留到新图读好,中间不闪原图标。
    public mutating func update(to festival: SeasonalEasterEgg.Festival?) -> Step {
        guard let festival, !unavailable.contains(festival) else {
            loading = nil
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
            return restoreIfShown()
        }
        guard loading == festival else { return .none }
        loading = nil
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
}
