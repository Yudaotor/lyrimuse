import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Spotify 放的播客单集(`spotify:episode:`):这一集是谁、多长、放多快。
///
/// 系统会话里单集没有歌手、专辑栏是节目名,视频单集的歌名还带着节目名后缀,所以屏上统一换成跟「播客」一样的写法:歌名 = 单集名,
/// 歌手 = 节目名,专辑空。单集 id 和这两个名字来自 Spotify 自己的脚本(`MediaControlClient.fetchSpotifySnapshot`),问不到脚本时来自
/// 它的通知。会话里只取时长和倍速:脚本给不了倍速,插播广告拉长的时长也以会话为准。
/// 有同步文字稿的单集逐词显示(引擎读 Spotify 自己下载到本机的那份,见 `ApplePodcastTranscripts`),没有的显示单集名、节目名、封面和进度。
/// 都按有声内容处理:不记收听、不搜歌词、不推 Discord。见 02 章决策 379。
///
/// 网页版的单集也记在这里(`webBundleID` 是浏览器会话报的 bundle id),由 `SpotifyWebEpisodeProbe` 从页面认出来。它的会话歌名就是单集名、
/// 歌手是发布者、专辑是节目名,时长和倍速会话都报,只换歌手和专辑两栏。见 02 章决策 383。
public enum SpotifyEpisodes {
    public struct Episode: Equatable, Sendable {
        public let id: String
        public let title: String
        public let show: String
        /// 见过的最短时长(秒)。开播那条通知报的是单集原来的长度,插播广告只会把后来报的拉长。
        public internal(set) var originalDuration: Double?
        /// 系统会话最近报的时长(秒),连插播广告一起算。
        public internal(set) var sessionDuration: Double?
        /// 系统会话在放时最近报的倍速。
        public internal(set) var rate: Double?
        /// 网页版:浏览器会话报的 bundle id;桌面版为 nil。
        public internal(set) var webBundleID: String?
        /// 网页版:会话歌手栏里的发布者名。
        public internal(set) var webPublisher: String?

        /// 会话报的 bundle id。
        var bundleID: String { webBundleID ?? PlaybackPlayer.spotify.bundleIdentifier }

        /// 换成单集写法之后的曲目身份。
        public var trackKey: String { MediaControlSnapshot.trackKey(artist: show, title: title) }

        /// 文字稿的时间轴对得上这一次放的声音:会话时长没有比单集原来的长出一截。文字稿按不带插播广告的声音打时间,
        /// 长出来的部分插在哪儿不知道,对不上就不显示。
        ///
        /// 网页版放起来之后页面自己的时长也是连广告一起算的,原来的长度要另外读到(`noteWebOriginalDuration`),没读到就当对不上;
        /// 会话比原来短的(没登录时的试听片段)也对不上。
        public var timelineMatchesTranscript: Bool {
            if webBundleID != nil {
                guard let originalDuration, let sessionDuration else { return false }
                return abs(sessionDuration - originalDuration) <= SpotifyEpisodes.insertedAudioSlackSecs
            }
            guard let originalDuration, let sessionDuration else { return true }
            return sessionDuration - originalDuration <= SpotifyEpisodes.insertedAudioSlackSecs
        }
    }

    /// 会话时长比原来长出这么多以内算没有插播广告(同一集两边报的时长本来就差零点几秒)。
    public static let insertedAudioSlackSecs: Double = 1.5
    static let remembered = 8

    private struct State {
        /// 最近认出的几集,最后一个最新。
        var recent: [Episode] = []
        /// 此刻放的那一集;在放歌、广告时为 nil。
        var currentID: String?
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State())

    /// 单测用:清空记下的单集。
    public static func reset() { state.withLock { $0 = State() } }

    /// 单集 URI 里的 id;不是单集为 nil。
    public static func episodeID(ofURI uri: String) -> String? {
        let uri = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "spotify:episode:"
        guard uri.hasPrefix(prefix), uri.count > prefix.count else { return nil }
        return String(uri.dropFirst(prefix.count))
    }

    /// 记下此刻放的这一集。`durations` 是各处报的时长,取见过的最短的当原来的长度。
    @discardableResult
    public static func note(id: String, title: String, show: String, durations: [Double?]) -> Episode {
        state.withLock { s in
            let old = s.recent.first { $0.id == id && $0.webBundleID == nil }
            var episode = Episode(id: id, title: title, show: show.isEmpty ? old?.show ?? "" : show,
                                  originalDuration: old?.originalDuration, sessionDuration: old?.sessionDuration, rate: old?.rate)
            for duration in durations {
                guard let duration, duration.isFinite, duration > 0 else { continue }
                episode.originalDuration = min(episode.originalDuration ?? duration, duration)
            }
            store(episode, in: &s)
            s.currentID = id
            return episode
        }
    }

    /// 记下浏览器里放的这一集。`title` 用会话的歌名,`publisher` 是会话的歌手。
    @discardableResult
    public static func noteWeb(id: String, title: String, show: String, bundleID: String, publisher: String,
                               originalDuration: Double?, sessionDuration: Double?) -> Episode {
        state.withLock { s in
            let old = s.recent.first { $0.id == id && $0.webBundleID == bundleID }
            let episode = Episode(id: id, title: title, show: show.isEmpty ? publisher : show,
                                  originalDuration: originalDuration ?? old?.originalDuration,
                                  sessionDuration: sessionDuration ?? old?.sessionDuration,
                                  webBundleID: bundleID, webPublisher: publisher)
            store(episode, in: &s)
            return episode
        }
    }

