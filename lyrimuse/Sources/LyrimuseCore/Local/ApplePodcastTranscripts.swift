import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 「播客」(Apple Podcasts)单集的本机文字稿。引擎读「播客」自己落在本机的 TTML、按句拼成 LRC + 逐字写进回复文件
/// (`lyrimuse-engine/applepodcaststranscript.go`,要「完全磁盘访问」);这里按单集商店 id(系统会话的 `uniqueIdentifier`)
/// 发请求、读回复。有文字稿的单集当有声内容显示(`MediaControlClient.applePodcastsContent` 放行,
/// `LocalPlaybackSource.reloadCurrentLyrics` 拿它当歌词),没有的整个不报。见 02 章决策 350。
public enum ApplePodcastTranscripts {
    public static let requestFileName = "lyrimuse-podcast-transcript-request.json"
    public static let replyFileName = "lyrimuse-podcast-transcript.json"
    /// 同一集没找到时隔这么久再请求一次(文字稿可能晚到;引擎每收到一次请求接着找一分钟)。
    public static let rerequestInterval: TimeInterval = 60
    /// 引擎只认这个版本的回复。
    public static let replySchema = 1

    public struct Transcript: Equatable, Sendable {
        public let episode: String
        public let lrc: String
        public let yrc: String
        public init(episode: String, lrc: String, yrc: String) {
            self.episode = episode
            self.lrc = lrc
            self.yrc = yrc
        }
    }

    private struct Reply: Decodable {
        let schema: Int
        let episode: String
        let found: Bool
        let lrc: String?
        let yrc: String?
    }

    private struct State {
        var directory: URL?
        var requested = ""
        var requestedAt = Date.distantPast
        var replyStamp: (Date, Int)?
        var reply: Transcript?
        /// 放行的那一集:按会话的单集名 + 节目名对上,重载歌词时取它。
        var shown: (title: String, artist: String, transcript: Transcript)?
        var revision = 0
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State())

    /// 单测把请求、回复文件指到临时目录;nil = 数据目录。换目录时清掉记下的状态。
    public static func useDirectory(_ url: URL?) {
        state.withLock { $0 = State(directory: url) }
    }

    /// 回复文件解出来的文字稿;版本不对、没找到、正文空的为 nil(纯函数)。
    public static func decodeReply(_ data: Data) -> Transcript? {
        guard let r = try? JSONDecoder().decode(Reply.self, from: data), r.schema == replySchema, r.found,
              let lrc = r.lrc, !lrc.isEmpty else { return nil }
        return Transcript(episode: r.episode, lrc: lrc, yrc: r.yrc ?? "")
    }

    /// 这一集要不要(再)发请求(纯函数):换了一集就发;同一集没找到的隔 `rerequestInterval` 再发。
    public static func shouldRequest(episode: String, found: Bool, lastRequested: String, lastAt: Date, now: Date) -> Bool {
        if episode != lastRequested { return true }
        return !found && now.timeIntervalSince(lastAt) >= rerequestInterval
    }

    /// 「播客」这一集的文字稿;还没有就按需发请求、返回 nil。在轮询的后台线程上调,每拍一次。
    public static func transcript(episode: Int64?, title: String?, artist: String?, now: Date = Date()) -> Transcript? {
        guard let episode, episode > 0 else { return nil }
        let id = String(episode)
        return state.withLock { s in
            let dir = s.directory ?? LyrimusePaths.configDir
            refreshReply(&s, dir: dir)
            let found = s.reply?.episode == id ? s.reply : nil
            if shouldRequest(episode: id, found: found != nil, lastRequested: s.requested, lastAt: s.requestedAt, now: now) {
                s.requested = id
                s.requestedAt = now
                writeRequest(episode: id, dir: dir)
            }
            guard let found else { return nil }
            let key = (title ?? "", artist ?? "")
            if s.shown?.title != key.0 || s.shown?.artist != key.1 || s.shown?.transcript != found {
                s.shown = (key.0, key.1, found)
                s.revision &+= 1
            }
            return found
        }
    }

    /// 放行的那一集的歌词;不是「播客」或不是放行的那一集为 nil。
    public static func lyrics(bundleID: String?, title: String?, artist: String?) -> EnrichCacheLyrics? {
        guard bundleID == PlaybackPlayer.applePodcasts.bundleIdentifier,
              let shown = state.withLock({ $0.shown }),
              shown.title == (title ?? ""), shown.artist == (artist ?? "") else { return nil }
        return EnrichCacheLyrics(
            lyrics: shown.transcript.lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: shown.transcript.yrc, lyricsBG: "",
            songwriters: [], playerVersions: [:], kanaDonor: "",
            instrumental: false, resolved: true, isCantonese: false, isHokkien: false,
            plainLyrics: "", searchIncomplete: false, storedLyrics: "", lyricsSource: TelemetryLyricSource.subtitles,
            lyricsOrigin: TelemetryLyricSource.local, plainLyricsSource: "")
    }

    /// 放行的那一集每换一次加一,轮询收尾比对它决定要不要重载歌词。
    public static var revision: Int { state.withLock { $0.revision } }

    /// 回复文件变了(修改时间或大小)才重读。
    private static func refreshReply(_ s: inout State, dir: URL) {
        let url = dir.appendingPathComponent(replyFileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date, let size = (attrs[.size] as? NSNumber)?.intValue else {
            s.replyStamp = nil
            s.reply = nil
            return
        }
        if let stamp = s.replyStamp, stamp.0 == mtime, stamp.1 == size { return }
        s.replyStamp = (mtime, size)
        s.reply = FileIO.read(url).flatMap(decodeReply)
    }

    private static func writeRequest(episode: String, dir: URL) {
        guard let data = try? JSONEncoder().encode(["episode": episode]) else { return }
        _ = FileIO.write(data, to: dir.appendingPathComponent(requestFileName))
    }
}
