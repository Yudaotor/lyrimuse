import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Spotify 原生客户端广播的 `com.spotify.client.PlaybackStateChanged` 通知里,能拿来给**这一条曲目分类**
/// 的那几个键。键名从 Spotify.app 二进制的字符串表核实过:Player State / Track ID / Name /
/// Artist / Album / Album Artist / Duration / Playback Position / Has Artwork / Popularity / Play Count /
/// Track Number / Disc Number;**没有** Artwork URL。
///
/// 用途是按 `Track ID` 的类型前缀给这一条分类(`contentKind(ofURI:)`):广告、歌、播客单集、不是音乐(DJ 口播等)。
/// 它跟 AppleScript `spotify url` 是同一个值,但通知在换曲那一刻就到(实测比 MediaRemote 那份 now-playing 早,
/// 广告后开播那首早了约 2.4s),而且不用 fork 子进程。标题不从这里喂状态(02 章决策 1;这是它的第二个窄例外),
/// 分类结果只在按快照的歌名/歌手核对过之后才生效:是不是广告在 `LocalPlaybackSource.apply()`,不是音乐在
/// `MediaControlClient.spotifyNoticeSaysNotMusic`。
///
/// 第三个窄例外:问不到 Spotify 的 AppleScript(没授权 / 弹窗挂着)时,`Playback Position` + 收到的时刻当
/// Spotify 自己的钟用,替掉开播时晚一截的 MediaRemote 锚点(见 `MediaControlClient.spotifyNoticeReading`、02 章决策 63)。
///
/// 第四个:播客单集的单集名、节目名(单集的 `Album` 是节目名、`Artist` 空)和原来的时长,问不到脚本时靠它认出这一集
/// (见 `SpotifyEpisodes`)。
public struct SpotifyNotificationHint: Equatable, Sendable {
    public let trackID: String
    public let name: String
    public let artist: String
    public let receivedAt: Date
    /// `Player State` 是不是 Playing(没有这个键为 nil)。
    public let playing: Bool?
    /// `Playback Position`(秒):Spotify 自己的钟在发这条通知那一刻的读数。只给问不到 AppleScript 时的位置兜底用,
    /// 见 `MediaControlClient.spotifyNoticeReading`。
    public let position: Double?
    /// 发在从头开播那一刻。单集这时报的是原来的时长,中途再发的可能已经连插播广告一起算。
    public var atStart: Bool { position.map { $0 < 1 } ?? false }
    /// `Album`;播客单集是节目名。
    public let album: String
    /// `Duration` 换成秒。
    public let duration: Double?

    public init(trackID: String, name: String, artist: String, receivedAt: Date = Date(),
                playing: Bool? = nil, position: Double? = nil, album: String = "", duration: Double? = nil) {
        self.trackID = trackID
        self.name = name
        self.artist = artist
        self.receivedAt = receivedAt
        self.playing = playing
        self.position = position
        self.album = album
        self.duration = duration
    }

    /// 从通知 userInfo 构造。没有 Track ID 的通知 → nil,别拿空串去分类。
    public init?(userInfo: [AnyHashable: Any]?, receivedAt: Date = Date()) {
        guard let info = userInfo, let id = info["Track ID"] as? String,
              !id.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        self.init(trackID: id.trimmingCharacters(in: .whitespaces),
                  name: (info["Name"] as? String) ?? "",
                  artist: (info["Artist"] as? String) ?? "",
                  receivedAt: receivedAt,
                  playing: (info["Player State"] as? String).map { $0 == "Playing" },
                  position: (info["Playback Position"] as? NSNumber)?.doubleValue,
                  album: (info["Album"] as? String) ?? "",
                  duration: (info["Duration"] as? NSNumber).map { $0.doubleValue / 1000 })
    }

    /// `spotify:ad:…` 是广告;其它一律不是(曲目 / 播客节目 / 本地文件)。
    public var isAd: Bool { trackID.hasPrefix("spotify:ad") }

    public enum ContentKind: Equatable, Sendable {
        case music
        case ad
        case episode
        case notMusic
    }

