import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// QQ 音乐、网易云、酷狗用「打开文件」、酷我从「下载的音乐」、Spotify 从它的「本地文件」列表放本机的音频文件时,以及 foobar2000、Swinsian、Cog、IINA、VLC(只放本机文件,
/// 只开着正在放的那一个;它们自己报的标签已经齐全,这里主要为了拿到路径)、MyGo Music 放本机文件时,按快照里的进程号找到它开着的
/// 那个文件(`ProcessOpenFiles`;快照没带进程号时按 bundle id 找主进程,Spotify 的快照来自脚本、不带):
/// 路径写进播放状态(`local_file`,引擎读同名 .lrc 和文件里的歌词)、没报封面时用这个文件自带的封面(取之前核对它此刻还开着,
/// `playingFilePath`);标签里有歌名时换成标签里的
/// 歌手、歌名、专辑和精确时长(网易云把带扩展名的文件名报成歌名,酷狗不读标签、按文件名拆歌手歌名)。
/// 在线播放时它们开着的是自己的缓存(网易云 `.uc!`、Spotify 没有扩展名的缓存文件,酷我不开文件),不在 `PlayerTitleSplit.audioExtensions`
/// 里,不会认成本机文件;MyGo 插件音源的缓存是带完整标签的 .mp3,按目录排除(`isPlayerCache`)。MyGo、Cog 把多位歌手用「, 」连起来报,
/// 照原样对不上时另按 `joinedArtistsMatch` 认。Spotube 从它的「本地歌曲」放本机文件时也按这套认,6.x 自然连播时会话还停在上一首,
/// 改按开着的那个文件认(`followedFile`)。见 02 章决策 188、196、206、241、248、320、418。
public enum PlayerOpenFile {
    public static let bundleIDs: Set<String> = [
        PlaybackPlayer.qqMusic.bundleIdentifier, PlaybackPlayer.netease.bundleIdentifier,
        PlaybackPlayer.kugou.bundleIdentifier, PlaybackPlayer.spotify.bundleIdentifier,
        PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.swinsian.bundleIdentifier,
        PlaybackPlayer.mygoMusic.bundleIdentifier, PlaybackPlayer.kuwo.bundleIdentifier,
        PlaybackPlayer.cog.bundleIdentifier, PlaybackPlayer.iina.bundleIdentifier,
        PlaybackPlayer.vlc.bundleIdentifier, PlaybackPlayer.spotube.bundleIdentifier,
    ]

    /// 没写歌名的文件报成不带扩展名的文件名的播放器(`fileNameIdentity` 的 `acceptsBaseName`)。
    static let baseNameBundleIDs: Set<String> = [
        PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.swinsian.bundleIdentifier,
        PlaybackPlayer.mygoMusic.bundleIdentifier,
    ]

    /// 只开着正在放的那一个文件的播放器:命中按(歌手、歌名)记下的文件时再核它此刻还开着,开着别的音频文件就重找
    /// (同一首的几个文件前后接着放,标签和时长都一样,`local_file` 要跟着换)。重找对不上时照旧用记下的。
    /// 一个音频文件都没开着(经网络放同一首、已经停了)时不交记下的文件(`currentFilePath`),再开着它时恢复。见 02 章决策 341、343、344。
    public static let checksPlayingFileBundleIDs: Set<String> = [
        PlaybackPlayer.vlc.bundleIdentifier, PlaybackPlayer.iina.bundleIdentifier,
    ]

    /// 把标签里的多位歌手用「, 」连起来报的播放器(`joinedArtistsMatch`)。
    public static let joinedArtistsBundleIDs: Set<String> = [
        PlaybackPlayer.mygoMusic.bundleIdentifier, PlaybackPlayer.cog.bundleIdentifier,
        PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.spotube.bundleIdentifier,
    ]

    /// 播放器放在线音源时开着的缓存文件:MyGo 插件音源下到 `~/Library/Caches/MyGo Music/songs/`,文件带完整标签、按标签对得上,
    /// 不算本机文件(不交引擎读 .lrc、不拿正在下的文件估时长)。Spotube 的在线音源同样先下到 `~/Library/Caches/Spotube/`(5.x 是 `oss.krtirtho.spotube/`);
    /// 缓存目录能在它的设置里换,换到哪儿里面都有一份 `cache_index.json`;下载时先写进临时目录的 `spotube_downloads/`。
    /// 前缀直接认的缓存目录,不用查盘。
    private static func hasKnownCachePrefix(_ path: String) -> Bool {
        path.contains("/Library/Caches/MyGo Music/") || path.contains("/Library/Caches/Spotube/")
            || path.contains("/Library/Caches/\(SpotubePlayerInfo.legacyBundleID)/") || path.contains("/spotube_downloads/")
    }

    /// 生产用:前缀之外靠所在目录有没有 `cache_index.json` 判,按目录记住、不每拍查盘(决策 433:每个目录看一次)。
    public static func isPlayerCache(_ path: String) -> Bool {
        if hasKnownCachePrefix(path) { return true }
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        return cacheIndexMemo.withLock { memo in
            cachedDirHasIndex(dir: dir, memo: &memo, now: Date()) {
                FileManager.default.fileExists(atPath: URL(fileURLWithPath: $0).appendingPathComponent("cache_index.json").path)
            }
        }
    }

    /// `fileExists` 注入那份索引在不在(selftest 用),不走目录 memo。
    public static func isPlayerCache(_ path: String, fileExists: (String) -> Bool) -> Bool {
        hasKnownCachePrefix(path)
            || fileExists(URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("cache_index.json").path)
    }

