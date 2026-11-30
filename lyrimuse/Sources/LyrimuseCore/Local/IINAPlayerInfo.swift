import Foundation
import os

/// IINA 报给系统的媒体类型:音频报 Audio,视频报 Video(视频只报标题,不报歌手、专辑)。
///
/// - 视频一律不当歌,跟 Pine Player 放视频同一个取舍(02 章决策 191)。
/// - 换文件时它先发一帧过渡:类型 Video、标题是上一首的或去掉扩展名的路径、位置和时长还是上一首的,约 0.55 秒后才发新的一份。
///   这一帧要按「在加载」留住上一首,不能当成「不是歌」,不然屏上每换一首都空一下。同一份 Video(标题 + 时长)连着见到
///   `transitionHoldSecs` 以上才算视频,之前都算在加载;真视频开播那一帧在走(速率大于 0)、位置不到 `freshStartSecs`,当场就算
///   (过渡帧要么带着上一首的位置,要么速率是 0)。
///
/// 系统那份的媒体类型在 `MediaControlSnapshot.mediaType`(media-control 主路和按 bundle id 单问的 helper 都带)。见 02 章决策 315。
public enum IINAPlayerInfo {
    public static let bundleID = PlaybackPlayer.iina.bundleIdentifier

    /// MediaRemote 里视频那一档的写法。
    public static let videoMediaType = "kMRMediaRemoteNowPlayingInfoTypeVideo"

    /// 同一份 Video 连着见到这么久才算视频。过渡帧 0.53~0.65 秒后就换成新的一份。
    public static let transitionHoldSecs: TimeInterval = 1.5
    /// 在走的 Video 帧位置不到这么多,是视频刚开播,不是过渡帧。
    public static let freshStartSecs: Double = 1

    /// 这一份 Video 的身份和第一次见到它的时刻。
    public struct VideoSighting: Equatable, Sendable {
        public var key: String
        public var since: Date

        public init(key: String, since: Date) {
            self.key = key
            self.since = since
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// 不是 IINA 的视频那一档,照常处理。
        case notVideo
        /// 可能是换文件的过渡帧:按在加载留住上一首。
        case loading
        /// 视频,不当歌。
        case video
    }

    /// 这一份是不是 IINA 报的视频那一档。纯函数,selftest 覆盖。
    public static func isVideo(bundleID: String?, mediaType: String?) -> Bool {
        bundleID == Self.bundleID && mediaType == videoMediaType
    }

    /// 这一帧是不是视频刚开播:在走、锚点位置不到 `freshStartSecs`。纯函数,selftest 覆盖。
    public static func isFreshStart(rate: Double?, anchorElapsed: Double?) -> Bool {
        guard let rate, rate > 0, let anchorElapsed else { return false }
        return anchorElapsed < freshStartSecs
    }

    /// 认 Video 那一份用的身份:标题 + 时长(过渡帧带的是上一首的时长,真视频开播那一份带它自己的)。
    public static func videoKey(title: String?, duration: Double?) -> String {
        (title ?? "") + "\u{1F}" + String(format: "%.3f", duration ?? 0)
    }

    /// 来了一份快照之后的结论和新的记录。不是视频的清掉记录。纯函数,selftest 覆盖。
    public static func verdict(isVideo: Bool, key: String, previous: VideoSighting?, now: Date, freshStart: Bool = false)
        -> (verdict: Verdict, sighting: VideoSighting?) {
        guard isVideo else { return (.notVideo, nil) }
        let sighting = previous?.key == key ? previous! : VideoSighting(key: key, since: now)
        let settled = freshStart || now.timeIntervalSince(sighting.since) >= transitionHoldSecs
        return (settled ? .video : .loading, sighting)
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "iina")
    private static let sighting = OSAllocatedUnfairLock<VideoSighting?>(initialState: nil)
    /// 最近一次见到 IINA 报 Video 那一档的时刻(换文件的过渡帧也是这一档)。
    private static let lastVideoFrame = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// 见到了 IINA 报的 Video 那一档。主路径(`classify`)和焦点被占时的单问那份都记。
    public static func noteVideoFrame(_ snapshot: MediaControlSnapshot, now: Date = Date()) {
        guard isVideo(bundleID: snapshot.bundleIdentifier, mediaType: snapshot.mediaType) else { return }
        lastVideoFrame.withLock { $0 = now }
    }