    /// 网页版这一集原来的长度后来才读到。
    static func noteWebOriginalDuration(_ duration: Double, id: String, bundleID: String?) {
        state.withLock { s in
            guard bundleID != nil, let i = s.recent.firstIndex(where: { $0.id == id && $0.webBundleID == bundleID }) else { return }
            s.recent[i].originalDuration = duration
        }
    }

    /// 此刻放的不是单集了。
    public static func leave() { state.withLock { $0.currentID = nil } }

    /// 从系统会话那份里取这一集的时长和倍速。会话要没有歌手、歌名说的就是这一集才取:刚换到这一集时会话还是上一条的,
    /// 在 Spotify 里翻别的节目页时会话歌名是那一页的标题。倍速只在报着在放、不是 0 时取(开播头一两份报 0)。
    @discardableResult
    public static func noteSession(_ session: MediaControlSnapshot, forEpisode id: String) -> Episode? {
        state.withLock { s in
            guard var episode = s.recent.first(where: { $0.id == id && $0.webBundleID == nil }) else { return nil }
            guard session.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier, (session.artist ?? "").isEmpty,
                  names(session.title, episode: episode.title) else { return episode }
            if let duration = session.trackDuration {
                episode.sessionDuration = duration
                episode.originalDuration = min(episode.originalDuration ?? duration, duration)
            }
            if session.playing == true, let rate = session.playbackRate, rate > 0 { episode.rate = rate }
            store(episode, in: &s)
            return episode
        }
    }

    /// 屏上这一条是不是认出来的单集(按换过写法之后的单集名、节目名对)。
    public static func episode(bundleID: String?, title: String?, artist: String?) -> Episode? {
        guard let bundleID else { return nil }
        let key = MediaControlSnapshot.trackKey(artist: artist, title: title)
        return state.withLock { s in s.recent.last { $0.bundleID == bundleID && $0.trackKey == key } }
    }

    public static func episode(_ snapshot: MediaControlSnapshot?) -> Episode? {
        guard let snapshot else { return nil }
        return episode(bundleID: snapshot.bundleIdentifier, title: snapshot.title, artist: snapshot.artist)
    }

    /// 独立取回的封面载荷(歌手空、歌名是会话的写法)说的是不是此刻这一集:是的话按单集的身份算,跟快照对得上。
    /// 网页版的载荷歌手是发布者、歌名就是单集名,按这两样对。
    static func currentEpisode(bundleID: String?, rawArtist: String?, rawTitle: String?) -> Episode? {
        guard bundleID == PlaybackPlayer.spotify.bundleIdentifier else {
            guard let bundleID, let rawArtist, let rawTitle else { return nil }
            return state.withLock { s in
                s.recent.last { $0.webBundleID == bundleID && $0.webPublisher == rawArtist && $0.title == rawTitle }
            }
        }
        guard (rawArtist ?? "").isEmpty else { return nil }
        return state.withLock { s in
            s.recent.last { $0.id == s.currentID && $0.webBundleID == nil && names(rawTitle, episode: $0.title) }
        }
    }

    /// 这份会话是不是视频单集内嵌网页的那一份(歌名是「单集名 • 节目名」,不是单集名本身)。它带的图是内嵌浏览器的图标,不是节目封面,
    /// 所以取封面的两条路都不要它;这一集的封面由音频那份会话或 Spotify 脚本给的图床地址来。见 02 章决策 380。
    public static func isEmbeddedPageSession(bundleID: String?, rawArtist: String?, rawTitle: String?) -> Bool {
        guard let episode = currentEpisode(bundleID: bundleID, rawArtist: rawArtist, rawTitle: rawTitle) else { return false }
        return SpotifyNotificationHint.fold(rawTitle ?? "") != SpotifyNotificationHint.fold(episode.title)
    }

    /// 会话的歌名说的是这一集:就是单集名,或者视频单集的「单集名 • 节目名」。
    static func names(_ sessionTitle: String?, episode title: String) -> Bool {
        let session = SpotifyNotificationHint.fold(sessionTitle ?? ""), title = SpotifyNotificationHint.fold(title)
        guard !title.isEmpty else { return false }
        return session == title || session.hasPrefix(title + " • ")
    }

    /// 快照换成单集的写法:单集名、节目名、会话的时长和倍速;位置不动。
    public static func presented(_ snapshot: MediaControlSnapshot, as episode: Episode) -> MediaControlSnapshot {
        var out = snapshot.withTitle(episode.title).withArtist(episode.show).withAlbum("")
        if let duration = episode.sessionDuration, duration != out.duration { out = out.withDuration(duration) }
        if out.playing == true, let rate = episode.rate, rate != out.playbackRate, let elapsed = out.elapsedTime {
            out = out.withPlaybackRate(rate, elapsed: elapsed)
        }
        return out
    }

    private static func store(_ episode: Episode, in s: inout State) {
        s.recent.removeAll { $0.id == episode.id && $0.webBundleID == episode.webBundleID }
        s.recent.append(episode)
        if s.recent.count > remembered { s.recent.removeFirst(s.recent.count - remembered) }
    }
}