    /// 目录里有没有索引:标着「有」就不再查盘(缓存目录不会丢索引);标着「没有」且还在短时窗口内也不查;否则查。纯函数,selftest 覆盖。
    public static func cacheIndexNeedsProbe(cached: (exists: Bool, checkedAt: Date)?, now: Date,
                                            negativeTTL: TimeInterval = cacheIndexNegativeTTL) -> Bool {
        guard let cached else { return true }
        if cached.exists { return false }
        return now.timeIntervalSince(cached.checkedAt) >= negativeTTL
    }

    /// 按 memo 省查盘地判一个目录有没有索引,`probe` 真正读盘。纯函数,selftest 覆盖。
    public static func cachedDirHasIndex(dir: String, memo: inout [String: (exists: Bool, checkedAt: Date)], now: Date,
                                         negativeTTL: TimeInterval = cacheIndexNegativeTTL, probe: (String) -> Bool) -> Bool {
        if let cached = memo[dir], !cacheIndexNeedsProbe(cached: cached, now: now, negativeTTL: negativeTTL) { return cached.exists }
        let exists = probe(dir)
        memo[dir] = (exists, now)
        return exists
    }

    public static let cacheIndexNegativeTTL: TimeInterval = 60
    private static let cacheIndexMemo = OSAllocatedUnfairLock<[String: (exists: Bool, checkedAt: Date)]>(initialState: [:])

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "player-file")

    /// 播放器报的这一首是不是这个文件。三种报法都认:标签里的歌名(QQ;报了歌手时还得跟标签一致)、带或不带扩展名的
    /// 文件名(网易云)、文件名在第一个 `-` 处拆开去掉空白的歌手和歌名(酷狗)。两边连续空白压成一个比;两边都有时长时差
    /// 1.5 秒以内。`underscoresControls`:标签先照 `underscoringControls` 换过再比(foobar2000)。
    /// 按 GBK / Big5 存的老标签,AudioToolbox 按 Latin-1 解成乱码,播放器的解法不一定一样,三种都认(`sameTag`):乱码原样相同、
    /// 标签按 Windows-1252 显示后相同(foobar2000,0x80~0x9F 跟 Latin-1 不同)、两边各自还原乱码后相同(播放器自己解出了中文)。
    /// 见 02 章决策 260。标签存了几份值、报的不是原样的另由 `repeatsMatch` 认。纯函数,selftest 覆盖。
    public static func fileMatches(reportedArtist: String, reportedTitle: String, reportedDuration: Double?,
                                   tags: LocalAudioFileTags?, fileName: String, underscoresControls: Bool = false) -> Bool {
        if let reportedDuration, let duration = tags?.duration, abs(duration - reportedDuration) > 1.5 { return false }
        let title = PlayerTitleSplit.collapsedWhitespace(reportedTitle)
        let artist = PlayerTitleSplit.collapsedWhitespace(reportedArtist)
        guard !title.isEmpty else { return false }
        func shown(_ tag: String) -> String {
            PlayerTitleSplit.collapsedWhitespace(underscoresControls ? underscoringControls(tag) : tag)
        }
        if let tags, !tags.title.isEmpty, sameTag(artist: shown(tags.artist), title: shown(tags.title), reportedArtist: artist,
                                                  reportedTitle: title) { return true }
        let base = PlayerTitleSplit.strippingAudioExtension(fileName)
        if title == PlayerTitleSplit.collapsedWhitespace(fileName) || title == PlayerTitleSplit.collapsedWhitespace(base) {
            return true
        }
        if let dash = base.firstIndex(of: "-") {
            let left = PlayerTitleSplit.collapsedWhitespace(String(base[..<dash]))
            let right = PlayerTitleSplit.collapsedWhitespace(String(base[base.index(after: dash)...]))
            if !left.isEmpty, left == artist, right == title { return true }
        }
        return false
    }

    /// 标签存了几份值(「;」连着一份乱码、一份正常文字)、播放器报的不是标签原样时认这个文件:两边按同一个判据收成一份后相同
    /// (`RepeatedTagValues.sameTrack`),时长照 `fileMatches` 核。比 `fileMatches` 宽,`matchingOpenFile` 只在开着的文件里只有一个
    /// 这样对得上时才用。见 02 章决策 319。纯函数,selftest 覆盖。
    public static func repeatsMatch(reportedArtist: String, reportedTitle: String, reportedDuration: Double?,
                                    tags: LocalAudioFileTags?) -> Bool {
        guard let tags, !tags.title.isEmpty else { return false }
        if let reportedDuration, let duration = tags.duration, abs(duration - reportedDuration) > 1.5 { return false }
        let title = PlayerTitleSplit.collapsedWhitespace(reportedTitle)
        guard !title.isEmpty else { return false }
        let fixed = PlayerTitleSplit.repairingCJKMojibake([PlayerTitleSplit.collapsedWhitespace(tags.artist),
                                                           PlayerTitleSplit.collapsedWhitespace(tags.title)])
        return RepeatedTagValues.sameTrack(tagArtist: fixed[0], tagTitle: fixed[1],
                                           reportedArtist: PlayerTitleSplit.collapsedWhitespace(reportedArtist), reportedTitle: title)
    }

    /// 播放器报的歌手是标签里的几位用「, 」连起来的、歌名相同时认这个文件,时长照 `fileMatches` 核,歌手不分大小写。两种连法:
    /// 标签按 `joinedArtists` 拆开再连起来跟报的相同(MyGo);报的以标签那份加「, 」开头(Cog:一栏存了几个值,ID3v2.4 文本帧里
    /// 用 0 字节隔开的、FLAC 的几条 ARTIST,AudioToolbox 只读出第一个)。比 `fileMatches` 宽,`matchingOpenFile` 只在照原样、
    /// 按多值标签收过都对不上、开着的文件里只有一个这样对得上时才用,认上后歌手留播放器报的那份。见 02 章决策 320。纯函数,selftest 覆盖。
    public static func joinedArtistsMatch(reportedArtist: String, reportedTitle: String, reportedDuration: Double?,
                                          tags: LocalAudioFileTags?) -> Bool {
        guard let tags, !tags.title.isEmpty else { return false }
        if let reportedDuration, let duration = tags.duration, abs(duration - reportedDuration) > 1.5 { return false }
        let title = PlayerTitleSplit.collapsedWhitespace(reportedTitle)
        guard !title.isEmpty, title == PlayerTitleSplit.collapsedWhitespace(tags.title) else { return false }
        let reported = PlayerTitleSplit.collapsedWhitespace(reportedArtist).lowercased()
        let tag = PlayerTitleSplit.collapsedWhitespace(tags.artist).lowercased()
        guard !reported.isEmpty, !tag.isEmpty, reported != tag else { return false }
        return joinedArtists(tag) == reported || reported.hasPrefix(tag + ", ")
    }

    /// 标签里的歌手按 MyGo 的分隔符(` / `、`;`、`、`、` feat. `、` ft. `,不分大小写)拆开,去掉首尾空白、空的和重复的
    /// (不分大小写,留先出现的),再用「, 」连起来。不按「,」拆:「Earth, Wind & Fire」是一位。纯函数,selftest 覆盖。
    public static func joinedArtists(_ tag: String) -> String {
        var text = tag
        for separator in [" / ", ";", "、", " feat. ", " ft. "] {
            text = text.replacingOccurrences(of: separator, with: "\u{1F}", options: .caseInsensitive)
        }
        var names: [String] = [], seen: Set<String> = []
        for part in text.split(separator: "\u{1F}") {
            let name = part.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, seen.insert(name.lowercased()).inserted { names.append(name) }
        }
        return names.joined(separator: ", ")
    }

    /// 文件标签的歌手、歌名跟播放器报的是同一串;`reportedArtist` 为空时只比歌名。见 `fileMatches`。
    static func sameTag(artist: String, title: String, reportedArtist: String, reportedTitle: String) -> Bool {
        func same(_ tag: String, _ reported: String) -> Bool {
            tag == reported || PlayerTitleSplit.windows1252Shown(tag) == reported
        }
        if same(title, reportedTitle), reportedArtist.isEmpty || same(artist, reportedArtist) { return true }
        let fixed = PlayerTitleSplit.repairingCJKMojibake([artist, title])
        let fixedReported = PlayerTitleSplit.repairingCJKMojibake([reportedArtist, reportedTitle])
        return fixed[1] == fixedReported[1] && (reportedArtist.isEmpty || fixed[0] == fixedReported[0])
    }

    /// foobar2000 报标签时每个控制字符(换行、回车、制表符)各换成一个 `_`(`\r\n` 是两个),见 02 章决策 210。纯函数,selftest 覆盖。
    public static func underscoringControls(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { out.append(scalar.value < 0x20 ? "_" : scalar) }
        return String(out)
    }

    /// 没写歌名的文件、播放器把带扩展名的文件名报成歌名时(网易云;`acceptsBaseName` 时不带扩展名的也认,foobar2000):
    /// 去掉扩展名和音轨号,按第一个 ` - ` 拆成歌手和歌名(播放器报了歌手就用它报的)。别的报法原样留着,返回 nil。纯函数,selftest 覆盖。
    public static func fileNameIdentity(reportedArtist: String, reportedTitle: String, fileName: String,
                                        duration: Double?, acceptsBaseName: Bool = false) -> PlayerTitleSplit.FileIdentity? {
        let base = PlayerTitleSplit.strippingAudioExtension(fileName)
        let reported = PlayerTitleSplit.collapsedWhitespace(reportedTitle)
        guard base != fileName,
              reported == PlayerTitleSplit.collapsedWhitespace(fileName)
                || (acceptsBaseName && reported == PlayerTitleSplit.collapsedWhitespace(base)) else { return nil }
        let name = PlayerTitleSplit.repairingCJKMojibake(PlayerTitleSplit.strippingTrackNumber(base))
        var artist = reportedArtist.trimmingCharacters(in: .whitespaces), title = name
        if let dash = name.range(of: " - ") {
            let left = name[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = PlayerTitleSplit.strippingTrackNumber(name[dash.upperBound...].trimmingCharacters(in: .whitespaces))
            if !left.isEmpty, !right.isEmpty {
                title = right
                if artist.isEmpty { artist = left }
            }
        }
        return PlayerTitleSplit.FileIdentity(artist: artist, title: title, album: "", duration: duration)
    }

    private struct CacheEntry: Sendable {
        var identity: PlayerTitleSplit.FileIdentity?
        var path: String?
        var checkedAt: Date
        var attempts: Int
        /// 找的时候问的那个进程。
        var pid: Int32
        /// 记下的文件此刻没在放:在放网络流,或 `checksPlayingFileBundleIDs` 那几家一个音频文件都没开着。这时不交
        /// `local_file`,标签身份照用。
        var closed = false
        /// 记下的文件换成了别的、重找也对不上时,当时开着的那组音频文件。开着的还是这一组就不再重找(见 02 章决策 347)。
        var unmatchedOpen: [String]?
        /// 取封面时记下的文件没开着、开着别的而重找过一次的结果。开着的还是这一组就照用,不再重找(见 02 章决策 348)。
        var artworkLookUp: ArtworkLookUp?
    }

    /// 取封面时重找那一次:当时开着的那组音频文件,和对上的文件(对不上为 nil)。
    public struct ArtworkLookUp: Equatable, Sendable {
        public var open: [String]
        public var path: String?

        public init(open: [String], path: String?) {
            self.open = open
            self.path = path
        }
    }

    /// 按播放器报的(歌手、歌名)记,同一首每拍不重复读盘;没找到的按 `PlayerTitleSplit.shouldLookUpFile` 的节奏再找,
    /// 找到过的报的时长跟文件对不上时重找(`cachedFileMatches`)。
    private static let cache = OSAllocatedUnfairLock<[String: CacheEntry]>(initialState: [:])

    private static func cacheKey(artist: String?, title: String) -> String { (artist ?? "") + "\u{1F}" + title }

    /// MyGo 上一拍的 `mygoLookUpKey`;变了就重找。
    private static let lastMyGoKey = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// `applied` 最近一次按开着的文件认的那一首的缓存键。同一首几份文件各记了一条时,`currentFilePath` 先认它(见 02 章决策 347)。
    private static let lastAppliedKey = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// MyGo 同一首(歌手、歌名)重找之后对上的文件变了(本机文件和插件音源前后接着放,曲目身份不变、换歌的回读不会来)。
    /// 在轮询的后台线程上发。
    public static let mygoSourceChangedNotification = Notification.Name("lyrimuse.playerOpenFile.mygoSourceChanged")

    /// MyGo 这一拍拿来判「换没换、要不要重找开着的文件」的键:(歌手、歌名)加系统会话这一条的标识。同名同歌手的本机文件和插件
    /// 音源前后接着放时只有后者变;暂停、跳转也会换标识,多找一次,结果不变。见 02 章决策 252。
    public static func mygoLookUpKey(trackKey: String, item: String?) -> String {
        trackKey + "\u{1F}" + (item ?? "")
    }

    /// 重找之后要不要报「对上的文件变了」:这一首之前找过(`previous` 非 nil),且这次对上的路径跟上次不同。
    public static func sourceChanged(previous: String??, found: String?) -> Bool {
        guard let previous else { return false }
        return previous != found
    }

    /// 在放网络流,不按开着的文件认:Cog 时长报 0(`CogStream.isNetworkStream`);foobar2000 没有正数时长(放流不报时长,
    /// 本地文件都报,`PlayerTitleSplit.isStream`)。别的播放器为 false。纯函数,selftest 覆盖。见 02 章决策 275、277。
    public static func playsNetworkStream(bundleID: String?, duration: Double?) -> Bool {
        if bundleID == PlaybackPlayer.foobar2000.bundleIdentifier || bundleID == PlaybackPlayer.vlc.bundleIdentifier {
            return PlayerTitleSplit.isStream(duration: duration)
        }
        return CogStream.isNetworkStream(bundleID: bundleID, duration: duration)
    }

    /// 换到快照上:对上了开着的文件、标签里有歌名就换成标签那份;都不用换时原样返回。会读盘(同一首只读一次),在轮询的后台线程上调。
    public static func applied(to snapshot: MediaControlSnapshot?, now: Date = Date()) -> MediaControlSnapshot? {
        guard let snapshot, !SourceKnockout.isOut(.playerFile), let bundleID = snapshot.bundleIdentifier, bundleIDs.contains(bundleID),
              let title = snapshot.title, !title.isEmpty else { return snapshot }
        // 放网络流时没有开着的文件:按(歌手、歌名)记下的本机文件跟电台里的歌同名时,别把它的时长和标签套上去
        // (`cachedFileMatches` 在流没报时长时算对上;Cog 那份有曲长没位置,下游每拍按 0 秒重锚),也别把它的路径交出去。
        guard !playsNetworkStream(bundleID: bundleID, duration: snapshot.duration) else {
            noteFileClosed(key: cacheKey(artist: snapshot.artist, title: title), true)
            return snapshot
        }
        if FoobarMobileNowPlaying.isReporting(bundleID) {
            let file = FoobarMobileNowPlaying.identity(artist: snapshot.artist, title: title, playing: snapshot.playing) {
                (snapshot.processIdentifier).map { pid in
                    PlayerTitleSplit.openAudioPaths(pid: pid_t(pid)).map { URL(fileURLWithPath: $0).lastPathComponent }
                } ?? []
            }
            return file.map { renamed(snapshot, to: $0) } ?? snapshot
        }
        lastAppliedKey.withLock { $0 = cacheKey(artist: snapshot.artist, title: title) }
        guard let file = fileIdentity(artist: snapshot.artist, title: title, duration: snapshot.duration,
                                      pid: snapshot.processIdentifier ?? PlayerProcess.pid(bundleID: bundleID).map { Int($0) },
                                      foobar: bundleID == PlaybackPlayer.foobar2000.bundleIdentifier,
                                      baseName: baseNameBundleIDs.contains(bundleID),
                                      mygo: bundleID == PlaybackPlayer.mygoMusic.bundleIdentifier, item: snapshot.nowPlayingItemID,
                                      collapsesDuplicateValues: bundleID == IINAPlayerInfo.bundleID,
                                      checksPlayingFile: checksPlayingFileBundleIDs.contains(bundleID),
                                      joinsArtists: joinedArtistsBundleIDs.contains(bundleID), now: now) else {
            return SpotubePlayerInfo.needsCorrection(bundleID: bundleID) ? followingOpenFile(snapshot, title: title, now: now).snapshot : snapshot
        }
        if SpotubePlayerInfo.needsCorrection(bundleID: bundleID) {
            let following = followingOpenFile(snapshot, title: title, now: now)
            guard following.reportedIsPlaying else { return following.snapshot }
        }
        return renamed(snapshot, to: file)
    }

    private static func renamed(_ snapshot: MediaControlSnapshot, to file: PlayerTitleSplit.FileIdentity) -> MediaControlSnapshot {
        var out = snapshot.withTitle(file.title)
        if !file.artist.isEmpty { out = out.withArtist(file.artist) }
        if !file.album.isEmpty { out = out.withAlbum(file.album) }
        if let duration = file.duration { out = out.withDuration(duration) }
        out.republishDueBy = snapshot.republishDueBy
        return out
    }

    /// Spotube 会话报的那一首(`key`)没跟着换时正在按哪个文件认;会话报的就是在放的时为 nil。
    private struct Followed: Sendable {
        var state: SpotubePlayerInfo.FollowState
        var identity: PlayerTitleSplit.FileIdentity?
    }

    private static let followed = OSAllocatedUnfairLock<Followed?>(initialState: nil)

    /// Spotube 会话没跟着换到下一首时,快照换成此刻开着的那个文件的身份;`reportedIsPlaying`:在放的就是会话报的那个本机文件
    /// (同名同歌手的在线歌曲不是)。会读盘。
    private static func followingOpenFile(_ snapshot: MediaControlSnapshot, title: String, now: Date)
        -> (snapshot: MediaControlSnapshot, reportedIsPlaying: Bool) {
        let key = cacheKey(artist: snapshot.artist, title: title)
        guard let file = followedFile(key: key, playing: snapshot.playing, elapsed: snapshot.elapsedTime,
                                      pid: snapshot.processIdentifier ?? PlayerProcess.pid(bundleID: SpotubePlayerInfo.bundleID).map { Int($0) },
                                      now: now) else {
            return (snapshot, followed.withLock { $0?.state.settled ?? false })
        }
        var out = snapshot.withTitle(file.title).withArtist(file.artist).withAlbum(file.album)
        if let duration = file.duration { out = out.withDuration(duration) }
        out.republishDueBy = snapshot.republishDueBy
        return (out, false)
    }

    private static let spotubeQueue = OSAllocatedUnfairLock<(modified: Date, path: String?)?>(initialState: nil)

    /// Spotube 队列里当前这首的本机路径;队列文件没变过不重读。
    private static func spotubeQueuedLocalPath() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Spotube/spotube_audio_player_queue.preferences_pb")
        guard let modified = FileIO.modificationDate(url) else { return nil }
        if let known = spotubeQueue.withLock({ $0 }), known.modified == modified { return known.path }
        let path = FileIO.read(url).flatMap(SpotubePlayerInfo.queuedLocalPath)
        spotubeQueue.withLock { $0 = (modified, path) }
        return path
    }

    /// 核 Spotube 会话报的这一首的文件此刻还开着没有(`fileIdentity` 刚按它找过),没开着、开着别的本机文件时按那个认
    /// (`SpotubePlayerInfo.follow`),返回那个文件的身份。会读盘。
    private static func followedFile(key: String, playing: Bool?, elapsed: Double?, pid: Int?, now: Date) -> PlayerTitleSplit.FileIdentity? {
        // 停着时文件不会换,同一首看过一次就不再看它开着哪些。
        let known = followed.withLock { $0?.state.key == key ? $0 : nil }
        if playing != true, let known { return known.state.following == nil ? nil : known.identity }
        guard let pid, pid > 0 else { return nil }
        let engine = SpotubePlayerInfo.audioEngine(pid: pid, bundleID: SpotubePlayerInfo.bundleID)
        let audio = PlayerTitleSplit.openAudioPaths(pid: pid_t(pid))
        // 开着的只有缓存文件时才去看队列:多半是流媒体,从「本地」里点开缓存文件夹放的才是本机文件。
        let queued = engine == .vlc && !audio.isEmpty && audio.allSatisfy({ isPlayerCache($0) }) ? spotubeQueuedLocalPath() : nil
        let open = SpotubePlayerInfo.localOpen(audio, queued: queued, isCache: { isPlayerCache($0) })
        let reportedPath = queued ?? cache.withLock { $0[key]?.path }
        let previous = followed.withLock { $0 }
        let state = SpotubePlayerInfo.follow(key: key, reportedOpen: reportedPath.map(open.contains) ?? false, open: open,
                                             elapsed: elapsed, now: now, engine: engine, state: previous?.state)
        guard let path = state.following else {
            followed.withLock { $0 = Followed(state: state) }
            return nil
        }
        if previous?.state.following == path, let identity = previous?.identity {
            followed.withLock { $0 = Followed(state: state, identity: identity) }
            return identity
        }
        let identity = SpotubePlayerInfo.identity(path: path, tags: LocalAudioFileTags.read(path: path))
        followed.withLock { $0 = Followed(state: state, identity: identity) }
        logger.notice("player file: the session still names the previous track, following \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public)")
        return identity
    }

    /// 会话报的是这一首、却在按别的文件认时,那个文件的路径和身份。
    private static func followedFile(bundleID: String, rawArtist: String?, rawTitle: String)
        -> (path: String, identity: PlayerTitleSplit.FileIdentity)? {
        guard SpotubePlayerInfo.needsCorrection(bundleID: bundleID),
              let now = followed.withLock({ $0 }), now.state.key == cacheKey(artist: rawArtist, title: rawTitle),
              let path = now.state.following, let identity = now.identity else { return nil }
        return (path, identity)
    }

    /// `pid` 只在要读盘时才取(缓存命中时不找进程)。`foobar`:标签里的控制字符按 `_` 比;`baseName`:不带扩展名的文件名也拆。
    /// `mygo`:MyGo 放过的本机文件一直开着,插件音源放同名同歌手的歌时按(歌手、歌名)记的那份会认错:每换一首重找一次,
    /// 缓存目录里开着的文件对得上这一首就是插件音源、不算本机文件(`matchingOpenFile`)。见 02 章决策 251。
    /// `item`:系统会话这一条的标识,MyGo 按 `mygoLookUpKey` 判换没换。标签身份已按严的判据收过多值(`PlayerTitleSplit.identity(from:)`);
    /// `collapsesDuplicateValues`:再按 IINA 那套宽的收一遍(同一份写两遍也收,`IINAPlayerInfo.collapsingDuplicateValues`)。
    /// `joinsArtists`:报的歌手是标签里的几位用「, 」连起来的也认(`joinedArtistsMatch`)。
    /// `checksPlayingFile`:命中记下的文件时核它还开着,开着别的音频文件就重找,一个都没开着就记成没在放(`checksPlayingFileBundleIDs`)。
    /// 别的播放器不放网络流时都算记下的文件在放。
    static func fileIdentity(artist: String?, title: String, duration: Double?, pid: @autoclosure () -> Int?,
                             foobar: Bool = false, baseName: Bool = false, mygo: Bool = false, item: String? = nil,
                             collapsesDuplicateValues: Bool = false, checksPlayingFile: Bool = false,
                             joinsArtists: Bool = false,
                             now: Date = Date()) -> PlayerTitleSplit.FileIdentity? {
        let key = cacheKey(artist: artist, title: title)
        let lookUpKey = mygoLookUpKey(trackKey: key, item: item)
        let newTrack = mygo && lastMyGoKey.withLock { last in
            defer { last = lookUpKey }
            return last != lookUpKey
        }
        var replacedHit: CacheEntry?
        var replacedOpen: [String] = []
        if !newTrack, let hit = cache.withLock({ $0[key] }),
           !PlayerTitleSplit.shouldLookUpFile(found: hit.path != nil, attempts: hit.attempts,
                                              sinceChecked: now.timeIntervalSince(hit.checkedAt)),
           hit.path == nil || cachedFileMatches(fileDuration: hit.identity?.duration, reportedDuration: duration) {
            let (state, open) = checksPlayingFile ? playingFile(hit, pid: pid()) : (.open, [])
            guard state == .replaced else {
                noteFileClosed(key: key, state == .closed)
                return hit.identity
            }
            if hit.unmatchedOpen == open { return hit.identity }
            replacedHit = hit
            replacedOpen = open
        }
        guard let pid = pid(), pid > 0 else { return nil }
        var found = lookUp(artist: artist ?? "", title: title, duration: duration, pid: pid_t(pid), foobar: foobar,
                           baseName: baseName, skipsWhenCacheMatches: mygo, joinsArtists: joinsArtists)
        // 放完那一拍开着的已经是下一首:这一首对不上开着的文件,留着记下的,别把它清成「没找到」再等一轮重试
        if let replacedHit, found == nil {
            cache.withLock { $0[key]?.unmatchedOpen = replacedOpen }
            return replacedHit.identity
        }
        if collapsesDuplicateValues, let identity = found?.identity {
            found?.identity = IINAPlayerInfo.collapsingDuplicateValues(identity)
        }
        let previousPath: String?? = cache.withLock { entries in
            if entries.count > 64 { entries.removeAll() }
            let previous = entries[key]
            let attempts = (previous?.attempts ?? 0) >= PlayerTitleSplit.maxAttempts ? 1 : (previous?.attempts ?? 0) + 1
            entries[key] = CacheEntry(identity: found?.identity, path: found?.path, checkedAt: now, attempts: attempts,
                                      pid: Int32(pid))
            return previous.map { $0.path }
        }
        if mygo, sourceChanged(previous: previousPath, found: found?.path) {
            NotificationCenter.default.post(name: mygoSourceChangedNotification, object: nil)
        }
        return found?.identity
    }

    /// 记下的文件此刻在不在放。
    public enum PlayingFileState: Equatable, Sendable {
        /// 还开着,或核不了(没记下文件、问不到进程)。
        case open
        /// 一个音频文件都没开着:经网络放同一首、已经停了。
        case closed
        /// 开着别的音频文件:同一首换了文件,或放完那一拍开着的已经是下一首。
        case replaced
    }

    /// 记下的文件跟此刻开着的音频文件比。纯函数,selftest 覆盖。
    public static func playingFileState(cachedPath: String, openAudioPaths: [String]) -> PlayingFileState {
        if openAudioPaths.contains(cachedPath) { return .open }
        return openAudioPaths.isEmpty ? .closed : .replaced
    }

    /// 命中缓存时记下的文件此刻在不在放,和此刻开着的音频文件。没记下文件、问不到进程时算 `.open`。
    private static func playingFile(_ hit: CacheEntry, pid: Int?) -> (state: PlayingFileState, open: [String]) {
        guard let path = hit.path else { return (.open, []) }
        let owner = pid.map { pid_t($0) } ?? hit.pid
        guard owner > 0 else { return (.open, []) }
        let open = PlayerTitleSplit.openAudioPaths(pid: owner)
        return (playingFileState(cachedPath: path, openAudioPaths: open), open)
    }

    /// 记下这一首的文件此刻在不在放;变了记一行日志。没记下过文件的不动。
    private static func noteFileClosed(key: String, _ closed: Bool) {
        let changed: String? = cache.withLock { entries in
            guard let entry = entries[key], let path = entry.path, entry.closed != closed else { return nil }
            entries[key]?.closed = closed
            return path
        }
        guard let changed else { return }
        let name = URL(fileURLWithPath: changed).lastPathComponent
        if closed {
            logger.notice("player file: \(name, privacy: .public) is not playing now, local_file withheld")
        } else {
            logger.notice("player file: \(name, privacy: .public) is playing again")
        }
    }

    /// 按(歌手、歌名)记下的文件还是不是报的这一首:两边都有时长时差在 1.5 秒以内(同 `fileMatches`)。同名同歌手的单曲版和专辑版
    /// 前后接着放时,记下的是前一个。纯函数,selftest 覆盖。
    public static func cachedFileMatches(fileDuration: Double?, reportedDuration: Double?) -> Bool {
        guard let fileDuration, let reportedDuration, fileDuration > 0, reportedDuration > 0 else { return true }
        return abs(fileDuration - reportedDuration) <= 1.5
    }

    /// 取封面用的那个文件:按(歌手、歌名)记下的文件此刻还开着才算;记下的没开着、开着别的音频文件时当场重找一次(同名同歌手的
    /// 另一个文件),结果记进 `CacheEntry.artworkLookUp`。一个音频文件都没开着(在线播放同名的歌、已经停了)为 nil,不挂记下的那个
    /// 文件的封面。会读盘,别在主线程调。
    public static func playingFilePath(bundleID: String?, rawArtist: String?, rawTitle: String?) -> String? {
        guard !SourceKnockout.isOut(.playerFile), let bundleID, bundleIDs.contains(bundleID), let rawTitle,
              !FoobarMobileNowPlaying.isReporting(bundleID) else { return nil }
        if let now = followedFile(bundleID: bundleID, rawArtist: rawArtist, rawTitle: rawTitle) { return now.path }
        let key = cacheKey(artist: rawArtist, title: rawTitle)
        guard let entry = cache.withLock({ $0[key] }), let cached = entry.path else { return nil }
        let audio = PlayerTitleSplit.openAudioPaths(pid: entry.pid)
        return playingFile(cachedPath: cached, openAudioPaths: audio, last: entry.artworkLookUp) {
            let found = lookUp(artist: rawArtist ?? "", title: rawTitle, duration: nil, pid: entry.pid,
                               foobar: bundleID == PlaybackPlayer.foobar2000.bundleIdentifier,
                               baseName: baseNameBundleIDs.contains(bundleID),
                               skipsWhenCacheMatches: bundleID == PlaybackPlayer.mygoMusic.bundleIdentifier,
                               joinsArtists: joinedArtistsBundleIDs.contains(bundleID))?.path
            cache.withLock { entries in
                guard entries[key]?.path == cached else { return }
                entries[key]?.artworkLookUp = ArtworkLookUp(open: audio, path: found)
            }
            return found
        }
    }

    /// 记下的文件还开着就用它;一个音频文件都没开着为 nil;开着别的就交给 `lookUp` 重找,开着的跟上次重找时(`last`)是同一组就用
    /// 上次的结果。纯函数,selftest 覆盖。
    public static func playingFile(cachedPath: String, openAudioPaths: [String], last: ArtworkLookUp? = nil,
                                   lookUp: () -> String?) -> String? {
        if openAudioPaths.contains(cachedPath) { return cachedPath }
        if openAudioPaths.isEmpty { return nil }
        if let last, last.open == openAudioPaths { return last.path }
        return lookUp()
    }

    /// 播放器原样报的(歌手、歌名)换成的标签身份(`applied` 找到过才有,不读盘)。独立取回的封面载荷按它算曲目标识,
    /// 跟换过的快照对得上(`PlayerArtistFix.correctedTrackKey`)。
    public static func identity(bundleID: String?, rawArtist: String?, rawTitle: String?) -> PlayerTitleSplit.FileIdentity? {
        guard let bundleID, bundleIDs.contains(bundleID), let rawTitle else { return nil }
        if FoobarMobileNowPlaying.isReporting(bundleID) {
            return FoobarMobileNowPlaying.knownIdentity(artist: rawArtist, title: rawTitle)
        }
        if let now = followedFile(bundleID: bundleID, rawArtist: rawArtist, rawTitle: rawTitle) { return now.identity }
        return cache.withLock { $0[cacheKey(artist: rawArtist, title: rawTitle)]?.identity }
    }

    /// 播放器原样报的(歌手、歌名)对上的那个文件(`applied` 找到过才有,不读盘)。取封面不用它,用 `playingFilePath`。
    public static func currentFilePath(bundleID: String?, rawArtist: String?, rawTitle: String?) -> String? {
        guard !SourceKnockout.isOut(.playerFile), let bundleID, bundleIDs.contains(bundleID), let rawTitle,
              !FoobarMobileNowPlaying.isReporting(bundleID) else { return nil }
        return cache.withLock { $0[cacheKey(artist: rawArtist, title: rawTitle)]?.path }
    }

    /// 换过之后的这首(歌手、歌名)对上的那个文件(不读盘)。写给引擎的播放状态用(`local_file`)。记下的文件此刻没在放
    /// (`CacheEntry.closed`)时不交。
    public static func currentFilePath(bundleID: String?, artist: String, title: String) -> String? {
        guard !SourceKnockout.isOut(.playerFile), let bundleID, bundleIDs.contains(bundleID), !title.isEmpty,
              !FoobarMobileNowPlaying.isReporting(bundleID) else { return nil }
        if SpotubePlayerInfo.needsCorrection(bundleID: bundleID) {
            guard let now = followed.withLock({ $0 }) else { return nil }
            if let path = now.state.following { return now.identity.flatMap { $0.artist == artist && $0.title == title ? path : nil } }
            guard now.state.settled else { return nil }
        }
        let preferred = lastAppliedKey.withLock { $0 }
        return cache.withLock { entries in
            let isThisTrack = { (key: String, entry: CacheEntry) -> Bool in
                guard entry.path != nil, !entry.closed else { return false }
                if let id = entry.identity { return id.artist == artist && id.title == title }
                return key == cacheKey(artist: artist, title: title)
            }
            if let preferred, let entry = entries[preferred], isThisTrack(preferred, entry) { return entry.path }
            return entries.first(where: isThisTrack)?.value.path
        }
    }

    /// 当场按播放器开着的文件再核一次:报的这一首此刻对上的就是 `path`(缓存目录里没有对得上的)。改播放器里的数据之前用,
    /// 不信按(歌手、歌名)记下的那份。会读盘,不要在主线程调用。
    public static func confirmsCurrentFile(bundleID: String, path: String, artist: String, title: String) -> Bool {
        guard let pid = PlayerProcess.pid(bundleID: bundleID) else { return false }
        let audio = ProcessOpenFiles.paths(pid: pid)
            .filter { PlayerTitleSplit.audioExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
        let match = matchingOpenFile(paths: audio, artist: artist, title: title, duration: nil,
                                     foobar: bundleID == PlaybackPlayer.foobar2000.bundleIdentifier,
                                     baseName: baseNameBundleIDs.contains(bundleID), skipsWhenCacheMatches: true,
                                     joinsArtists: joinedArtistsBundleIDs.contains(bundleID),
                                     tags: { LocalAudioFileTags.read(path: $0) })
        if case .file(_, let found) = match { return found == path }
        return false
    }

    private static func lookUp(artist: String, title: String, duration: Double?, pid: pid_t, foobar: Bool, baseName: Bool,
                               skipsWhenCacheMatches: Bool,
                               joinsArtists: Bool) -> (identity: PlayerTitleSplit.FileIdentity?, path: String)? {
        let audio = ProcessOpenFiles.paths(pid: pid)
            .filter { PlayerTitleSplit.audioExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
        let match = matchingOpenFile(paths: audio, artist: artist, title: title, duration: duration, foobar: foobar,
                                     baseName: baseName, skipsWhenCacheMatches: skipsWhenCacheMatches,
                                     joinsArtists: joinsArtists, tags: { LocalAudioFileTags.read(path: $0) })
        switch match {
        case .file(let identity, let path):
            logger.notice("player file: \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public) matches the reported track, tags \(identity == nil ? "absent" : "used", privacy: .public)")
            return (identity, path)
        case .playerCache:
            logger.notice("player file: an open player cache file matches the reported track, not a local file")
            return nil
        case .none:
            if audio.contains(where: { !isPlayerCache($0) }) {
                logger.notice("player file: none of the open audio files matches the reported track")
            }
            return nil
        }
    }

    public enum OpenFileMatch: Equatable {
        case file(identity: PlayerTitleSplit.FileIdentity?, path: String)
        /// 播放器缓存目录里开着的文件对得上这一首:在放的是在线音源。
        case playerCache
        case none
    }

    /// 播放器开着的音频文件里哪个是报的这一首。缓存目录里的不算本机文件;`skipsWhenCacheMatches` 时缓存目录里有对得上的,
    /// 就是在放那一份(MyGo 放过的本机文件一直开着,同名同歌手的本机文件不算)。先按 `fileMatches` 认;都对不上时按多值标签收过再比
    /// (`repeatsMatch`),只有一个对得上才算;`joinsArtists` 时这样也一个都没有,再按报的歌手是标签里几位连起来的认
    /// (`joinedArtistsMatch`),同样只有一个对得上才算,认上后身份里的歌手是报的那份。`tags` 读一个文件的标签。纯函数,selftest 覆盖。
    public static func matchingOpenFile(paths: [String], artist: String, title: String, duration: Double?, foobar: Bool,
                                        baseName: Bool, skipsWhenCacheMatches: Bool, joinsArtists: Bool = false,
                                        tags: (String) -> LocalAudioFileTags?) -> OpenFileMatch {
        var read: [String: LocalAudioFileTags?] = [:]
        func tagsOf(_ path: String) -> LocalAudioFileTags? {
            if let hit = read[path] { return hit }
            let found = tags(path)
            read[path] = .some(found)
            return found
        }
        func matches(_ path: String) -> Bool {
            fileMatches(reportedArtist: artist, reportedTitle: title, reportedDuration: duration, tags: tagsOf(path),
                        fileName: URL(fileURLWithPath: path).lastPathComponent, underscoresControls: foobar)
        }
        func repeats(_ path: String) -> Bool {
            repeatsMatch(reportedArtist: artist, reportedTitle: title, reportedDuration: duration, tags: tagsOf(path))
        }
        func joined(_ path: String) -> Bool {
            joinsArtists
                && joinedArtistsMatch(reportedArtist: artist, reportedTitle: title, reportedDuration: duration, tags: tagsOf(path))
        }
        if skipsWhenCacheMatches, paths.contains(where: { isPlayerCache($0) && (matches($0) || repeats($0) || joined($0)) }) {
            return .playerCache
        }
        let local = paths.filter { !isPlayerCache($0) }
        let path: String
        var keepsReportedArtist = false
        if let exact = local.first(where: matches) {
            path = exact
        } else {
            let loose = local.filter(repeats)
            if loose.count == 1 {
                path = loose[0]
            } else {
                let byArtists = loose.isEmpty ? local.filter(joined) : []
                guard byArtists.count == 1 else { return .none }
                path = byArtists[0]
                keepsReportedArtist = true
            }
        }
        let fileTags = tagsOf(path)
        var found = fileTags.flatMap(PlayerTitleSplit.identity(from:))
            ?? fileNameIdentity(reportedArtist: artist, reportedTitle: title,
                                fileName: URL(fileURLWithPath: path).lastPathComponent, duration: fileTags?.duration,
                                acceptsBaseName: baseName)
        if keepsReportedArtist { found?.artist = artist }
        return .file(identity: found, path: path)
    }
}
