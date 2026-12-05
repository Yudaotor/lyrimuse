import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// VLC 报给系统的那份不带媒体类型,视频、音频都照它读到的标签报:写了标签的 MV 有歌名有歌手,跟歌一样。
///
/// - 在放视频:按它开着的那个媒体文件认(VLC 只开着正在放的那一个)。扩展名只用于视频的(`videoExtensions`)直接算,
///   MP4 家族(`mp4` / `m4v` / `mov` / `3gp`)看文件里有没有画面轨(`MP4VideoTrack`)。视频一律不当歌,跟 Pine Player、IINA 放视频
///   同一个取舍(02 章决策 191、315)。认出过是视频的那一首(歌名 + 歌手)停下、文件关了之后照算视频,不然停住的那一帧
///   按暂停着的歌留在屏上。没有开着的媒体文件(网络流)不按文件判。
/// - 开着的文件不一定是报的这一首:放完一个文件时它先关掉这个、开下一个,报的还停在这一首的最后一帧。只按「开着的文件是
///   这一首」(`fileIsThisTrack`)时才拿它判,不是就当没有开着的文件;文件名那一帧的扩展名只用于视频的,不看文件直接算视频。
///   见 02 章决策 339。
/// - 网络电台:VLC 只往系统报台名(没有歌手、没有时长),流里每首的歌名不报。没有时长又没有歌手的按电台,不当歌
///   (没读标签那一帧除外)。
/// - 第一次放某个文件时它先报一帧歌名是带扩展名的文件名、没有歌手的,约半秒后才换成标签那份:同一个歌名连着见到
///   `fileNameHoldSecs` 以内按「在加载」留住上一首,过了才当成没写标签的文件(没写标签的文件一直这样报)。
/// - 播客单集:系统那份和脚本都不带「这是播客」(单集按 RSS 标题或文件标签报,脚本给的是 http 地址)。只在开着的本机媒体文件
///   不是报的这一首(或没开着)时看(换到本机文件那一拍它已开着下一首、还在报这一集):经辅助功能读主窗口,列的是播客单集
///   (`VLCPlaylist.podcastSelection`)、选中的那一行就是报的这一首(`isPodcastEpisode`)才算,认出过的那一首照算。
///   没有辅助功能权限、主窗口关着、侧栏没停在 Podcast 时认不出,照歌。见 02 章决策 345。
///
/// 见 02 章决策 336。
public enum VLCPlayerInfo {
    public static let bundleID = PlaybackPlayer.vlc.bundleIdentifier

    /// 文件名那一帧最多按住这么久。实测约 0.5 秒后换成标签那份。
    public static let fileNameHoldSecs: TimeInterval = 1.0

    /// 只用于视频的扩展名。`mp4` 家族音频也用,看画面轨(`mp4FamilyExtensions`)。
    public static let videoExtensions: Set<String> = [
        "3g2", "asf", "avi", "divx", "f4v", "flv", "m2ts", "m2v", "mkv", "mpeg", "mpg", "mts", "mxf", "ogv", "rm", "rmvb",
        "ts", "vob", "webm", "wmv",
    ]
    /// MP4 / QuickTime 容器,音频视频都用。
    public static let mp4FamilyExtensions: Set<String> = ["3gp", "m4v", "mov", "mp4"]

    /// 歌名(或文件名)的扩展名是 VLC 放的媒体文件的扩展名时交回它(小写),否则 nil。纯函数,selftest 覆盖。
    public static func mediaExtension(of name: String) -> String? {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return PlayerTitleSplit.audioExtensions.contains(ext) || videoExtensions.contains(ext)
            || mp4FamilyExtensions.contains(ext) ? ext : nil
    }

