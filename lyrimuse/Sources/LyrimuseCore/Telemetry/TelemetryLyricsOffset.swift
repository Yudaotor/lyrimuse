import Foundation
import LyrimuseCoreBase

/// 每日活动里按播放器记的歌词时间轴偏移(`lyrics_offsets`):播放器标签(同 `Telemetry.playerTag`)→ 键 → 首数。只有方向、幅度的分档和首数,
/// 不带歌名。键是 `songs`(这个播放器上当天显示过带时间轴歌词的首数),或 `<类>:<方向>:<幅度>`。名单跟 Worker 的 OFFSET_KINDS /
/// OFFSET_DIRECTIONS / OFFSET_MAGNITUDES 逐字一致,selftest telemetry 组核对。见 14 章决策 311。
public enum TelemetryLyricsOffset {
    /// 一首歌那一层(单曲 + 电台)按首记:`manual` 当天手调过、最后的值跟当天第一次放到时不同;`auto` 当天没改、沿用之前存下的值;
    /// `radio` 放电台时这首在这个台上那一档(手调、沿用都算)。基准那一层每个播放器当天最多一份:`player_base` 是给这个播放器单独设的,
    /// `global_base` 是跟随「全部播放器」那档。值为 0 的都不记。
    public static let kinds = ["manual", "auto", "radio", "player_base", "global_base"]
    /// 正数(歌词提前显示)记 `earlier`,负数记 `later`。
    public static let directions = ["earlier", "later"]
    /// 偏移绝对值的档:不到 0.3 秒、0.3~1 秒、1~3 秒、3 秒及以上。
    public static let magnitudes = ["lt0.3", "0.3-1", "1-3", "gt3"]
    public static let songsKey = "songs"
    /// 每天最多记几个播放器,多出来的不记;Worker 的 MAX_OFFSET_PLAYERS 一起改。
    public static let maxPlayers = 6

    /// 全部合法的键,顺序同 Worker 收的顺序。
    public static let keys: [String] = [songsKey] + kinds.flatMap { kind in
        directions.flatMap { direction in magnitudes.map { "\(kind):\(direction):\($0)" } }
    }

    public static func magnitude(ms: Int) -> String {
        switch abs(ms) {
        case ..<300: return "lt0.3"
        case ..<1000: return "0.3-1"
        case ..<3000: return "1-3"
        default: return "gt3"
        }
    }

    /// 某一类在 `ms` 下的键;0 为 nil。
    public static func key(kind: String, ms: Int) -> String? {
        guard ms != 0 else { return nil }
        return "\(kind):\(ms > 0 ? "earlier" : "later"):\(magnitude(ms: ms))"
    }

    /// 一首歌当天这一笔该记在哪个键:放电台的记 `radio`;手调过且最后的值跟当天第一次见到的不同记 `manual`;其余按此刻的值记 `auto`。
    /// 值为 0 不记。
    public static func songKey(firstMs: Int, currentMs: Int, touched: Bool, radio: Bool) -> String? {
        if radio { return key(kind: "radio", ms: currentMs) }
        return key(kind: touched && currentMs != firstMs ? "manual" : "auto", ms: currentMs)
    }

    /// 基准那一层的键:单独给这个播放器设过的记 `player_base`,否则记 `global_base`;值为 0 不记。
    public static func baseKey(ms: Int, playerBase: Bool) -> String? {
        key(kind: playerBase ? "player_base" : "global_base", ms: ms)
    }
}
