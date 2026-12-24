import CryptoKit
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// App → 引擎的播放状态文件:「此刻在放什么、放到哪」由 App 整份写出,引擎只读、从不删改。
///
/// 契约(字段含义、序号语义、新鲜度)与引擎侧 `appstate.go` 一致,样例在
/// `shared/testdata/playback-state/`,两侧测试各跑一遍;改字段两边一起改。
///
/// - 位置是播放器的真实播放时间(已含各播放器的修正),**不含**任何歌词偏移。
/// - `play_seq`:每开始播一首加一,同一首重新起播(单曲循环、拖回开头)也加一;从停播回到同一首不加。
/// - `anchor_seq`:位置出现一次不连续(拖动、恢复、校准跳变)加一。位置在连续播放期间不重写,
///   读方按 `secs + (now - at_ms) × rate` 外推。
/// - 内容没变时按 `heartbeatInterval(for:)` 重写(`seq` 与 `written_at_ms` 前进),读方据此判 App 还在。
/// - `holding`:App 这几拍读不到播放器、还在宽限期里按住上一份状态(单拍读空、焦点被别的 App 占走),
///   内容是旧的,读方不该按它继续累计收听时长。
/// - `low_power`:系统开着低电量模式(只在开着时有这个键),引擎据此停下后台批量补歌词。
public enum PlaybackStateFile {
    public static let fileName = "lyrimuse-playback-state.json"
    public static let artworkFileName = "lyrimuse-now-playing-artwork"
    public static var url: URL { LyrimusePaths.configFile(fileName) }
    public static var artworkURL: URL { LyrimusePaths.configFile(artworkFileName) }

    public static let schema = 1
    /// 内容没变时多久保活一次:放歌时 5 秒,暂停、停播时 30 秒。App 每写一次,引擎那边要连带唤醒几十次(15 章决策 61),
    /// 不放歌时不必这么勤。引擎判过期的阈值跟着按状态分(appstate.go 的 `appStateFreshnessFor`,不小于这里的三倍),
    /// 两边一起改。见 02 章决策 143。
    public static func heartbeatInterval(for state: State) -> TimeInterval {
        state == .playing ? 5 : 30
    }

    /// 位置跟上一份写出的外推值差出这么多才重写位置(并让 `anchor_seq` 加一)。
    public static let positionRepublishToleranceSecs = 0.25
    /// 在放时速率变了不到这么多不为它重写(量出来的速度末位会来回跳一格);位置偏出上面那个量时照样重写。
    public static let rateRepublishTolerance = 0.02
    /// 单曲循环判据:上一拍放到曲长的这个比例之后、这一拍回到开头这么多秒以内,算同一首重新起播(play_seq 加一)。
    public static let loopRestartMinElapsedFrac = 0.9
    public static let loopRestartMaxNewElapsedSecs = 10.0

    public enum State: String, Codable, Sendable {
        case playing, paused, idle, exiting
    }

    public struct Tags: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String