    /// 这个文件是不是视频:只用于视频的扩展名直接算,MP4 家族看画面轨(`hasVideoTrack` 读盘),别的不算。
    public static func isVideoFile(path: String, hasVideoTrack: (String) -> Bool = MP4VideoTrack.present(path:)) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if videoExtensions.contains(ext) { return true }
        return mp4FamilyExtensions.contains(ext) && hasVideoTrack(path)
    }

    /// 开着的那个文件是不是报的这一首:文件名那一帧比文件名;写了标签的,文件里的歌名对得上就是,对不上(含文件里没有歌名)
    /// 时两边时长都有且差 1.5 秒以上才算不是;读不出文件、没有时长都当是。`tags` 读文件里的(歌名, 时长)。纯函数,selftest 覆盖。
    public static func fileIsThisTrack(path: String, title: String?, artist: String?, duration: Double?,
                                       tags: (String) -> (title: String, duration: Double?)?) -> Bool {
        func folded(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if VLCPlayhead.isFileNameTitle(title: title, artist: artist), let title {
            return folded(URL(fileURLWithPath: path).lastPathComponent) == folded(title)
        }
        guard let fileTags = tags(path) else { return true }
        if !fileTags.title.isEmpty, folded(fileTags.title) == folded(title ?? "") { return true }
        guard let a = fileTags.duration, let b = duration, a > 0, b > 0 else { return true }
        return abs(a - b) <= 1.5
    }

    /// 这一份快照按哪个「是不是视频」判(nil = 不知道,照歌):文件名那一帧的扩展名只用于视频的直接算;`file` 是开着的、
    /// 是这一首的那个文件是不是视频,有就看它;没有(没开着文件,或开着的是别的),认出过是视频的那一首照算。纯函数,selftest 覆盖。
    public static func videoInput(titleIsVideo: Bool, file: Bool?, remembered: Bool) -> Bool? {
        if titleIsVideo { return true }
        if let file { return file }
        return remembered ? true : nil
    }

    /// 文件名那一帧的扩展名只用于视频。纯函数,selftest 覆盖。
    public static func titleIsVideo(title: String?, artist: String?) -> Bool {
        guard VLCPlayhead.isFileNameTitle(title: title, artist: artist), let title,
              let ext = mediaExtension(of: title) else { return false }
        return videoExtensions.contains(ext)
    }

    /// 开着的文件里正在放的那个媒体文件(最后打开的那个)。纯函数,selftest 覆盖。
    public static func playingMediaPath(_ openPaths: [String]) -> String? {
        openPaths.last(where: { mediaExtension(of: $0) != nil })
    }

    public enum Verdict: Equatable, Sendable {
        /// 照常当歌处理。
        case song
        /// VLC 还没读标签的那一帧:按在加载留住上一首。
        case loading
        /// 视频,不当歌。
        case video
        /// 网络电台(只有台名),不当歌。
        case radio
        /// 订阅的播客单集,不当歌。
        case podcast
    }

    /// 播客单集:主窗口列的是播客单集,选中的那一行(换歌时 VLC 把当前项设成选中)歌名就是报的这一首;两边时长都有时差不超过
    /// 2 秒。只看选中那一行的歌名:用户在播客页开着时放播放列表里的歌,选中还停在之前点的那一集。纯函数,selftest 覆盖。
    public static func isPodcastEpisode(podcastView: Bool, selected: VLCPlaylist.Row?, title: String?, duration: Double?) -> Bool {
        guard podcastView, let selected, let title else { return false }
        func folded(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let wanted = folded(title)
        guard !wanted.isEmpty, folded(selected.title) == wanted else { return false }
        guard let rowSeconds = PinePlaylist.duration(selected.duration), rowSeconds > 0, let duration, duration > 0 else { return true }
        return abs(rowSeconds - duration) <= 2
    }

    /// 文件名那一帧第一次见到的时刻(按歌名认)。
    public struct FileNameSighting: Equatable, Sendable {
        public var title: String
        public var since: Date

        public init(title: String, since: Date) {
            self.title = title
            self.since = since
        }
    }

    /// 没有时长(直播流)又没有歌手:VLC 放网络电台时只报台名。没读标签那一帧(带扩展名的文件名)时长也可能是空的,不算。
    /// 纯函数,selftest 覆盖。
    public static func isRadio(title: String?, artist: String?, duration: Double?) -> Bool {
        guard let title, !title.isEmpty, (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              !VLCPlayhead.isFileNameTitle(title: title, artist: artist) else { return false }
        return PlayerTitleSplit.isStream(duration: duration)
    }

    /// 来了一份快照之后的结论和新的记录。`video` 是开着的文件是不是视频(nil = 没有开着的媒体文件)。纯函数,selftest 覆盖。
    public static func verdict(title: String?, artist: String?, video: Bool?, previous: FileNameSighting?, now: Date)
        -> (verdict: Verdict, sighting: FileNameSighting?) {
        guard VLCPlayhead.isFileNameTitle(title: title, artist: artist), let title else {
            return (video == true ? .video : .song, nil)
        }
        let sighting = previous?.title == title ? previous! : FileNameSighting(title: title, since: now)
        if now.timeIntervalSince(sighting.since) < fileNameHoldSecs { return (.loading, sighting) }
        return (video == true ? .video : .song, sighting)
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "vlc")
    private static let sighting = OSAllocatedUnfairLock<FileNameSighting?>(initialState: nil)
    /// 文件路径 → 是不是视频。同一个文件只读一次盘。
    private static let videoFiles = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
    /// 认出过是视频的那几首(`MediaControlSnapshot.trackKey`)。
    private static let videoTracks = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private static let videoFilesLimit = 64
    /// 文件路径 → 文件里的(歌名, 时长),读不出为 nil。同一个文件只读一次盘。
    private static let fileTags = OSAllocatedUnfairLock<[String: (title: String, duration: Double?)?]>(initialState: [:])
    private static let loggedVideo = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// 认出过是播客单集的那几首(`MediaControlSnapshot.trackKey`)。
    private static let podcastTracks = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    /// 刚看过不是播客单集的那一首和看的时刻:同一首 `podcastRecheckSecs` 内不再读界面。
    private static let podcastMiss = OSAllocatedUnfairLock<(key: String, at: Date)?>(initialState: nil)
    /// 认不出时隔多久再看一次界面(VLC 换歌后选中那一行、标签那一帧的行文字晚到)。
    public static let podcastRecheckSecs: TimeInterval = 2

    /// 这一首是不是播客单集:认出过的照算;刚看过不是的,隔 `podcastRecheckSecs` 才再读界面。`read` 读主窗口(会阻塞跨进程查询)。
    public static func podcastEpisode(_ snapshot: MediaControlSnapshot, now: Date,
                               read: () -> (podcastView: Bool, selected: VLCPlaylist.Row?)? = VLCPlaylist.podcastSelection) -> Bool {
        let key = snapshot.trackKey
        if podcastTracks.withLock({ $0.contains(key) }) { return true }
        if let miss = podcastMiss.withLock({ $0 }), miss.key == key, now.timeIntervalSince(miss.at) < podcastRecheckSecs { return false }
        let view = read()
        guard isPodcastEpisode(podcastView: view?.podcastView ?? false, selected: view?.selected, title: snapshot.title,
                               duration: snapshot.duration) else {
            podcastMiss.withLock { $0 = (key, now) }
            return false
        }
        podcastTracks.withLock { keys in
            if keys.count >= videoFilesLimit { keys.removeAll() }
            keys.insert(key)
        }
        logger.notice("vlc: podcast episode, not reported as a song title=\(snapshot.title ?? "", privacy: .public)")
        return true
    }

    /// 正在放的文件是不是视频;找不到开着的媒体文件为 nil。会读盘(同一个文件只读一次),在轮询的后台线程上调。
    static func playingVideo(pid: Int?) -> (path: String, video: Bool)? {
        guard !SourceKnockout.isOut(.playerFile),
              let pid = pid ?? PlayerProcess.pid(bundleID: bundleID).map({ Int($0) }), pid > 0,
              let path = playingMediaPath(ProcessOpenFiles.paths(pid: pid_t(pid))) else { return nil }
        if let known = videoFiles.withLock({ $0[path] }) { return (path, known) }
        let video = isVideoFile(path: path)
        videoFiles.withLock { cache in
            if cache.count >= videoFilesLimit { cache.removeAll() }
            cache[path] = video
        }
        return (path, video)
    }

    /// 读文件里的(歌名, 时长),同一个文件只读一次盘。
    static func cachedTags(path: String) -> (title: String, duration: Double?)? {
        if let known = fileTags.withLock({ $0[path] }) { return known }
        let read = LocalAudioFileTags.read(path: path).map { (title: $0.title, duration: $0.duration) }
        fileTags.withLock { cache in
            if cache.count >= videoFilesLimit { cache.removeAll() }
            cache[path] = .some(read)
        }
        return read
    }

    /// 认出过是视频的那几首(`MediaControlSnapshot.trackKey`)。待播列表(`VLCPlaylist`)按它把写了标签的 MV 也当视频。
    public static func rememberedVideoKeys() -> Set<String> {
        videoTracks.withLock { $0 }
    }

    /// 轮询线程上用:这一份快照的结论。不是 VLC 的交回 `.song`、不动记录。
    public static func classify(_ snapshot: MediaControlSnapshot, now: Date = Date()) -> Verdict {
        guard snapshot.bundleIdentifier == bundleID else { return .song }
        if isRadio(title: snapshot.title, artist: snapshot.artist, duration: snapshot.duration) { return .radio }
        let open = playingVideo(pid: snapshot.processIdentifier)
        let file = open.flatMap { open in
            fileIsThisTrack(path: open.path, title: snapshot.title, artist: snapshot.artist, duration: snapshot.duration,
                            tags: cachedTags(path:)) ? open : nil
        }
        let key = snapshot.trackKey
        if !VLCPlayhead.isFileNameTitle(title: snapshot.title, artist: snapshot.artist),
           file == nil || podcastTracks.withLock({ $0.contains(key) }), podcastEpisode(snapshot, now: now) {
            return .podcast
        }
        let video = videoInput(titleIsVideo: titleIsVideo(title: snapshot.title, artist: snapshot.artist), file: file?.video,
                               remembered: videoTracks.withLock { $0.contains(key) })
        let result = sighting.withLock { s -> Verdict in
            let next = verdict(title: snapshot.title, artist: snapshot.artist, video: video, previous: s, now: now)
            s = next.sighting
            return next.verdict
        }
        if result == .video, file != nil {
            videoTracks.withLock { keys in
                if keys.count >= videoFilesLimit { keys.removeAll() }
                keys.insert(key)
            }
        }
        if result == .video {
            let logKey = file?.path ?? "track:" + key
            let log = loggedVideo.withLock { last -> Bool in
                defer { last = logKey }
                return last != logKey
            }
            if log {
                let name = file.map { URL(fileURLWithPath: $0.path).lastPathComponent }
                    ?? open.map { "- (open: " + URL(fileURLWithPath: $0.path).lastPathComponent + ")" } ?? "-"
                logger.notice("vlc: video, not reported as a song title=\(snapshot.title ?? "", privacy: .public) file=\(name, privacy: .public)")
            }
        } else if result == .song {
            loggedVideo.withLock { $0 = nil }
        }
        return result
    }

    /// 回放测试用:清空记录。
    public static func reset() {
        sighting.withLock { $0 = nil }
        videoFiles.withLock { $0.removeAll() }
        fileTags.withLock { $0.removeAll() }
        videoTracks.withLock { $0.removeAll() }
        loggedVideo.withLock { $0 = nil }
        podcastTracks.withLock { $0.removeAll() }
        podcastMiss.withLock { $0 = nil }
    }
}
