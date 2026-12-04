import Foundation
import os

/// VLC 报给系统的那份不带媒体类型,视频、音频都照它读到的标签报:写了标签的 MV 有歌名有歌手,跟歌一样。
///
/// - 在放视频:按它开着的那个媒体文件认(VLC 只开着正在放的那一个)。扩展名只用于视频的(`videoExtensions`)直接算,
///   MP4 家族(`mp4` / `m4v` / `mov` / `3gp`)看文件里有没有画面轨(`MP4VideoTrack`)。视频一律不当歌,跟 Pine Player、IINA 放视频
///   同一个取舍(02 章决策 191、315)。认出过是视频的那一首(歌名 + 歌手)停下、文件关了之后照算视频,不然停住的那一帧
///   按暂停着的歌留在屏上。没有开着的媒体文件(网络流)不按文件判。
/// - 网络电台:VLC 只往系统报台名(没有歌手、没有时长),流里每首的歌名不报。没有时长又没有歌手的按电台,不当歌
///   (没读标签那一帧除外)。
/// - 第一次放某个文件时它先报一帧歌名是带扩展名的文件名、没有歌手的,约半秒后才换成标签那份:同一个歌名连着见到
///   `fileNameHoldSecs` 以内按「在加载」留住上一首,过了才当成没写标签的文件(没写标签的文件一直这样报)。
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
    private static let loggedVideo = OSAllocatedUnfairLock<String?>(initialState: nil)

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

    /// 轮询线程上用:这一份快照的结论。不是 VLC 的交回 `.song`、不动记录。
    public static func classify(_ snapshot: MediaControlSnapshot, now: Date = Date()) -> Verdict {
        guard snapshot.bundleIdentifier == bundleID else { return .song }
        if isRadio(title: snapshot.title, artist: snapshot.artist, duration: snapshot.duration) { return .radio }
        let file = playingVideo(pid: snapshot.processIdentifier)
        let key = snapshot.trackKey
        let seenAsVideo = file == nil && videoTracks.withLock { $0.contains(key) }
        let result = sighting.withLock { s -> Verdict in
            let next = verdict(title: snapshot.title, artist: snapshot.artist, video: seenAsVideo ? true : file?.video,
                               previous: s, now: now)
            s = next.sighting
            return next.verdict
        }
        if result == .video, file != nil {
            videoTracks.withLock { keys in
                if keys.count >= videoFilesLimit { keys.removeAll() }
                keys.insert(key)
            }
        }
        if result == .video, let file {
            let log = loggedVideo.withLock { last -> Bool in
                defer { last = file.path }
                return last != file.path
            }
            if log {
                logger.notice("vlc: video, not reported as a song title=\(snapshot.title ?? "", privacy: .public) file=\(URL(fileURLWithPath: file.path).lastPathComponent, privacy: .public)")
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
        videoTracks.withLock { $0.removeAll() }
        loggedVideo.withLock { $0 = nil }
    }
}
