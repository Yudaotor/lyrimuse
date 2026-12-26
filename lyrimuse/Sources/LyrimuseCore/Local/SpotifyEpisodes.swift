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
    public enum TranscriptPlan: Equatable, Sendable {
        /// 时间轴对得上,照原样显示。
        case asIs
        /// 插了广告,由听声音的那一头(`TranscriptAlignment`)决定显示什么。
        case byEar(inserted: Double)
        /// 插了广告、没开「跟随声音」,不显示。
        case hidden
    }

    /// 屏上这一集插了广告,文字稿的时间对不上。
    public struct InsertedAds: Equatable, Sendable {
        /// 拿到过这一集的文字稿;为假时不知道有没有。
        public var transcriptFound: Bool
        /// 「跟随声音」开着。
        public var follows: Bool
        public init(transcriptFound: Bool, follows: Bool) {
            self.transcriptFound = transcriptFound
            self.follows = follows
        }
    }

    /// 歌词窗口里没有文字稿可显示时,「暂无文字稿」要不要换个说法、下面给什么入口。见 02 章决策 426。
    public enum MissingTranscriptAdvice: Equatable, Sendable {
        /// 只有标题。
        case none
        /// 桌面版:单集页上可能要点「转录」才下载,给那一页的地址。
        case openInSpotify(URL)
        /// 插了广告、没开「跟随声音」:说原因,指到那个开关。
        case followAudio(transcriptFound: Bool)
        /// 插了广告,这台机器没有「跟随声音」:说原因,没有入口。
        case cannotFollow
        /// 插了广告、已经开着「跟随声音」:只说原因。
        case adsInserted

        /// 标题说插了广告,不说「暂无文字稿」。
        public var saysAdsInserted: Bool {
            switch self {
            case .none, .openInSpotify: return false
            case .followAudio, .cannotFollow, .adsInserted: return true
            }
        }

        /// `ads` 为 nil 是没插广告或者不知道;`canFollow` 是这台机器有「跟随声音」;`page` 是桌面版单集页的地址。
        public static func resolve(aligning: Bool, ads: InsertedAds?, canFollow: Bool, page: URL?) -> Self {
            if aligning { return .none }
            guard let ads else { return page.map(Self.openInSpotify) ?? .none }
            if !ads.follows { return canFollow ? .followAudio(transcriptFound: ads.transcriptFound) : .cannotFollow }
            // 开着「跟随声音」还没有文字稿的,点了「转录」就能接着对时。
            return ads.transcriptFound ? .adsInserted : page.map(Self.openInSpotify) ?? .none
        }
    }

    public struct Episode: Equatable, Sendable {
        public let id: String
        public let title: String
        public let show: String
        /// 通知报过的最短时长(秒)。开播那条通知报的是单集原来的长度,插播广告只会把后来报的拉长;一条通知里单集 id 和时长是一起来的,
        /// 不会串到别的曲目上,所以留得住。
        var noticeDuration: Double?
        /// 见过这一集从头开播的那条通知:原长已经有准数,不用再拿文字稿的末尾猜。
        var sawStart = false
        /// 脚本最近一次报的时长(秒)。换曲那一下脚本、会话都可能带着上一条的时长,所以只留最近一次,下一次读数就盖掉,
        /// 别跟通知那份一样取见过的最短(见 02 章决策 386)。
        var scriptDuration: Double?
        /// 桌面版:客户端本机元数据里这一集原来的长度(秒),随文字稿一起由引擎读来。
        var cachedDuration: Double?
        /// 桌面版:文字稿最后一个词或最后一段音乐到哪(秒)。
        var transcriptEnd: Double?
        /// 引擎给过这一集的文字稿。
        var transcriptFound = false
        /// 网页版:页面里读到的单集原长。
        var webOriginalDuration: Double?
        /// 系统会话最近报的时长(秒),连插播广告一起算。
        public internal(set) var sessionDuration: Double?
        /// 桌面版:这一集从什么时候开始放的、会话报的时长从什么时候起没再变(`sessionSettled`)。
        var firstSeen: Date?
        var sessionSince: Date?
        /// 系统会话在放时最近报的倍速。
        public internal(set) var rate: Double?
        /// 网页版:浏览器会话报的 bundle id;桌面版为 nil。
        public internal(set) var webBundleID: String?
        /// 网页版:会话歌手栏里的发布者名。
        public internal(set) var webPublisher: String?

        /// 单集原来的长度(秒),不含插播广告。桌面版取通知、脚本、会话、本机元数据里最短的;元数据里没有、别处都跟会话一样长,
        /// 会话却比文字稿的末尾长出一大截(`unspokenTailSecs`)时,多半是放到一半才看到这一集、哪儿都没说过原长:拿文字稿的末尾顶上。
        public var originalDuration: Double? {
            if webBundleID != nil { return webOriginalDuration }
            guard let known = [noticeDuration, scriptDuration, sessionDuration, cachedDuration].compactMap({ $0 }).min() else { return nil }
            if cachedDuration == nil, !sawStart, let transcriptEnd, let sessionDuration,
               sessionDuration - known <= SpotifyEpisodes.insertedAudioSlackSecs,
               sessionDuration - transcriptEnd > SpotifyEpisodes.unspokenTailSecs { return transcriptEnd }
            return known
        }

        /// 有文字稿时怎么显示。`aligning` 是「跟随声音」开着。
        public func transcriptPlan(aligning: Bool) -> TranscriptPlan {
            if timelineMatchesTranscript { return .asIs }
            if aligning, let insertedSecs { return .byEar(inserted: insertedSecs) }
            return .hidden
        }

        /// 会话报的 bundle id。
        var bundleID: String { webBundleID ?? PlaybackPlayer.spotify.bundleIdentifier }

        /// 在桌面版里打开单集页的地址。网页版的、不知道 id 的没有。
        public var desktopLink: URL? { webBundleID == nil && !id.isEmpty ? URL(string: "spotify:episode:" + id) : nil }

        /// 会话比原长多出多少秒;没插广告、比原长还短、哪边没报时为 nil。
        public var insertedSecs: Double? {
            guard let originalDuration, let sessionDuration, sessionDuration - originalDuration > SpotifyEpisodes.insertedAudioSlackSecs else { return nil }
            return sessionDuration - originalDuration
        }

        /// 插了广告时的情况;没插、不知道原长时为 nil。
        public func insertedAds(follows: Bool) -> InsertedAds? {
            insertedSecs == nil ? nil : InsertedAds(transcriptFound: transcriptFound, follows: follows)
        }

        /// 桌面版会话报的时长稳下来没有。刚开播时会话先报单集原来的长度、不到一秒后才改成连广告一起算的,那一下别当成没插广告。
        /// 一直没报的等 `sessionSilenceSecs`,之后按没有会话处理。
        public func sessionSettled(now: Date = Date()) -> Bool {
            if webBundleID != nil { return true }
            if let sessionSince { return now.timeIntervalSince(sessionSince) >= SpotifyEpisodes.sessionSettleSecs }
            return firstSeen.map { now.timeIntervalSince($0) >= SpotifyEpisodes.sessionSilenceSecs } ?? true
        }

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

        /// 网页版还缺文字稿时要不要去页面里拿:对得上、或者还不知道原来多长的要;插了广告的只在要跟随声音(`aligning`)时要。
        func wantsWebTranscript(aligning: Bool) -> Bool {
            webBundleID != nil && (timelineMatchesTranscript || originalDuration == nil || (aligning && insertedSecs != nil))
        }
    }

    /// 会话时长比原来长出这么多以内算没有插播广告(同一集两边报的时长本来就差零点几秒)。跟对时那边是同一个数:
    /// 这里算插了广告、那边算没有插播,文字稿就两头都不显示。
    public static let insertedAudioSlackSecs: Double = TranscriptOffsetMap.edgeSlack
    /// 没插广告的单集,文字稿末尾之后最多还有这么久没话。量过的 17 集最长 10.9 秒,插了广告的 12 集最少多出 86 秒。
    public static let unspokenTailSecs: Double = 20
    static let sessionSettleSecs: Double = 1.5
    static let sessionSilenceSecs: Double = 5
    /// Spotify 的广告一条最长一分钟上下,长过这么多的不会是广告。
    static let longerThanAnyAdSecs: Double = 120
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

    /// 记下此刻放的这一集。`notice` 是说着这一集的那条通知报的时长,`noticeAtStart` 是它发在从头开播那一刻,`script` 是脚本
    /// 这一次报的;没有的一边传 nil。
    /// 认不出 id 的(`noteUnidentified`)共用空 id 这一格:单集名也一样才沿用上次记的节目名、时长和倍速。
    @discardableResult
    public static func note(id: String, title: String, show: String, notice: Double? = nil, noticeAtStart: Bool = false, script: Double? = nil,
                            now: Date = Date()) -> Episode {
        func usable(_ duration: Double?) -> Double? { duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        return state.withLock { s in
            let old = s.recent.first { $0.id == id && $0.webBundleID == nil && (!id.isEmpty || $0.title == title) }
            let episode = Episode(id: id, title: title, show: show.isEmpty ? old?.show ?? "" : show,
                                  noticeDuration: [old?.noticeDuration, usable(notice)].compactMap { $0 }.min(),
                                  sawStart: old?.sawStart == true || (noticeAtStart && usable(notice) != nil),
                                  scriptDuration: usable(script) ?? old?.scriptDuration,
                                  cachedDuration: old?.cachedDuration, transcriptEnd: old?.transcriptEnd,
                                  transcriptFound: old?.transcriptFound ?? false,
                                  sessionDuration: old?.sessionDuration,
                                  firstSeen: s.currentID == id ? old?.firstSeen ?? now : now,
                                  sessionSince: s.currentID == id ? old?.sessionSince : nil, rate: old?.rate)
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
                                  transcriptFound: old?.transcriptFound ?? false,
                                  webOriginalDuration: originalDuration ?? old?.webOriginalDuration,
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
            s.recent[i].webOriginalDuration = duration
        }
    }

    /// 桌面版:引擎给的文字稿里带着的原长和文字稿末尾。记下后返回更新过的那一集;不认识这一集为 nil。
    public static func noteTranscript(_ transcript: ApplePodcastTranscripts.Transcript, forEpisode id: String) -> Episode? {
        state.withLock { s in
            guard !id.isEmpty, transcript.episode == id,
                  let i = s.recent.firstIndex(where: { $0.id == id && $0.webBundleID == nil }) else { return nil }
            s.recent[i].cachedDuration = transcript.originalDuration ?? s.recent[i].cachedDuration
            s.recent[i].transcriptEnd = transcript.end ?? s.recent[i].transcriptEnd
            s.recent[i].transcriptFound = true
            return s.recent[i]
        }
    }

    /// 只记引擎给过这一集的文字稿了,桌面版、网页版都算。
    static func noteTranscriptFound(_ episode: Episode) {
        state.withLock { s in
            guard let i = s.recent.firstIndex(where: { $0.id == episode.id && $0.webBundleID == episode.webBundleID }) else { return }
            s.recent[i].transcriptFound = true
        }
    }

    /// 此刻放的不是单集了。
    public static func leave() { state.withLock { $0.currentID = nil } }

    /// 从系统会话那份里取这一集的时长和倍速。会话要没有歌手、歌名说的就是这一集才取:刚换到这一集时会话还是上一条的,
    /// 在 Spotify 里翻别的节目页时会话歌名是那一页的标题。倍速只在报着在放、不是 0 时取(开播头一两份报 0)。
    @discardableResult
    public static func noteSession(_ session: MediaControlSnapshot, forEpisode id: String, now: Date = Date()) -> Episode? {
        state.withLock { s in
            guard var episode = s.recent.first(where: { $0.id == id && $0.webBundleID == nil }) else { return nil }
            guard session.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier, (session.artist ?? "").isEmpty,
                  names(session.title, episode: episode.title) else { return episode }
            if let duration = session.trackDuration {
                if episode.sessionSince == nil || abs(duration - (episode.sessionDuration ?? 0)) > 0.5 { episode.sessionSince = now }
                episode.sessionDuration = duration
            }
            if session.playing == true, let rate = session.playbackRate, rate > 0 { episode.rate = rate }
            store(episode, in: &s)
            return episode
        }
    }

    /// 脚本、通知都没说这份会话是什么(没授权控制 Spotify,App 又是在它放着的时候启动的):按会话的样子认。先看是不是前面认出来过的
    /// 那一集;不是的话,没有歌手、又长过任何一条广告的按单集算,不带 id(查不了文字稿)。不认的话它会被字段启发式当成广告。
    /// 没有歌手标签的本地文件也落在这里,那种本来就没法搜词。
    public static func noteUnidentified(_ session: MediaControlSnapshot) -> Episode? {
        guard session.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier, (session.artist ?? "").isEmpty,
              let title = session.title, !title.isEmpty else { return nil }
        let known = state.withLock { s in s.recent.last { $0.webBundleID == nil && names(title, episode: $0.title) }?.id }
        if let known, !known.isEmpty {
            state.withLock { $0.currentID = known }
            return noteSession(session, forEpisode: known)
        }
        guard let duration = session.trackDuration, duration >= longerThanAnyAdSecs else { return nil }
        note(id: "", title: title, show: session.album ?? "")
        return noteSession(session, forEpisode: "")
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
