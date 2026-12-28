import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 「播客」(Apple Podcasts)单集的本机文字稿。引擎读「播客」自己落在本机的 TTML、按句拼成 LRC + 逐字写进回复文件
/// (`lyrimuse-engine/applepodcaststranscript.go`,要「完全磁盘访问」);这里按单集商店 id(系统会话的 `uniqueIdentifier`)
/// 发请求、读回复。有文字稿的单集当有声内容显示(`MediaControlClient.applePodcastsContent` 放行,
/// `LocalPlaybackSource.reloadCurrentLyrics` 拿它当歌词),没有的整个不报。见 02 章决策 350。
/// 插了动态广告的单集,文字稿的时间跟放出来的声音对不上:按 `ApplePodcastAligner` 算出来的对应挪好再给,没算出来的不给。
/// 见 02 章决策 453。
///
/// Spotify 播客单集的文字稿走同一对文件:请求里的 id 是 Spotify 的 22 位单集 id,引擎改读 Spotify 落在本机的那份
/// (`lyrimuse-engine/spotifytranscript.go`)。它没有文字稿时照样显示这一集,只是没有歌词。见 `SpotifyEpisodes`、02 章决策 379。
/// 网页版单集的那份由 App 从页面里读出来写成 `pageFileName`,引擎先看它(`SpotifyWebEpisodeProbe`,02 章决策 383)。
public enum ApplePodcastTranscripts {
    public static let requestFileName = "lyrimuse-podcast-transcript-request.json"
    public static let replyFileName = "lyrimuse-podcast-transcript.json"
    /// 从 Spotify 网页里读出来的那一集,只留最近一份;格式同 Spotify 客户端的缓存,单集 id 在文件头。
    public static let pageFileName = "lyrimuse-podcast-transcript-page.json"
    /// 同一集没找到时隔这么久再请求一次(文字稿可能晚到;引擎每收到一次请求接着找一分钟)。只在放的时候:暂停着接着请求,
    /// 引擎就会一直每 3 秒找一遍。
    public static let rerequestInterval: TimeInterval = 60
    /// 引擎只认这个版本的回复。
    public static let replySchema = 3

    public struct Transcript: Equatable, Sendable {
        public let episode: String
        public let lrc: String
        public let yrc: String
        /// Spotify 本机元数据里单集原来的长度(秒),不含插播广告;「播客」的、读不到的为 nil。
        public let originalDuration: Double?
        /// 文字稿最后一个词或最后一段音乐到哪(秒);「播客」的为 nil。
        public let end: Double?
        /// 最后一句之后放的是文字稿里没有的内容时,这段内容到哪一刻(毫秒,就是会话结尾);不是这样为 nil。
        public let silentUntilMs: Int?
        public init(episode: String, lrc: String, yrc: String, originalDuration: Double? = nil, end: Double? = nil,
                    silentUntilMs: Int? = nil) {
            self.episode = episode
            self.lrc = lrc
            self.yrc = yrc
            self.originalDuration = originalDuration
            self.end = end
            self.silentUntilMs = silentUntilMs
        }
    }

    private struct Reply: Decodable {
        let schema: Int
        let episode: String
        let found: Bool
        let lrc: String?
        let yrc: String?
        let original_ms: Int?
        let end_ms: Int?
        let dur_ms: Int?
        let signature: String?
        let audio: String?
        let audio_exact: Bool?
    }

    private struct Request: Encodable {
        let episode: String
        /// 连同对时用的指纹和音频一起要。
        let align: Bool?
    }

    /// 回复里只给「播客」单集的那几项。
    struct Alignment: Equatable, Sendable {
        /// 文字稿对着的那份原版音频有多长(秒),没写的为 nil。
        var transcriptDuration: Double?
        /// 两份材料都到了才有。
        var material: ApplePodcastAligner.Material?
    }

