import Foundation
import LyrimuseCoreBase

/// 请求自动化权限时,每家播放器那一行下面的提示:正在等系统对话框,或等超时了。引导页和设置页共用一份。
///
/// 一有结论(允许或拒绝,不管是请求自己等到的、轮询查到的,还是超时之后才回来的)两种提示都收掉;超时到点时已经有结论的
/// 不再摆超时提示。见 14 章决策 396。
public struct AutomationRequestNotes: Equatable, Sendable {
    public private(set) var requesting: Set<PlaybackPlayer> = []
    public private(set) var timedOut: Set<PlaybackPlayer> = []

    public init() {}

    public mutating func began(_ player: PlaybackPlayer) {
        requesting.insert(player)
        timedOut.remove(player)
    }

    /// 查到一次状态。还没定(`.undetermined`)的不动:用户可能还没点。
    public mutating func observed(_ player: PlaybackPlayer, _ grant: AutomationAlert.Grant) {
        guard grant != .undetermined else { return }
        requesting.remove(player)
        timedOut.remove(player)
    }

    /// 请求自己回来了(没有结论也算:目标没起来,系统没弹对话框)。
    public mutating func answered(_ player: PlaybackPlayer) {
        requesting.remove(player)
        timedOut.remove(player)
    }

    /// 请求等到点了。`requesting` 里已经没有它,说明等的时候别处已经查到结论。
    public mutating func gaveUp(_ player: PlaybackPlayer) {
        guard requesting.remove(player) != nil else { return }
        timedOut.insert(player)
    }
}