    /// `since` 到 `now` 之间见没见过 Video 那一档:同一首从头来的锚点之前刚见过,就是重新载入了这个文件(`IINAPlayhead`)。
    public static func sawVideoFrame(since: Date, now: Date = Date()) -> Bool {
        lastVideoFrame.withLock { seen in seen.map { $0 >= since && $0 <= now } ?? false }
    }
    private static let loggedKey = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// 轮询线程上用:这一份快照的结论。不是 IINA 的原样交回 `.notVideo`、不动记录。
    public static func classify(_ snapshot: MediaControlSnapshot, now: Date = Date()) -> Verdict {
        guard snapshot.bundleIdentifier == bundleID else { return .notVideo }
        noteVideoFrame(snapshot, now: now)
        let video = isVideo(bundleID: snapshot.bundleIdentifier, mediaType: snapshot.mediaType)
        let key = videoKey(title: snapshot.title, duration: snapshot.duration)
        let result = sighting.withLock { s -> Verdict in
            let next = verdict(isVideo: video, key: key, previous: s, now: now,
                               freshStart: isFreshStart(rate: snapshot.playbackRate, anchorElapsed: snapshot.anchorElapsedTime))
            s = next.sighting
            return next.verdict
        }
        if result == .video {
            let log = loggedKey.withLock { last -> Bool in
                defer { last = key }
                return last != key
            }
            if log {
                logger.notice("iina: video, not reported as a song title=\(snapshot.title ?? "", privacy: .public) duration=\(snapshot.duration ?? 0, format: .fixed(precision: 2))")
            }
        } else if result == .notVideo {
            loggedKey.withLock { $0 = nil }
        }
        return result
    }

    // MARK: 一个标签存了几份值

    /// 一个标签存了几份值时,IINA(mpv 经 FFmpeg 读)和 AudioToolbox 都把它们用「;」连成一串报,比如老转码工具把 GBK 乱码那份和
    /// 正确那份写进同一个 ID3 文本帧、同一份写两遍。按「;」拆开,每份去掉首尾空白、各自还原乱码(`PlayerTitleSplit.repairingCJKMojibake`),
    /// 至少两份、而且全都一样才收成那一份;有不同的(真的写了几位歌手)、没有「;」的原样返回。标签里的换行、回车、制表符它原样报,
    /// 先折成一个空格(`foldingLineBreaks`),不然屏上歌名歌手叠成几行。纯函数,selftest 覆盖。见 02 章决策 317。
    public static func collapsingDuplicateValues(_ field: String) -> String {
        let field = foldingLineBreaks(field)
        guard field.contains(";") else { return field }
        let parts = field.split(separator: ";")
            .map { PlayerTitleSplit.repairingCJKMojibake($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2, let first = parts.first, parts.allSatisfy({ $0 == first }) else { return field }
        return first
    }

    /// 带换行、回车、制表符的标签:连着的空白折成一个空格、去掉首尾空白;没有这几种字符的原样返回(别动标签里本来的双空格,
    /// 缓存键跟着变)。纯函数,selftest 覆盖。
    static func foldingLineBreaks(_ field: String) -> String {
        guard field.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" || $0 == "\t" }) else { return field }
        return PlayerTitleSplit.collapsedWhitespace(field)
    }

    /// 文件标签换来的身份,三个标签各收一遍(`collapsingDuplicateValues`)。
    static func collapsingDuplicateValues(_ identity: PlayerTitleSplit.FileIdentity) -> PlayerTitleSplit.FileIdentity {
        PlayerTitleSplit.FileIdentity(artist: collapsingDuplicateValues(identity.artist), title: collapsingDuplicateValues(identity.title),
                                      album: collapsingDuplicateValues(identity.album), duration: identity.duration)
    }

    /// IINA 的快照:歌名、歌手、专辑各收一遍,别的字段照旧;别的播放器、都不用收的原样返回。按开着的文件换成标签的那份
    /// (`PlayerOpenFile`)已经收过,这里兜的是没对上文件(拔了 `player-file`、读不出)的那份。纯函数,selftest 覆盖。
    public static func collapsingDuplicateValues(in snapshot: MediaControlSnapshot?) -> MediaControlSnapshot? {
        guard let snapshot, snapshot.bundleIdentifier == bundleID else { return snapshot }
        let title = snapshot.title.map(collapsingDuplicateValues), artist = snapshot.artist.map(collapsingDuplicateValues)
        let album = snapshot.album.map(collapsingDuplicateValues)
        guard title != snapshot.title || artist != snapshot.artist || album != snapshot.album else { return snapshot }
        var out = snapshot
        if let title { out = out.withTitle(title) }
        if let artist { out = out.withArtist(artist) }
        if let album { out = out.withAlbum(album) }
        out.republishDueBy = snapshot.republishDueBy
        out.positionIsPrecise = snapshot.positionIsPrecise
        out.processIdentifier = snapshot.processIdentifier
        out.nowPlayingItemID = snapshot.nowPlayingItemID
        out.mediaType = snapshot.mediaType
        out.isWaitingToPlay = snapshot.isWaitingToPlay
        return out
    }

    /// 回放测试用:清空记录。
    public static func reset() {
        sighting.withLock { $0 = nil }
        lastVideoFrame.withLock { $0 = nil }
        loggedKey.withLock { $0 = nil }
    }
}