    private struct State {
        var directory: URL?
        var requested = ""
        var requestedAt = Date.distantPast
        var replyStamp: (Date, Int)?
        var reply: Transcript?
        var alignment = Alignment()
        /// 对时材料请求过没有、为这一集请求了几次。
        var alignRequests = 0
        /// 按对应挪好的那一份,同一集每拍不重挪。
        var moved: (source: Transcript, timeline: PodcastTimeline, result: Transcript)?
        /// 放行的那一集:按会话的单集名 + 节目名对上,重载歌词时取它。
        var shown: (title: String, artist: String, transcript: Transcript)?
        var revision = 0
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State())

    /// 单测把请求、回复文件指到临时目录;nil = 数据目录。换目录时清掉记下的状态。
    public static func useDirectory(_ url: URL?) {
        state.withLock { $0 = State(directory: url) }
        ApplePodcastTranscriptReplyWatch.shared.stop()
    }

    /// 发出请求后引擎写来这一集的文字稿时调一次(在后台队列上),轮询据此马上补一拍,不等下一拍(没在放音乐时一拍 10 秒)。
    /// 盯配置目录的目录事件,只在发出请求后的 `rerequestInterval` 多一点里盯,找到就停。见 02 章决策 351。
    /// 对时算好了也调。
    public static func setReplySink(_ sink: (@Sendable () -> Void)?) {
        ApplePodcastTranscriptReplyWatch.shared.setSink(sink)
        ApplePodcastAligner.shared.setSink(sink)
    }

    /// 正在盯回复文件(单测用)。
    public static var isWatchingReply: Bool { ApplePodcastTranscriptReplyWatch.shared.isWatching }

    /// 回复文件解出来的文字稿;版本不对、没找到、正文空的为 nil(纯函数)。
    public static func decodeReply(_ data: Data) -> Transcript? { decodeFullReply(data)?.transcript }

    static func decodeFullReply(_ data: Data) -> (transcript: Transcript, alignment: Alignment)? {
        guard let r = try? JSONDecoder().decode(Reply.self, from: data), r.schema == replySchema, r.found,
              let lrc = r.lrc, !lrc.isEmpty else { return nil }
        func seconds(_ ms: Int?) -> Double? { ms.flatMap { $0 > 0 ? Double($0) / 1000 : nil } }
        var alignment = Alignment(transcriptDuration: seconds(r.dur_ms))
        if let signature = r.signature, let audio = r.audio, !signature.isEmpty, !audio.isEmpty {
            alignment.material = .init(signature: signature, audio: audio, exact: r.audio_exact ?? false)
        }
        return (Transcript(episode: r.episode, lrc: lrc, yrc: r.yrc ?? "", originalDuration: seconds(r.original_ms), end: seconds(r.end_ms)),
                alignment)
    }

    /// 这一集要不要(再)发请求(纯函数):换了一集就发,暂停着也发一次;同一集没找到的,在放时隔 `rerequestInterval` 再发。
    public static func shouldRequest(episode: String, found: Bool, playing: Bool, lastRequested: String, lastAt: Date, now: Date) -> Bool {
        if episode != lastRequested { return true }
        return !found && playing && now.timeIntervalSince(lastAt) >= rerequestInterval
    }

    /// 「播客」这一集的文字稿,时间已经对着放出来的声音;还没有、或者还对不上就按需发请求、返回 nil。`duration` 是系统会话报的整集长度。
    /// 在轮询的后台线程上调,每拍一次。
    public static func transcript(episode: Int64?, title: String?, artist: String?, playing: Bool, duration: Double?,
                                  now: Date = Date()) -> Transcript? {
        transcript(episode: episode, title: title, artist: artist, playing: playing, duration: duration, now: now, aligner: .shared)
    }