    /// 按 Spotify URI 的类型段分类:`spotify:track:` / `spotify:local:` 是歌,`spotify:ad:` 是广告,
    /// `spotify:episode:` 是播客单集(见 `SpotifyEpisodes`),其余 `spotify:` 开头的(`spotify:media:` DJ 口播,以及有声书等别的类型)都不是音乐。不是 `spotify:` 开头的
    /// 认不出类型,按歌算,不拦。通知里的 `Track ID` 和 AppleScript 的 `spotify url` 都用这一条。
    public static func contentKind(ofURI uri: String) -> ContentKind {
        let uri = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ad = saysAd(ofURI: uri) { return ad ? .ad : .music }
        if uri.hasPrefix("spotify:episode:") { return .episode }
        return uri.hasPrefix("spotify:") ? .notMusic : .music
    }

    public var contentKind: ContentKind { Self.contentKind(ofURI: trackID) }

    /// URI 对「这一条是不是广告」的结论:`spotify:ad:` 是(true),`spotify:track:` / `spotify:local:` 明确不是(false),
    /// 别的类型和认不出的说不上来(nil)。有结论时压过广告的字段启发式:本地文件的标签常常缺歌手或专辑名,字段跟广告分不开
    /// (见 02 章决策 439)。
    public static func saysAd(ofURI uri: String) -> Bool? {
        let uri = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if uri.hasPrefix("spotify:ad") { return true }
        return uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:local:") ? false : nil
    }

    /// 这条提示对快照里这一条的广告结论;说的不是这一条、或类型说不上来为 nil。说是广告按 `matches` 核对;说不是广告的
    /// 要歌名、歌手、专辑都一样才算:广告的歌手常常为空,`matches` 那时只看歌名,上一首歌的通知会替同名的广告作保。
    public func saysAd(title: String?, artist snapshotArtist: String?, album snapshotAlbum: String?) -> Bool? {
        guard let ad = Self.saysAd(ofURI: trackID), matches(title: title, artist: snapshotArtist) else { return nil }
        if ad { return true }
        return Self.fold(artist) == Self.fold(snapshotArtist ?? "") && Self.fold(album) == Self.fold(snapshotAlbum ?? "")
            ? false : nil
    }

    /// 从 `LocalPlaybackSource.spotifyClassifyScript` 的输出构造:五行,URI、歌名、歌手、专辑、再问一次的 URI。每个属性是单独一次
    /// Apple Event,前后两次 URI 一样才说明中间那三样是同一条的;不一样的只留 URI、歌名留空(空歌名跟哪一条都对不上)。没有 URI 为 nil。
    public init?(classifyOutput output: String, receivedAt: Date = Date()) {
        let lines = output.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let uri = lines.first, !uri.isEmpty else { return nil }
        let steady = lines.count >= 5 && lines[4] == uri
        self.init(trackID: uri, name: steady ? lines[1] : "", artist: steady ? lines[2] : "", receivedAt: receivedAt,
                  album: steady ? lines[3] : "")
    }

    /// 这条提示说的是不是 media-control 快照里的这首歌。歌名逐字相等(忽略大小写与首尾空白);歌手允许一边是
    /// 另一边的前缀 —— 多歌手曲目两边的拼接写法未必一致,而歌名已经足够定身份,歌手只是防同名不同人。
    /// 任一方歌名为空 → 不匹配(空对空也不算,那不是证据)。
    public func matches(title: String?, artist snapshotArtist: String?) -> Bool {
        let a = Self.fold(name), b = Self.fold(title ?? "")
        guard !a.isEmpty, a == b else { return false }
        let x = Self.fold(artist), y = Self.fold(snapshotArtist ?? "")
        return x.isEmpty || y.isEmpty || x == y || x.hasPrefix(y) || y.hasPrefix(x)
    }

    /// 这一条是播客单集。
    public var isEpisode: Bool { trackID.hasPrefix("spotify:episode:") }

    /// 系统会话这一拍说的是不是这条通知里的单集。单集的会话没有歌手,歌名却不总是单集名:视频单集起播后写成
    /// 「单集名 • 节目名」,在 Spotify 里翻别的节目页时换成那一页的网页标题。通知在换到下一条时先到,所以通知还是单集、
    /// 会话又没有歌手,就是它,不看歌名;会话带着歌手的(歌、上一首还没换掉)一律不算。见 02 章决策 378。
    public func describesEpisode(title: String?, artist snapshotArtist: String?) -> Bool {
        isEpisode && !Self.fold(title ?? "").isEmpty && Self.fold(snapshotArtist ?? "").isEmpty
    }

    static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
