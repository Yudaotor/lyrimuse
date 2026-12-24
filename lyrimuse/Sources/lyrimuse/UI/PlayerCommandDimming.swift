import LyrimuseCore

/// 各展示面的播放状态里管「上一首 / 下一首该不该画灰」的那两份:整排被拦下(`controlsWithheldReason`),或者播放器自己把这一条
/// 标成了不可用(`blockedCommands`,见 `PlaybackCoordinator.blockedCommands`)。
@MainActor
protocol PlayerCommandDimming {
    var controlsWithheldReason: String? { get }
    var blockedCommands: Set<PlayerCommand> { get }
}

extension PlayerCommandDimming {
    /// 这一颗键单独乘的不透明度。整排被拦下时那一层已经画灰,这里不再叠一次。`command` 为 nil 的键(播放 / 暂停)不看播放器的标记。
    func commandOpacity(_ command: PlayerCommand?) -> Double {
        guard controlsWithheldReason == nil, let command, blockedCommands.contains(command) else { return 1 }
        return PlaybackCoordinator.withheldControlOpacity
    }
}