        public init(title: String, artist: String, album: String) {
            self.title = title
            self.artist = artist
            self.album = album
        }
    }

    public struct Radio: Codable, Equatable, Sendable {
        public var stationHash: String
        public var stationName: String?
        public var talkBreak: Bool
        public var stationCard: Bool

        public init(stationHash: String, stationName: String?, talkBreak: Bool, stationCard: Bool) {
            self.stationHash = stationHash
            self.stationName = stationName
            self.talkBreak = talkBreak
            self.stationCard = stationCard
        }

        enum CodingKeys: String, CodingKey {
            case stationHash = "station_hash"
            case stationName = "station_name"
            case talkBreak = "talk_break"
            case stationCard = "station_card"
        }
    }

    public struct Track: Codable, Equatable, Sendable {
        public var playSeq: Int
        public var title: String
        public var artist: String
        public var album: String
        public var raw: Tags
        public var appliedFixRev: Int64
        public var durationSecs: Double?
        public var catalogTrackID: Int64?
        public var trackNumber: Int?
        public var mediaType: String?
        public var musicVideo: Bool
        public var radio: Radio?
        public var ad: Bool
        /// 在 Spotify 上放时这首的曲目 ID(`spotify:track:` 之后那段):原生客户端来自 Spotify 自己的播放通知、按歌名歌手核对过,
        /// 网页版来自浏览器位置探针读到的页面播放器状态(开播后几秒才有);别的播放器 / 没拿到为 nil。
        public var spotifyTrackID: String? = nil
        /// Amazon Music 时这首在它日志里的曲目标识(`asin://…`),位置是按日志算出来的那一拍才有。
        public var amazonTrackID: String? = nil
        /// Kaset 放这首时它报的 YouTube Music videoId(引擎拼成歌曲页存进缓存);别的播放器为 nil。
        public var youtubeMusicVideoID: String? = nil
        /// 放本地文件的播放器正在放的文件路径(reAMP 按进程号找,`PlayerTitleSplit`;VOX 由脚本接口给,`VoxPlayerInfo`;
        /// Pine Player 在它开着的文件里按标签认,`PinePlayerInfo`;QQ 音乐、网易云、酷狗、Spotify 放本机文件时按进程号找,`PlayerOpenFile`),
        /// 引擎读同目录同名的 .lrc 和内嵌歌词;别的播放器、放在线歌时为 nil。
        public var localFile: String? = nil
        /// QQ 音乐、酷狗、酷我、波点这一条是不是有声书 / 有声节目(`LocalPlaybackSource.isCurrentTrackSpokenAudio`)。还没判出来、不是这几家为
        /// nil(不写这个键;QQ 的引擎按「还在判」等一会,酷狗、酷我的引擎自己判)。
        public var spoken: Bool? = nil
        /// Spotify 网页版这一条是歌还是播客单集还没认出来(`SpotifyWebEpisodeProbe.undecided`):引擎先不报正在播放、歌词搜了先不存。
        /// 有结论、不用等时为 nil(不写这个键)。
        public var spokenPending: Bool? = nil
        /// Apple Music 从资料库放的这首是它目录里的音频(订阅 / 购买,`AppleMusicLocalFile`),引擎据此按锚点认目录 ID。
        /// 别的播放器、带目录 ID、还没问出来、不是目录音频时为 nil(不写这个键)。
        public var appleCatalogStream: Bool? = nil
        /// Cog、foobar2000、reAMP 在放网络流(`PlaybackStateFile.reportsStream`,按播放器原始报的时长判)。`durationSecs` 可能是
        /// 给流补上的缓存曲长,引擎判流看这个键。不是流为 nil(不写这个键)。见 02 章决策 281。
        public var stream: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case playSeq = "play_seq"
            case title, artist, album, raw
            case appliedFixRev = "applied_fix_rev"
            case durationSecs = "duration_secs"
            case catalogTrackID = "catalog_track_id"
            case trackNumber = "track_number"
            case mediaType = "media_type"
            case musicVideo = "music_video"
            case radio, ad
            case spotifyTrackID = "spotify_track_id"
            case amazonTrackID = "amazon_track_id"
            case youtubeMusicVideoID = "youtube_music_video_id"
            case localFile = "local_file"
            case spoken
            case spokenPending = "spoken_pending"
            case appleCatalogStream = "apple_catalog_stream"
            case stream
        }
    }

    public struct Position: Codable, Equatable, Sendable {
        public var secs: Double
        public var atMs: Int64
        public var rate: Double
        public var anchorSeq: Int

        enum CodingKeys: String, CodingKey {
            case secs
            case atMs = "at_ms"
            case rate
            case anchorSeq = "anchor_seq"
        }
    }

    public struct Artwork: Codable, Equatable, Sendable {
        public var sha256: String
        public var mime: String
        public var bytes: Int
        public var playSeq: Int
        /// nil = 封面;`videoFrameKind` = 视频帧(不像封面的那一类,引擎不当封面用,见 03 章决策 39)。
        public var kind: String?

        /// `kind` 的取值:视频帧。引擎 appstate.go 的 `appArtworkKindVideoFrame` 是同一个字符串。
        public static let videoFrameKind = "video_frame"

        enum CodingKeys: String, CodingKey {
            case sha256, mime, bytes, kind
            case playSeq = "play_seq"
        }
    }

    /// 除序号与写入时刻之外的全部内容 —— 它没变就不重写(只剩保活)。
    public struct Content: Equatable, Sendable {
        public var state: State
        public var player: String
        public var track: Track?
        public var position: Position?
        public var artwork: Artwork?
        public var holding = false
        public var lowPower = false

        public static let idle = Content(state: .idle, player: "", track: nil, position: nil, artwork: nil)
        public static let exiting = Content(state: .exiting, player: "", track: nil, position: nil, artwork: nil)
    }

    public struct Record: Codable, Equatable, Sendable {
        public var schema: Int
        public var appPID: Int32
        public var appStartedAtMs: Int64
        public var seq: Int64
        public var writtenAtMs: Int64
        public var state: State
        public var player: String
        public var track: Track?
        public var position: Position?
        public var artwork: Artwork?
        /// 只在为真时写出(见 `Content.holding`)。
        public var holding: Bool?
        /// 只在为真时写出(见 `Content.lowPower`)。
        public var lowPower: Bool?

        enum CodingKeys: String, CodingKey {
            case schema
            case appPID = "app_pid"
            case appStartedAtMs = "app_started_at_ms"
            case seq
            case writtenAtMs = "written_at_ms"
            case state, player, track, position, artwork, holding
            case lowPower = "low_power"
        }

        public init(content: Content, appPID: Int32, appStartedAtMs: Int64, seq: Int64, writtenAtMs: Int64) {
            schema = PlaybackStateFile.schema
            self.appPID = appPID
            self.appStartedAtMs = appStartedAtMs
            self.seq = seq
            self.writtenAtMs = writtenAtMs
            state = content.state
            player = content.player
            track = content.track
            position = content.position
            artwork = content.artwork
            holding = content.holding ? true : nil
            lowPower = content.lowPower ? true : nil
        }
    }

    public static func encode(_ record: Record) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(record)
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    // MARK: - 每拍的输入与推导

    /// 播放状态里要标 `stream` 的播放器:放网络流时报的时长不是正数,而 App 会给流补上缓存里的曲长(引擎靠这个键认流)。
    static let streamPlayers: Set<String> = [PlaybackPlayer.cog.bundleIdentifier, PlaybackPlayer.foobar2000.bundleIdentifier,
                                             PlaybackPlayer.reamp.bundleIdentifier]

    /// 这一拍是不是 `streamPlayers` 在放网络流。`duration` 要传播放器原始报的,不能传补过缓存曲长的。纯函数,selftest 覆盖。
    public static func reportsStream(bundleID: String?, duration: Double?) -> Bool {
        guard let bundleID, streamPlayers.contains(bundleID) else { return false }
        return PlayerTitleSplit.isStream(duration: duration)
    }

    /// App 这一拍认定的播放状态。`title` 为空 = 此刻没有可认的音乐在放(写成 `idle`)。
    public struct Input: Equatable, Sendable {
        public var player: String
        public var title: String
        public var artist: String
        public var album: String
        public var raw: Tags
        public var appliedFixRev: Int64
        public var playing: Bool
        public var durationSecs: Double?
        public var catalogTrackID: Int64?
        public var trackNumber: Int?
        public var mediaType: String?
        public var musicVideo: Bool
        public var radio: Radio?
        public var ad: Bool
        /// 此刻的播放位置(秒);没有位置(播着但还没有时长的那一拍)为 nil。
        public var positionSecs: Double?
        /// 在放时的播放速度;nil 按 1 倍。只有核过速率的播放器才给(`playbackRate(bundleID:anchorRate:)`)。
        public var rate: Double?
        public var spotifyTrackID: String?
        public var amazonTrackID: String?
        public var youtubeMusicVideoID: String?
        public var localFile: String?
        public var spoken: Bool?
        public var spokenPending: Bool?
        public var appleCatalogStream: Bool?
        public var stream: Bool?

        public init(player: String, title: String, artist: String, album: String, raw: Tags,
                    appliedFixRev: Int64, playing: Bool, durationSecs: Double?,
                    catalogTrackID: Int64? = nil, trackNumber: Int? = nil, mediaType: String? = nil,
                    musicVideo: Bool = false, radio: Radio? = nil, ad: Bool = false, positionSecs: Double?,
                    spotifyTrackID: String? = nil, amazonTrackID: String? = nil, youtubeMusicVideoID: String? = nil,
                    localFile: String? = nil, spoken: Bool? = nil, spokenPending: Bool? = nil,
                    appleCatalogStream: Bool? = nil, stream: Bool? = nil, rate: Double? = nil) {
            self.player = player
            self.title = title
            self.artist = artist
            self.album = album
            self.raw = raw
            self.appliedFixRev = appliedFixRev
            self.playing = playing
            self.durationSecs = durationSecs
            self.catalogTrackID = catalogTrackID
            self.trackNumber = trackNumber
            self.mediaType = mediaType
            self.musicVideo = musicVideo
            self.radio = radio
            self.ad = ad
            self.positionSecs = positionSecs
            self.spotifyTrackID = spotifyTrackID
            self.amazonTrackID = amazonTrackID
            self.youtubeMusicVideoID = youtubeMusicVideoID
            self.localFile = localFile
            self.spoken = spoken
            self.spokenPending = spokenPending
            self.appleCatalogStream = appleCatalogStream
            self.stream = stream
            self.rate = rate
        }

        public static func idle() -> Input {
            Input(player: "", title: "", artist: "", album: "", raw: Tags(title: "", artist: "", album: ""),
                  appliedFixRev: 0, playing: false, durationSecs: nil, positionSecs: nil)
        }

        /// 身份比较用的 key,与引擎会话 key(`Title|Artist|Album`)同形。
        var identityKey: String { "\(title)|\(artist)|\(album)" }
    }

    /// 锚点速率可以写给引擎的播放器:非 1 倍时锚点速率就是真实速度,有真机测量。ytm-rs、foobar2000、Cog 是 App 自己量的
    /// (它们照报 1 倍或不报);洛雪、any-listen 是系统会话照报、中途改速按配置文件修正;IINA、VLC、Apple Podcasts 是系统会话照报。
    /// 别的播放器没逐家核过,别放开成不分播放器;要加一家先按 02 章决策 358 核过再加。
    public static let playbackRatePlayers: Set<String> = [
        PlaybackPlayer.ytmRs.bundleIdentifier, PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.cog.bundleIdentifier,
        PlaybackPlayer.lxMusic.bundleIdentifier, PlaybackPlayer.anyListen.bundleIdentifier, PlaybackPlayer.iina.bundleIdentifier,
        PlaybackPlayer.vlc.bundleIdentifier, PlaybackPlayer.applePodcasts.bundleIdentifier,
    ]

    /// 写给引擎的播放速度:`playbackRatePlayers` 里的播放器照锚点速率写,引擎和网页按它外推;别的一律 nil(按 1 倍)。
    /// Spotify 只有播客单集照写(`spotifyEpisode`,速率是系统会话报的,见 `SpotifyEpisodes`)。见 02 章决策 356、358。纯函数,selftest 覆盖。
    public static func playbackRate(bundleID: String, anchorRate: Double?, spotifyEpisode: Bool = false) -> Double? {
        guard playbackRatePlayers.contains(bundleID) || spotifyEpisode, let anchorRate, anchorRate > 0, anchorRate != 1 else { return nil }
        return anchorRate
    }

    /// 把每拍的输入推成要写出的内容:序号、位置要不要重写、封面对应哪一首。纯状态机,selftest 直接覆盖。
    public struct Tracker: Sendable {
        public private(set) var playSeq = 0
        public private(set) var anchorSeq = 0
        private var identityKey: String?
        private var published: Position?
        /// 上一拍算出的位置(不论写没写出),判单曲循环用。换歌 / 停播时清掉。
        private var lastObservedSecs: Double?
        private var artwork: Artwork?

        public init() {}

        public mutating func advance(_ input: Input, now: Date) -> Content {
            guard !input.title.isEmpty else {
                // 停播不清身份:回到同一首时 play_seq 不加,会话续接由引擎自己的宽限决定。
                lastObservedSecs = nil
                published = nil
                return .idle
            }
            let key = input.identityKey
            var restarted = false
            if key != identityKey {
                playSeq += 1
                identityKey = key
                restarted = true
            } else if Self.loopRestarted(previous: lastObservedSecs, current: input.positionSecs,
                                         durationSecs: input.durationSecs, playing: input.playing) {
                playSeq += 1
                restarted = true
            }
            lastObservedSecs = input.positionSecs
            if let secs = input.positionSecs {
                let rate = input.playing ? input.rate ?? 1.0 : 0.0
                if restarted || Self.needsRepublish(published, secs: secs, rate: rate, now: now) {
                    anchorSeq += 1
                    published = Position(secs: (secs * 1000).rounded() / 1000, atMs: PlaybackStateFile.millis(now),
                                         rate: rate, anchorSeq: anchorSeq)
                }
            } else {
                published = nil
            }
            let track = Track(
                playSeq: playSeq, title: input.title, artist: input.artist, album: input.album, raw: input.raw,
                appliedFixRev: input.appliedFixRev, durationSecs: input.durationSecs,
                catalogTrackID: input.catalogTrackID, trackNumber: input.trackNumber, mediaType: input.mediaType,
                musicVideo: input.musicVideo, radio: input.radio, ad: input.ad, spotifyTrackID: input.spotifyTrackID,
                amazonTrackID: input.amazonTrackID, youtubeMusicVideoID: input.youtubeMusicVideoID,
                localFile: input.localFile, spoken: input.spoken, spokenPending: input.spokenPending,
                appleCatalogStream: input.appleCatalogStream, stream: input.stream)
            return Content(state: input.playing ? .playing : .paused, player: input.player, track: track,
                           position: published, artwork: artwork)
        }

        /// 记下这一首刚换上的封面(nil = 这首没有封面)。封面带着当时的 `play_seq`,换歌后读方据此认出它属于上一首。
        public mutating func noteArtwork(sha256: String?, mime: String, bytes: Int, kind: String? = nil) {
            artwork = sha256.map { Artwork(sha256: $0, mime: mime, bytes: bytes, playSeq: playSeq, kind: kind) }
        }

        public var currentArtwork: Artwork? { artwork }

        /// 上一拍已过 90%、这一拍回到开头 10 秒内才算重新起播。位置停在 / 越过曲长不算:那是这首还没结束、或位置读数卡在了曲末,
        /// 按它判会每拍都加一。
        public static func loopRestarted(previous: Double?, current: Double?, durationSecs: Double?, playing: Bool) -> Bool {
            guard playing, let previous, let current, let duration = durationSecs, duration > 0 else { return false }
            return previous >= duration * loopRestartMinElapsedFrac && current <= loopRestartMaxNewElapsedSecs
        }

        static func needsRepublish(_ published: Position?, secs: Double, rate: Double, now: Date) -> Bool {
            guard let published else { return true }
            if (published.rate == 0) != (rate == 0) || abs(published.rate - rate) > rateRepublishTolerance { return true }
            let elapsed = Double(PlaybackStateFile.millis(now) - published.atMs) / 1000
            let expected = published.secs + elapsed * published.rate
            return abs(secs - expected) > positionRepublishToleranceSecs
        }
    }

    // MARK: - 封面

    public static func artworkMime(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.count >= 12, bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x45, 0x42, 0x50] {
            return "image/webp"
        }
        if bytes.count >= 12, bytes[4...7] == [0x66, 0x74, 0x79, 0x70] { return "image/heic" }
        return "application/octet-stream"
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// 播放状态文件的写方:内容变了就写,没变时按 `heartbeatInterval(for:)` 保活;退出时写 `exiting`。
///
/// 保活计时器跑在主线程上:主线程卡住时保活也停,引擎据此判 App 不可用,而不是按一份冻住的「在播」继续计时。
/// 保活离上一次写出晚到 `lateHeartbeatSeconds(for:)` 以上记一行 notice(早于引擎判过期);对照 MainThreadWatchdog
/// 的记录,分得清是主线程卡住了还是计时器被系统推迟了。间隔按不含睡眠的系统运行时长算。
///
/// 只在以 Lyrimuse.app 身份运行时落盘:selftest 与 `swift run` 起的进程共用同一个配置目录,
/// 让它们写会盖掉正在运行的 App 那份,引擎就会读到测试数据。测试另建实例(`init(sink:)`),写出的记录交给回调。
///
/// 放歌时向系统持有一个活动(`holdsActivity(for:)`):没有可见窗口时 App Nap 会推迟计时器,保活一旦晚过引擎的
/// 15 秒就被当成不可用。见 02 章决策 89。
///
/// 序号和内容在主线程上定,写盘交给 `PlaybackStateFileWriter` 的串行队列(按交来的顺序写),主线程不等磁盘;
/// 退出时(`markExiting`)等这份写完再走(14 章决策 194)。
@MainActor
public final class PlaybackStatePublisher {
    public static let shared = PlaybackStatePublisher()
    /// 保活晚到多久记一行:保活间隔的两倍(放歌时 10 秒,别的状态 60 秒),都早于引擎判过期。
    public nonisolated static func lateHeartbeatSeconds(for state: PlaybackStateFile.State) -> TimeInterval {
        PlaybackStateFile.heartbeatInterval(for: state) * 2
    }

