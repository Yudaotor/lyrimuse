import Foundation

/// 「顺序优先」的顺序表拿去比「改过默认值没有」之前先过这里。
///
/// 顺序表存过盘之后,新版本加的源补在末尾(14 章决策 40),落在「播放器自带歌词」后面,而默认顺序里「播放器自带歌词」永远最后。
/// 直接比的话,没动过顺序的老用户每加一个源就全被记成改过。见 14 章决策 392。
public enum TelemetryLyricsOrder {
    /// 顺序表里「播放器自带歌词」那一项(App `LyricsPriorityEntry.playerLocalRawValue`,selftest 核对)。
    public static let playerLocal = "player_local"
    /// 「播放器自带歌词」进顺序表时就有的源:它们排到它后面只能是用户拖的。之后加的源不用登记。
    static let sourcesBeforePlayerLocal: Set<String> = [
        "kugou", "netease", "qq", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic", "soda", "vibe", "genie",
    ]

    /// 没动过的顺序换成 `defaultOrder`,动过的原样返回。没动过 = 「播放器自带歌词」前后两段各自都是默认的先后,
    /// 而且后面那段只有后来加的源。用户自己把「播放器自带歌词」拖到最后加的那几个源前面,结果跟补在末尾的一样,也当成没动过。
    public static func comparable(_ order: [String], defaultOrder: [String]) -> [String] {
        guard Set(order) == Set(defaultOrder), order.count == defaultOrder.count,
              let split = order.firstIndex(of: playerLocal) else { return order }
        let before = Array(order[..<split]), after = Array(order[(split + 1)...])
        let inDefaultOrder = { (part: [String]) in part == defaultOrder.filter(Set(part).contains) }
        let untouched = inDefaultOrder(before) && inDefaultOrder(after) && sourcesBeforePlayerLocal.isDisjoint(with: after)
        return untouched ? defaultOrder : order
    }
}