    static func transcript(episode: Int64?, title: String?, artist: String?, playing: Bool, duration: Double?, now: Date,
                           aligner: ApplePodcastAligner) -> Transcript? {
        guard let episode, episode > 0 else { return nil }
        let id = String(episode)
        let key = duration.flatMap { $0 > 0 ? ApplePodcastAligner.Key(episode: id, duration: $0) : nil }
        let wantsMaterial = key.map { aligner.wantsMaterial($0, playing: playing) } ?? false
        let (source, alignment, cached) = state.withLock { s in
            (fetch(&s, id: id, playing: playing, now: now, align: wantsMaterial), s.alignment, s.moved)
        }
        guard let source else {
            withdraw(title: title, artist: artist)
            return nil
        }
        if wantsMaterial, let key, let material = alignment.material { aligner.start(key, material: material) }
        switch ApplePodcastAligner.display(outcome: key.flatMap { aligner.outcome($0) }, sessionDuration: duration,
                                           transcriptDuration: alignment.transcriptDuration) {
        case .hidden:
            withdraw(title: title, artist: artist)
            return nil
        case .original:
            return show(source, title: title, artist: artist)
        case .moved(let timeline):
            if let cached, cached.timeline == timeline, cached.source == source { return show(cached.result, title: title, artist: artist) }
            // 几 MB 的正文在锁外挪:主线程取歌词要拿这把锁。
            let result = timeline.moved(source)
            state.withLock { $0.moved = (source, timeline, result) }
            return show(result, title: title, artist: artist)
        }
    }

    private static func show(_ transcript: Transcript, title: String?, artist: String?) -> Transcript {
        state.withLock { s in
            if s.shown?.title != (title ?? "") || s.shown?.artist != (artist ?? "") || s.shown?.transcript != transcript {
                s.shown = (title ?? "", artist ?? "", transcript)
                s.revision &+= 1
            }
            return transcript
        }
    }

    /// Spotify 单集的文字稿,时间照原样;还没有就按需发请求、返回 nil。单集 id 是字符串。
    public static func transcript(episodeID id: String, title: String?, artist: String?, playing: Bool, now: Date = Date()) -> Transcript? {
        state.withLock { s in
            guard let found = fetch(&s, id: id, playing: playing, now: now) else { return nil }
            let key = (title ?? "", artist ?? "")
            if s.shown?.title != key.0 || s.shown?.artist != key.1 || s.shown?.transcript != found {
                s.shown = (key.0, key.1, found)
                s.revision &+= 1
            }
            return found
        }
    }

    /// 只要文字稿、不显示:时间轴此刻对不上,或者还没看准对不对得上。
    static func prepare(episodeID id: String, playing: Bool, now: Date = Date()) -> Transcript? {
        state.withLock { fetch(&$0, id: id, playing: playing, now: now) }
    }

    /// 引擎手里最近那份回复就是这一集的。只看,不发请求。
    static func holds(episodeID id: String) -> Bool {
        state.withLock { s in
            refreshReply(&s, dir: s.directory ?? LyrimusePaths.configDir)
            return s.reply?.episode == id
        }
    }

    /// 对时材料没到时(音频还没下完)隔 `rerequestInterval` 再要,一集最多要这么多次。
    static let alignRequestLimit = 10

    /// 读回复,没有就按需发请求。`align`:连对时材料一起要。
    private static func fetch(_ s: inout State, id: String, playing: Bool, now: Date, align: Bool = false) -> Transcript? {
        let dir = s.directory ?? LyrimusePaths.configDir
        refreshReply(&s, dir: dir)
        let found = s.reply?.episode == id ? s.reply : nil
        if s.requested != id { s.alignRequests = 0 }
        let materialDue = align && s.alignRequests < alignRequestLimit
            && (s.alignRequests == 0 || now.timeIntervalSince(s.requestedAt) >= rerequestInterval)
        if materialDue || shouldRequest(episode: id, found: found != nil, playing: playing, lastRequested: s.requested,
                                        lastAt: s.requestedAt, now: now) {
            s.requested = id
            s.requestedAt = now
            if align { s.alignRequests += 1 }
            writeRequest(episode: id, align: align, dir: dir)
            ApplePodcastTranscriptReplyWatch.shared.watch(directory: dir, episode: id, align: align,
                                                          until: now.addingTimeInterval(rerequestInterval + 10))
        }
        return found
    }

