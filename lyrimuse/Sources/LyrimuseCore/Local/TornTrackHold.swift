import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 换曲时系统先发布新标题、歌手 / 专辑 / 时长 / 播放器还停在上一首的那种快照(「撕裂快照」),按住不采纳。
///
/// 判据有两种,都不判电台(电台的时长是整档节目):只换了标题、其余逐位不变;或者网易云 / 汽水 / 洛雪换了歌、时长还是上一首的
/// (`durationLags`)。按住最多 `maxHold`,从这一段第一次按住算起,按住期间又来了别的一首(键变了)不重新起算;
/// 形态解除(身份变了或时长跟上来了)立即放行。见 09 章决策 69、02 章决策 328。
public struct TornTrackHold: Sendable {
    public static let maxHold: TimeInterval = 12

    public struct Fields: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var bundle: String
        public var duration: Double
        public var isRadio: Bool

        public init(title: String, artist: String, album: String, bundle: String, duration: Double, isRadio: Bool) {
            self.title = title
            self.artist = artist
            self.album = album
            self.bundle = bundle
            self.duration = duration
            self.isRadio = isRadio
        }

        public init(_ snapshot: MediaControlSnapshot) {
            self.init(title: snapshot.title ?? "", artist: snapshot.artist ?? "", album: snapshot.album ?? "",
                      bundle: snapshot.bundleIdentifier ?? "", duration: snapshot.duration ?? 0,
                      isRadio: snapshot.isRadio == true)
        }

