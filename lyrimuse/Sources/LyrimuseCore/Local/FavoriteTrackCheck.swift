import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 写「喜欢」的结果。
public enum FavoriteWriteResult: Equatable, Sendable {
    /// 到了要的样子(本来就是也算)。
    case landed
    /// 按了没生效,或者没东西可按。
    case ignored
    /// 没按:在放的已经不是点的那首,或者按下去会动到别的歌。这一首的心照样显示。
    case skipped

    public init(landed: Bool) { self = landed ? .landed : .ignored }
}

/// 写「喜欢」之前核一遍:播放器此刻在放的还是不是点的时候屏上那一首。这些播放器的「喜欢」都是对「在放的那首」按一下,屏上换歌
/// 又比播放器晚零点几秒,不核会标到下一首上。拿那个播放器的系统会话当场问一次,不用轮询存下的那份(它跟屏上同一拍,核了等于没核)。
/// 系统会话自己比播放器晚的那一小段核不出来。见 07 章决策 244。
public enum FavoriteTrackCheck {
    /// 会话里的歌手不能拿来比的:汽水换歌后约 0.5 秒才补上歌手,酷狗有的版本把当前这句歌词放在歌手位。
    static func comparesTitleOnly(_ player: PlaybackPlayer) -> Bool { player == .soda || player == .kugou }

    /// `shown` 是点的时候屏上那一首播放器原样报的标签,没有就不核。歌手有一边是空的只比歌名。纯函数,selftest 覆盖。
    public static func matches(shown: PlaybackStateFile.Tags?, title: String?, artist: String?, player: PlaybackPlayer) -> Bool {
        guard let shown, !shown.title.isEmpty else { return true }
        guard let title, key(title) == key(shown.title) else { return false }
        let (now, then) = (key(artist ?? ""), key(shown.artist))
        return comparesTitleOnly(player) || now.isEmpty || then.isEmpty || now == then
    }

    /// 当场问系统会话。换歌空档里会话可能一时没有,隔一下再问一次;还是没有(辅助程序用不了)就退回轮询那份,不把「喜欢」整个挡掉。
    /// 会阻塞,别在主线程调。
    static func stillPlaying(_ shown: PlaybackStateFile.Tags?, player: PlaybackPlayer) -> Bool {
        guard let shown else { return true }
        let bundleID = player.bundleIdentifier
        for attempt in 0..<2 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.15) }
            guard let now = NowPlayingClientsProbe.snapshot(forBundleID: bundleID), now.title?.isEmpty == false else { continue }
            return matches(shown: shown, title: now.title, artist: now.artist, player: player)
        }
        guard let polled = MediaControlClient.currentNowPlayingIdentifiers(), polled.bundleID == bundleID else { return true }
        return matches(shown: shown, title: polled.title, artist: polled.artist, player: player)
    }

    private static func key(_ text: String) -> String { EnrichCacheKeys.looseKey(EnrichCacheKeys.cleanTag(text)) }
}