    /// 网页里读到了这一集的文字稿:写给引擎,下一拍就重新请求,不等 `rerequestInterval`。
    public static func deliverPageTranscript(_ document: Data, episodeID: String) -> Bool {
        state.withLock { s in
            let dir = s.directory ?? LyrimusePaths.configDir
            // 只有属主可读写,跟引擎写的那几份文字稿文件一致。
            guard (try? document.writeSecurely(to: dir.appendingPathComponent(pageFileName))) != nil else { return false }
            if s.requested == episodeID { s.requested = "" }
            return true
        }
    }

    /// 用户去 Spotify 里点「转录」了:下一拍就重新请求,暂停着也一样。
    public static func requestAgain() { state.withLock { $0.requested = "" } }

    /// 这一集的文字稿不再显示(时间轴对不上了);本来就没在显示的不动。
    public static func withdraw(title: String?, artist: String?) {
        state.withLock { s in
            guard let shown = s.shown, shown.title == (title ?? ""), shown.artist == (artist ?? "") else { return }
            s.shown = nil
            s.revision &+= 1
        }
    }

    /// 插了广告的单集按听到的位置显示:`map` 说清播放位置的哪一段差多少,正文的时间照着挪。挪完跟现在显示的一样就不动。
    /// 引擎还没给这一集的文字稿时返回 false。
    @discardableResult
    public static func show(episodeID id: String, title: String?, artist: String?, shiftedBy map: TranscriptOffsetMap) -> Bool {
        state.withLock { s in
            guard let source = s.reply, source.episode == id, !map.segments.isEmpty else { return false }
            let offset: (Double) -> Double = { map.offset(atTranscript: $0) ?? 0 }
            let shifted = Transcript(episode: id, lrc: TranscriptShift.lrc(source.lrc, offset: offset),
                                     yrc: TranscriptShift.yrc(source.yrc, offset: offset))
            let key = (title ?? "", artist ?? "")
            if s.shown?.title != key.0 || s.shown?.artist != key.1 || s.shown?.transcript != shifted {
                s.shown = (key.0, key.1, shifted)
                s.revision &+= 1
            }
            return true
        }
    }

    /// 放行的那一集的歌词;不是「播客」、Spotify 播客单集,或不是放行的那一集为 nil。Spotify 单集没有文字稿时回一份空的(已查完),
    /// 不去歌词缓存里找。
    public static func lyrics(bundleID: String?, title: String?, artist: String?) -> EnrichCacheLyrics? {
        let spotify = SpotifyEpisodes.episode(bundleID: bundleID, title: title, artist: artist) != nil
        guard spotify || bundleID == PlaybackPlayer.applePodcasts.bundleIdentifier else { return nil }
        let shown = state.withLock { $0.shown }
        guard let shown, shown.title == (title ?? ""), shown.artist == (artist ?? "") else {
            return spotify ? spokenLyrics(Transcript(episode: "", lrc: "", yrc: "")) : nil
        }
        return spokenLyrics(shown.transcript)
    }

    private static func spokenLyrics(_ transcript: Transcript) -> EnrichCacheLyrics {
        EnrichCacheLyrics(
            lyrics: transcript.lrc, lyricsTr: "", lyricsRoma: "", lyricsYRC: transcript.yrc, lyricsBG: "",
            songwriters: [], playerVersions: [:], kanaDonor: "",
            instrumental: false, resolved: true, isCantonese: false, isHokkien: false,
            plainLyrics: "", searchIncomplete: false, storedLyrics: "", lyricsSource: TelemetryLyricSource.subtitles,
            lyricsOrigin: TelemetryLyricSource.local, plainLyricsSource: "")
    }

    /// 正在放行的那一份片尾有没有文字稿里没有的内容,见 `Transcript.silentUntilMs`。
    public static func silentUntilMs(bundleID: String?, title: String?, artist: String?) -> Int? {
        guard bundleID == PlaybackPlayer.applePodcasts.bundleIdentifier, let shown = state.withLock({ $0.shown }),
              shown.title == (title ?? ""), shown.artist == (artist ?? "") else { return nil }
        return shown.transcript.silentUntilMs
    }