        var key: String { "\(title)|\(artist)|\(album)" }
    }

    public enum Decision: Equatable, Sendable {
        case accept
        /// 这一拍开始按住(打一行日志)。
        case holdStarted
        case holding
        /// 按满 `maxHold` 放行(打一行日志)。
        case released
    }

    private var holdKey: String?
    private var holdSince: Date?

    public init() {}

    /// 这个播放器的快照是整份读来的,不会撕裂:Kaset 走 AppleScript `get player info`,歌名中途换了没有、换了算不算
    /// 另一段录音,`KasetPlayerInfo.steadyIdentity` 已经判过。按住只会让界面停在上一拍(02 章决策 84)。
    /// Reamp 也是:它把标题(「歌手 - 歌名」一个字段)和时长一起发,歌手、专辑、时长从这一份标题或它开着的那个文件来,
    /// 同专辑两首时长相同时按住只会让新歌晚 12 秒才换上(02 章决策 126)。VOX 的曲目也是 AppleScript 一次读齐的(VoxPlayerInfo)。
    /// Pine Player 换歌时歌名、歌手一栏、时长同一份一起换,歌手和专辑另按它开着的文件认(PinePlayerInfo)。foobar2000 换歌只发一帧,
    /// 歌名、歌手、专辑、时长都在里面。Swinsian、Plexamp、Cog 也是。Audirvana 的曲目是 AppleScript 一次读齐的(AudirvanaPlayerInfo),
    /// Serato DJ 的是历史库里同一行读齐的(SeratoPlayerInfo)。IINA 换文件时新的一份也是整帧;之前那一帧过渡另按在加载留住上一首
    /// (IINAPlayerInfo)。any-listen 换歌先撤会话约 0.5 秒,再一拍报齐新歌的歌名、歌手、专辑、时长(02 章决策 323、328)。
    /// 波点音乐换歌也是整帧(歌名、歌手、时长、封面同一份)。Spotube 也是整帧,只有封面和进度晚到。VLC 换歌也是整帧;第一次放某个文件时先报的那一帧文件名另按在加载留住上一首(VLCPlayerInfo)。
    /// Amazon Music 每次换歌发一份整包,歌名、歌手、专辑、时长、时间戳一起换;它的时长只到整秒,同专辑相邻两首一样长很常见
    /// (09 章决策 545)。从别家切过来时它先发的旧曲目那一帧另按日志认(`AmazonMusicPlayhead.metadataIsStale`)。
    /// QQ 音乐(Mac 版)同样:先发一帧没在放,再发一份整包,时长也只到整秒(09 章决策 551)。
    public static func arrivesWhole(bundle: String) -> Bool {
        bundle == PlaybackPlayer.kaset.bundleIdentifier || bundle == PlaybackPlayer.reamp.bundleIdentifier
            || bundle == PlaybackPlayer.vox.bundleIdentifier || bundle == PlaybackPlayer.pinePlayer.bundleIdentifier
            || bundle == PlaybackPlayer.foobar2000.bundleIdentifier || bundle == PlaybackPlayer.swinsian.bundleIdentifier
            || bundle == PlaybackPlayer.plexamp.bundleIdentifier || bundle == PlaybackPlayer.audirvana.bundleIdentifier
            || bundle == PlaybackPlayer.cog.bundleIdentifier || bundle == PlaybackPlayer.seratoDJ.bundleIdentifier
            || bundle == PlaybackPlayer.iina.bundleIdentifier || bundle == PlaybackPlayer.anyListen.bundleIdentifier
            || bundle == PlaybackPlayer.vlc.bundleIdentifier || bundle == PlaybackPlayer.bodian.bundleIdentifier
            || bundle == PlaybackPlayer.amazonMusic.bundleIdentifier || bundle == PlaybackPlayer.qqMusic.bundleIdentifier
            || bundle == PlaybackPlayer.spotube.bundleIdentifier
    }

    public static func isTorn(current: Fields, next: Fields) -> Bool {
        if arrivesWhole(bundle: next.bundle) { return false }
        if current.isRadio || next.isRadio || current.title.isEmpty || next.title.isEmpty || current.title == next.title {
            return false
        }
        if isLyricLineOfNext(current: current, next: next) { return false }
        if durationLags(current: current, next: next) { return true }
        if isTrial(next) { return false }
        if current.artist.isEmpty || current.artist != next.artist || current.album != next.album
            || current.bundle != next.bundle {
            return false
        }
        return current.duration > 0 && abs(current.duration - next.duration) < 0.01
    }

    /// 网易云(iPad 版按它认):上一份是这一首「锁屏歌词」写法的歌词帧(artist 正好是这一份的「歌手/歌名」),这一份是从歌词帧还原出来的
    /// 真名,同一首歌,不是撕裂。Lyrimuse 在它放着时才启动、或它冷启动直接报歌词帧时,头一份只能原样显示,第二份才还原得出来。
    /// 见 02 章决策 198。
    static func isLyricLineOfNext(current: Fields, next: Fields) -> Bool {
        next.bundle == PlaybackPlayer.netease.bundleIdentifier && current.bundle == next.bundle && !next.artist.isEmpty
            && current.artist == next.artist + "/" + next.title && current.album == next.album
    }

    /// 网易云、汽水、洛雪换歌时,新歌的第一份快照常带着上一首的时长(歌名、歌手、专辑已经换了;汽水、洛雪连位置也是上一首的)。
    /// 时长逐位不变就当撕裂按住,等它跟上来;只认这三家。非会员试听连着几首时长相同是常态,试听段长度的不判;洛雪没有试听段,
    /// 时长是音频元素读出来的小数,两首逐位相同的情形实际碰不到。见 09 章决策 192、237,02 章决策 128。
    static func durationLags(current: Fields, next: Fields) -> Bool {
        guard current.bundle == next.bundle, current.duration > 0, abs(current.duration - next.duration) < 0.01 else {
            return false
        }
        switch next.bundle {
        case PlaybackPlayer.netease.bundleIdentifier, PlaybackPlayer.soda.bundleIdentifier:
            return !isTrial(next)
        case PlaybackPlayer.lxMusic.bundleIdentifier:
            return true
        default:
            return false
        }
    }

    /// 网易云、汽水、酷我的非会员试听段:时长是固定的几档,两首一样长说明不了什么,同歌手同专辑的也不判。见 02 章决策 412。
    static func isTrial(_ fields: Fields) -> Bool {
        switch fields.bundle {
        case PlaybackPlayer.netease.bundleIdentifier: return neteaseTrialLength.contains(fields.duration)
        case PlaybackPlayer.soda.bundleIdentifier: return sodaPreviewLengths.contains { $0.contains(fields.duration) }
        case PlaybackPlayer.kuwo.bundleIdentifier: return kuwoTrialLength.contains(fields.duration)
        default: return false
        }
    }

    /// 网易云非会员试听报的时长范围。跟引擎 neteasetrial.go 的 neteaseTrialMinSecs / neteaseTrialMaxSecs 必须一起改。
    static let neteaseTrialLength: ClosedRange<Double> = 29...31

    /// 汽水非会员试听段报的时长(30 / 60 秒)。跟引擎 sodapreview.go 的 sodaPreviewDurationTolerance 必须一起改。
    static let sodaPreviewLengths: [ClosedRange<Double>] = [28.5...31.5, 58.5...61.5]

    /// 酷我非会员试听段报的时长:每首都是 8.281 秒,比 `maxHold` 还短,按住的话整段都不换。
    static let kuwoTrialLength: ClosedRange<Double> = 8.27...8.29

    public mutating func decide(current: Fields?, next: Fields, now: Date) -> Decision {
        guard let current, Self.isTorn(current: current, next: next) else {
            holdKey = nil
            holdSince = nil
            return .accept
        }
        let key = next.key
        guard let since = holdSince else {
            holdKey = key
            holdSince = now
            return .holdStarted
        }
        if holdKey != key {
            holdKey = key
            if now.timeIntervalSince(since) < Self.maxHold { return .holdStarted }
        }
        if now.timeIntervalSince(since) < Self.maxHold { return .holding }
        holdKey = nil
        holdSince = nil
        return .released
    }
}