    private let writesEnabled: Bool
    /// 测试实例写出的去处(编码好的记录);正式实例为 nil,写配置目录里的状态文件。
    private let sink: ((Data) -> Void)?
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "playback-state")
    private var lastWriteUptime: TimeInterval?
    /// 正式实例的写盘队列;测试实例(`init(sink:)`)为 nil。
    private let fileWriter: PlaybackStateFileWriter?

    private let appPID = getpid()
    private let appStartedAtMs = PlaybackStateFile.millis(Date())
    private var seq: Int64 = 0
    private var tracker = PlaybackStateFile.Tracker()
    private var lastContent: PlaybackStateFile.Content?
    private var heartbeat: Timer?
    /// 当前保活计时器的间隔,状态换到另一档时重建计时器。
    private var heartbeatEvery: TimeInterval?
    private var exiting = false
    private let artworkQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.playback-state-artwork", qos: .utility)
    /// 最近一次写出的封面校验和,同一张图不重复落盘。
    private var writtenArtworkSHA: String?
    /// 放歌期间持有的系统活动,不放歌时为 nil。
    private var playbackActivity: NSObjectProtocol?
    /// 系统此刻开没开低电量模式,变化时由 `setLowPower` 更新。
    private var lowPower = false

    private init() {
        writesEnabled = Bundle.main.bundleIdentifier == LyrimuseIdentity.bundleIdentifier
        sink = nil
        fileWriter = PlaybackStateFileWriter(url: PlaybackStateFile.url)
        // 先读一次再订阅:系统只给读过这一项的进程发变化通知。
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setLowPower(ProcessInfo.processInfo.isLowPowerModeEnabled) }
        }
    }

    /// 测试用:每写出一份记录就交给 `sink`。不碰文件(状态文件、封面文件),不起保活计时器,不持有系统活动。
    public init(sink: @escaping (Data) -> Void) {
        writesEnabled = true
        self.sink = sink
        fileWriter = nil
    }

    public func publish(_ input: PlaybackStateFile.Input, now: Date = Date()) {
        guard !exiting else { return }
        var content = tracker.advance(input, now: now)
        content.lowPower = lowPower
        syncHeartbeat(for: content.state)
        updateActivity(for: content.state)
        guard content != lastContent else { return }
        lastContent = content
        write(content, now: now)
    }

    /// 交给引擎的设备封面:不像封面的图(太小、不是方形,见 `CoverArtReplacementGate.isUsableDeviceArtwork`)
    /// 按没有封面发,引擎退回按歌名找封面。播放器的内置占位图走不到这里:`LocalPlaybackSource` 认出来就不采纳。
    public nonisolated static func artworkForEngine(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        let size = CoverArtReplacementGate.pixelSize(of: data)
        return CoverArtReplacementGate.isUsableDeviceArtwork(width: size.width, height: size.height) ? data : nil
    }

    /// 交给引擎的视频帧:不像封面、又不是占位小图的那一类(`CoverArtReplacementGate.isVideoFrameArtwork`),转成 JPEG。
    /// 引擎不当封面用,只在这一首查不到封面时给「歌词管理」当缩略图(见 03 章决策 39)。
    public nonisolated static func videoFrameForEngine(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        let size = CoverArtReplacementGate.pixelSize(of: data)
        guard CoverArtReplacementGate.isVideoFrameArtwork(width: size.width, height: size.height) else { return nil }
        return CoverArtReplacementGate.jpegData(data)
    }

    /// 这一首换上了新封面(nil = 确认没有封面)。交给引擎的那份(`artworkForEngine`)落到
    /// `lyrimuse-now-playing-artwork`,状态里记校验和;不像封面的按视频帧交(`videoFrameForEngine`),状态里标上 kind。
    public func noteArtwork(_ data: Data?) {
        guard !exiting else { return }
        guard let data = Self.artworkForEngine(data) else {
            if let frame = Self.videoFrameForEngine(data) {
                publishArtwork(frame, kind: PlaybackStateFile.Artwork.videoFrameKind)
            } else {
                tracker.noteArtwork(sha256: nil, mime: "", bytes: 0)
                republishArtwork()
            }
            return
        }
        publishArtwork(data, kind: nil)
    }

    private func publishArtwork(_ data: Data, kind: String?) {
        let sha = PlaybackStateFile.sha256Hex(data)
        tracker.noteArtwork(sha256: sha, mime: PlaybackStateFile.artworkMime(data), bytes: data.count, kind: kind)
        if writesEnabled, sink == nil, sha != writtenArtworkSHA {
            writtenArtworkSHA = sha
            let url = PlaybackStateFile.artworkURL
            let logger = self.logger
            artworkQueue.async {
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    logger.error("playback state: artwork write failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        republishArtwork()
    }

    /// 读不到播放器、还在宽限期里按住上一份状态时置真;下一次正常发布自动清掉。
    public func setHolding(_ holding: Bool) {
        guard !exiting, var content = lastContent, content.state == .playing || content.state == .paused,
              content.holding != holding else { return }
        content.holding = holding
        lastContent = content
        write(content, now: Date())
    }

    /// 低电量模式开了 / 关了:当场写给引擎,不等下一拍。
    public func setLowPower(_ on: Bool) {
        guard lowPower != on else { return }
        lowPower = on
        guard !exiting, var content = lastContent else { return }
        content.lowPower = on
        lastContent = content
        write(content, now: Date())
    }

    public func markExiting() {
        guard !exiting else { return }
        exiting = true
        heartbeat?.invalidate()
        heartbeat = nil
        updateActivity(for: .exiting)
        write(.exiting, now: Date())
        fileWriter?.flush()
    }

    /// 这个状态下要不要持有活动:只在放歌时。暂停、停播照常让系统节能。纯函数,selftest 覆盖。
    public nonisolated static func holdsActivity(for state: PlaybackStateFile.State) -> Bool {
        state == .playing
    }

    /// 选项只免 App Nap:别换成 `.userInitiated`,那个连系统空闲睡眠也拦。
    private func updateActivity(for state: PlaybackStateFile.State) {
        guard writesEnabled, sink == nil else { return }
        if Self.holdsActivity(for: state) {
            guard playbackActivity == nil else { return }
            playbackActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Publishing playback state to the lyrics engine")
        } else if let activity = playbackActivity {
            ProcessInfo.processInfo.endActivity(activity)
            playbackActivity = nil
        }
    }

    /// 封面在换歌之后异步到,落在两拍之间:只换封面、不推进序号与位置。
    private func republishArtwork() {
        guard var content = lastContent, content.state == .playing || content.state == .paused else { return }
        content.artwork = tracker.currentArtwork
        guard content != lastContent else { return }
        lastContent = content
        write(content, now: Date())
    }

    /// 保活计时器按这个状态的间隔跑;状态换到另一档(放歌 / 不放歌)时重建。换档那一刻内容变了,`publish` 当场就写,
    /// 新鲜度不会断。
    private func syncHeartbeat(for state: PlaybackStateFile.State) {
        guard sink == nil else { return }
        let interval = PlaybackStateFile.heartbeatInterval(for: state)
        guard heartbeat == nil || heartbeatEvery != interval else { return }
        heartbeat?.invalidate()
        heartbeatEvery = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.exiting, let content = self.lastContent else { return }
                if let last = self.lastWriteUptime {
                    let gap = ProcessInfo.processInfo.systemUptime - last
                    if gap >= Self.lateHeartbeatSeconds(for: content.state) {
                        let reading = MainThreadThrottle.readOnCurrentThread()
                        let note = MainThreadThrottle.logNote(reading.reasons, priority: reading.priority)
                        self.logger.notice("playback state: heartbeat \(String(format: "%.1f", gap), privacy: .public)s after the last write\(note, privacy: .public)")
                    }
                }
                self.write(content, now: Date())
            }
        }
        // 10% 余量让系统合并唤醒;离 lateHeartbeatSeconds(for:) 和引擎判过期都远。
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    private func write(_ content: PlaybackStateFile.Content, now: Date) {
        guard writesEnabled else { return }
        lastWriteUptime = ProcessInfo.processInfo.systemUptime
        seq += 1
        let record = PlaybackStateFile.Record(content: content, appPID: appPID, appStartedAtMs: appStartedAtMs,
                                              seq: seq, writtenAtMs: PlaybackStateFile.millis(now))
        guard let data = PlaybackStateFile.encode(record) else { return }
        if let sink {
            sink(data)
            return
        }
        fileWriter?.write(data)
    }
}

/// 播放状态文件的写盘:按交来的顺序在一条串行队列上原子写,调用方不等磁盘。只在这条队列上碰 `lastFailureLogUptime`。
public final class PlaybackStateFileWriter: @unchecked Sendable {
    /// 磁盘写满、目录没权限时每拍都失败,隔这么久才再记一行。
    static let failureLogInterval: TimeInterval = 60

    private let url: URL
    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.playback-state-write", qos: .userInitiated)
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "playback-state")
    private let didWrite: (@Sendable (_ onMainThread: Bool) -> Void)?
    private var lastFailureLogUptime: TimeInterval?

    /// `didWrite` 给测试用:每写完一份调一次,带着这次写是不是在主线程上。
    public init(url: URL, didWrite: (@Sendable (_ onMainThread: Bool) -> Void)? = nil) {
        self.url = url
        self.didWrite = didWrite
    }

    public func write(_ data: Data) {
        queue.async { [self] in
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                // 写不出去的话引擎 15 秒后判 App 不可用,不记这一行就看不出为什么。
                let uptime = ProcessInfo.processInfo.systemUptime
                if lastFailureLogUptime.map({ uptime - $0 >= Self.failureLogInterval }) ?? true {
                    lastFailureLogUptime = uptime
                    logger.error("playback state: write failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            didWrite?(Thread.isMainThread)
        }
    }

    /// 等已经交来的都写完再返回。
    public func flush() {
        queue.sync {}
    }
}