    /// 放行的那一集每换一次加一,轮询收尾比对它决定要不要重载歌词。
    public static var revision: Int { state.withLock { $0.revision } }

    /// 回复文件变了(修改时间或大小)才重读。
    private static func refreshReply(_ s: inout State, dir: URL) {
        guard let stamp = replyStamp(dir: dir) else {
            s.replyStamp = nil
            s.reply = nil
            s.alignment = Alignment()
            return
        }
        if let old = s.replyStamp, old == stamp { return }
        s.replyStamp = stamp
        let full = FileIO.read(dir.appendingPathComponent(replyFileName)).flatMap(decodeFullReply)
        s.reply = full?.transcript
        s.alignment = full?.alignment ?? Alignment()
    }

    /// 回复文件的修改时间和大小;不在为 nil。
    static func replyStamp(dir: URL) -> (Date, Int)? {
        guard let info = FileIO.fileStat(dir.appendingPathComponent(replyFileName)) else { return nil }
        return (info.modified, info.size)
    }

    private static func writeRequest(episode: String, align: Bool, dir: URL) {
        guard let data = try? JSONEncoder().encode(Request(episode: episode, align: align ? true : nil)) else { return }
        _ = FileIO.write(data, to: dir.appendingPathComponent(requestFileName))
    }
}

/// 发出请求后盯配置目录(引擎原子写会改名,目录项一变就叫醒),回复文件变了、解出来是请求的那一集就调一次 sink 并停下;
/// 要了对时材料的,文字稿到了调一次,材料到了再调一次才停。
/// 到 `until` 还没等到也停,之后靠轮询每拍自己读。目录盯不了就不盯,同样靠轮询。状态只在 `queue` 上读写。
final class ApplePodcastTranscriptReplyWatch: @unchecked Sendable {
    static let shared = ApplePodcastTranscriptReplyWatch()

    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.podcast-transcript-reply", qos: .utility)
    private var watcher: DirectoryChangeWatcher?
    private var directory: URL?
    private var episode = ""
    private var align = false
    private var until = Date.distantPast
    private var lastStamp: (Date, Int)?
    private var generation = 0
    private var sink: (@Sendable () -> Void)?

    func setSink(_ sink: (@Sendable () -> Void)?) {
        queue.async { [self] in self.sink = sink }
    }

    var isWatching: Bool { queue.sync { watcher != nil } }

    func watch(directory: URL, episode: String, align: Bool = false, until: Date) {
        queue.async { [self] in
            if self.directory != directory { cancelWatcher() }
            self.directory = directory
            self.episode = episode
            self.align = align
            self.until = until
            if watcher == nil {
                watcher = DirectoryChangeWatcher(directory: directory, queue: queue,
                                                 onChange: { [weak self] in self?.check() },
                                                 onGone: { [weak self] in self?.cancelWatcher() })
            }
            generation &+= 1
            let current = generation
            queue.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow)) { [weak self] in
                guard let self, self.generation == current else { return }
                self.cancelWatcher()
            }
            // 发请求到这里之间引擎可能已经写好了:当场核对一次。
            lastStamp = nil
            check()
        }
    }

    func stop() {
        queue.sync { cancelWatcher() }
    }

    private func check() {
        guard let directory, Date() < until else {
            cancelWatcher()
            return
        }
        let stamp = ApplePodcastTranscripts.replyStamp(dir: directory)
        if let stamp, let last = lastStamp, stamp == last { return }
        if stamp == nil, lastStamp == nil { return }
        lastStamp = stamp
        guard let data = FileIO.read(directory.appendingPathComponent(ApplePodcastTranscripts.replyFileName)),
              let reply = ApplePodcastTranscripts.decodeFullReply(data), reply.transcript.episode == episode else { return }
        if !align || reply.alignment.material != nil { cancelWatcher() }
        sink?()
    }

    private func cancelWatcher() {
        watcher?.cancel()
        watcher = nil
        directory = nil
    }
}
