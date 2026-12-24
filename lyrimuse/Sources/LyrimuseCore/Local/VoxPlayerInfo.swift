import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// VOX(Coppertino)的 AppleScript 读数。VOX 这条路上曲目与位置的主来源:media-control 认出在放的是它之后,
/// `MediaControlClient.adaptedSnapshot` 整份换成这一份;焦点被别的 App 占走时 `snapshotAfterFocusLost` 也问它。
/// 脚本读不到时退回系统那份(`systemFallback`:按它开着的文件认曲目、`systemAnchor` 补锚点),封面另有脚本那张
/// (`scriptArtwork`),每样数据断了一条另一条接着,见 16 章「来源冗余与拔腿测试」。
///
/// 系统 Now Playing 里 VOX 那份字段不全:歌手和专辑拼成一栏「歌手 — 专辑」(没有专辑时只有歌手)、专辑那栏空着,
/// 播放中不报位置和时长,只在暂停时报一次;恢复时报在放、速率却是 0。脚本接口则分开给歌手、专辑,位置跟真实出声差几毫秒
/// (点播开头、自动连播、暂停恢复、跳转都量过)。总时长只到整秒,另按当前文件(`trackurl`)读精确时长。
///
/// 几处读数的写法:
/// - 没写标签的文件,歌名报成全小写、带扩展名的文件名,歌手是空的:按文件名原样的大小写去掉扩展名,有「 - 」就拆成歌手、歌名
///   (`identity`)。
/// - GBK / Big5 标签被当成 Latin-1 读出来的乱码,两份读数都是,同 reAMP 那套还原(`PlayerTitleSplit.repairingCJKMojibake`)。
/// - 换歌那一拍读数会撕裂:歌名已经是新歌,位置还是上一首接着走的值,约 0.4 秒后才归零(`positionLagsTrackChange`)。
/// - 停住(列表放完)时 `player state` 是 -1、曲目全空,当没在放。
/// - 列表最后一首上按「下一首」,VOX 自己会卡住二三十秒,这期间脚本调用也卡住,靠调用超时兜。
///
/// 见 02 章决策 152。
public enum VoxPlayerInfo {
    public static var bundleID: String { PlaybackPlayer.vox.bundleIdentifier }
    /// VOX 开播、换歌时发的分布式通知(二进制里另有 `stateChanged`,实测从来不发)。
    public static let trackChangedNotification = "com.coppertino.Vox.trackChanged"

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "vox")

    /// JXA 快照脚本:没在跑、停住时回 `null`,不会把它拉起来。位置放在最后读,读数时刻按调用返回那一刻记。
    /// 字典里的 `trackUrl` 在 JXA 里叫 `trackurl`(写成 `trackUrl` 报 -1708);`player volume` 实际是 0~100。
    public static let script = """
    (() => {
        \(JXARunningApp.attach("V", player: .vox, notRunning: "JSON.stringify(null)"))
        try {
            const state = V.playerState();
            if (state !== 0 && state !== 1) return JSON.stringify(null);
            const title = V.track();
            if (!title) return JSON.stringify(null);
            const reading = {
                title: title,
                artist: V.artist() || "",
                album: V.album() || "",
                duration: V.totalTime(),
                playing: state === 1,
                playbackRate: state === 1 ? 1 : 0,
                isMusicApp: true,
                bundleIdentifier: "com.coppertino.Vox",
                fileURL: V.trackurl() || "",
                uniqueID: V.uniqueID() || ""
            };
            reading.elapsedTime = V.currentTime();
            return JSON.stringify(reading);
        } catch (e) {
            return JSON.stringify(null);
        }
    })()
    """

    /// 快照之外的那两样:当前文件的地址和 VOX 资料库里这一首的标识。
    struct Extras: Decodable {
        let fileURL: String?
        let uniqueID: String?
    }

    /// 解出来的一次读数。
    public struct Reading: Sendable {
        public var snapshot: MediaControlSnapshot
        /// 当前文件的路径;不是本地文件(读不出 `file:` 地址)为 nil。
        public var filePath: String?
        /// 这一首在 VOX 资料库里的标识(`unique ID`),换歌认得出来;读不到为空串。
        public var uniqueID: String
    }

    /// 脚本输出 → 读数;`null`、解不开为 nil。身份与时长在这里换好(`identity`、`fileDuration`)。会读盘(同一个文件只读一次)。
    public static func reading(fromScriptOutput data: Data, capturedAt: Date,
                        fileDuration: (String) -> Double? = cachedFileDuration) -> Reading? {
        guard let raw = try? JSONDecoder().decode(MediaControlSnapshot.self, from: data),
              let extras = try? JSONDecoder().decode(Extras.self, from: data)
        else { return nil }
        let path = filePath(fromTrackURL: extras.fileURL)
        let named = streamURLName(raw.title ?? "")
        let id = named.map { (title: $0.title, artist: $0.artist, album: "") }
            ?? identity(title: raw.title ?? "", artist: raw.artist ?? "", album: raw.album ?? "", filePath: path)
        var snapshot = raw.withTitle(id.title).withArtist(id.artist).withAlbum(id.album)
        if let duration = preciseDuration(reported: raw.duration, file: path.flatMap(fileDuration)) {
            snapshot = snapshot.withDuration(duration)
        }
        snapshot.capturedAt = capturedAt
        return Reading(snapshot: snapshot, filePath: path, uniqueID: extras.uniqueID ?? "")
    }

    /// `trackurl` 读出来的地址(`file:/Users/…`,百分号编码)→ 文件路径;不是本地文件为 nil。纯函数,selftest 覆盖。
    public static func filePath(fromTrackURL text: String?) -> String? {
        guard let text, !text.isEmpty, let url = URL(string: text), url.isFileURL, !url.path.isEmpty else { return nil }
        return url.path
    }

    /// 读数里的歌名、歌手、专辑换成快照用的:先还原乱码(三个字段一起判);没写标签的文件(歌手空、歌名就是文件名的全小写)
    /// 改用文件名原样的大小写、去掉扩展名,有「 - 」按第一个拆成歌手和歌名。纯函数,selftest 覆盖。
    public static func identity(title: String, artist: String, album: String,
                                filePath: String?) -> (title: String, artist: String, album: String) {
        let fixed = PlayerTitleSplit.repairingCJKMojibake([artist, title, album])
        var (outArtist, outTitle, outAlbum) = (fixed[0], fixed[1], fixed[2])
        if outArtist.trimmingCharacters(in: .whitespaces).isEmpty, let filePath {
            let fileName = URL(fileURLWithPath: filePath).lastPathComponent
            if !fileName.isEmpty, title == fileName.lowercased() {
                let base = PlayerTitleSplit.strippingAudioExtension(fileName)
                outTitle = base
                outArtist = ""
                if let dash = base.range(of: " - ") {
                    let left = base[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
                    let right = base[dash.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !left.isEmpty, !right.isEmpty { (outArtist, outTitle) = (left, right) }
                }
                outAlbum = ""
            }
        }
        return (outTitle, outArtist, outAlbum)
    }

    /// 精确时长:脚本只报整秒(220.29 报成 220),文件读出来的跟它差不到 1.5 秒就用文件的;对不上(文件读错了、换了文件)
    /// 照用脚本的。纯函数,selftest 覆盖。
    public static func preciseDuration(reported: Double?, file: Double?) -> Double? {
        guard let file, file > 0 else { return nil }
        guard let reported, reported > 0 else { return file }
        return abs(file - reported) < 1.5 ? file : nil
    }

    private static let durations = OSAllocatedUnfairLock<[String: Double?]>(initialState: [:])

    /// 按路径记的文件时长,同一个文件只读一次。
    public static func cachedFileDuration(_ path: String) -> Double? {
        if let hit = durations.withLock({ $0[path] }) { return hit }
        let duration = LocalAudioFileTags.read(path: path)?.duration
        durations.withLock { entries in
            if entries.count > 64 { entries.removeAll() }
            entries[path] = duration
        }
        return duration
    }

    // MARK: 换歌那一拍的撕裂

    /// 上一次读数里跟撕裂判断有关的几样。
    public struct Mark: Equatable, Sendable {
        public var trackID: String
        public var elapsed: Double
        public var playing: Bool
        public var at: Date

        public init(trackID: String, elapsed: Double, playing: Bool, at: Date) {
            self.trackID = trackID
            self.elapsed = elapsed
            self.playing = playing
            self.at = at
        }
    }

    /// 换歌那一拍歌名已经是新歌、位置还是上一首接着走的值:曲目换了、上一次在放,这次位置不在开头,而且正好是上一次的位置
    /// 按墙钟走过来的(差 0.6 秒以内)。拖到别处、自动连播到开头的都不算。纯函数,selftest 覆盖。
    public static func positionLagsTrackChange(previous: Mark?, current: Mark) -> Bool {
        guard let previous, previous.playing, current.trackID != previous.trackID, current.elapsed > 0.5 else { return false }
        let carried = previous.elapsed + current.at.timeIntervalSince(previous.at)
        return abs(current.elapsed - carried) < 0.6
    }

    /// 撕裂时隔多久再读、最多读几次。实测撕裂那份 0.4 秒内换过来。
    static let settleDelay: TimeInterval = 0.25
    static let settleRereads = 3

    // MARK: 当前文件

    /// 最近一次读到的那首:换过之后的歌名、歌手,和它的文件。写播放状态(`local_file`)、取封面时找同目录的图用。
    private static let current = OSAllocatedUnfairLock<(title: String, artist: String, album: String, path: String?)?>(
        initialState: nil)

    /// 读到一次之后记下(撕裂判断也用上一次的)。
    private static let lastMark = OSAllocatedUnfairLock<Mark?>(initialState: nil)

    static func remember(_ reading: Reading) {
        let s = reading.snapshot
        current.withLock { $0 = (s.title ?? "", s.artist ?? "", s.album ?? "", reading.filePath) }
        lastMark.withLock {
            $0 = Mark(trackID: trackID(reading), elapsed: s.elapsedTime ?? 0, playing: s.playing == true,
                      at: s.capturedAt ?? Date())
        }
    }

    static func previousMark() -> Mark? { lastMark.withLock { $0 } }

    /// 最近一次读到的那首(脚本读数或 `systemFallback` 记下的)。
    static func currentEntry() -> (title: String, artist: String, album: String, path: String?)? {
        current.withLock { $0 }
    }

    public static func trackID(_ reading: Reading) -> String {
        reading.uniqueID.isEmpty ? (reading.filePath ?? reading.snapshot.trackKey) : reading.uniqueID
    }

    public static func mark(_ reading: Reading) -> Mark {
        let s = reading.snapshot
        return Mark(trackID: trackID(reading), elapsed: s.elapsedTime ?? 0, playing: s.playing == true,
                    at: s.capturedAt ?? Date())
    }

    /// 换过之后的这首(歌手、歌名)对上最近一次读数时,它的文件(不读盘)。
    public static func currentFilePath(artist: String, title: String) -> String? {
        current.withLock { entry in
            guard let entry, !title.isEmpty, entry.title == title, entry.artist == artist else { return nil }
            return entry.path
        }
    }

    // MARK: 系统那份会话

    /// 系统那份会话里的歌手一栏(「歌手 — 专辑」)拆回歌手和专辑。最近一次脚本读数是同一首、拼出来正好是这一栏时照它拆
    /// (歌手名本身带「 — 」也拆得对);对不上时按最后一个「 — 」拆,没有就原样当歌手。纯函数,selftest 覆盖。
    public static func splitSystemArtist(_ artist: String, title: String,
                                         known: (title: String, artist: String, album: String)?) -> (artist: String, album: String) {
        if let known, known.title == title {
            if !known.album.isEmpty, artist == known.artist + systemArtistSeparator + known.album {
                return (known.artist, known.album)
            }
            if artist == known.artist { return (artist, "") }
        }
        guard let range = artist.range(of: systemArtistSeparator, options: .backwards) else { return (artist, "") }
        let left = String(artist[..<range.lowerBound]), right = String(artist[range.upperBound...])
        guard !left.trimmingCharacters(in: .whitespaces).isEmpty, !right.trimmingCharacters(in: .whitespaces).isEmpty
        else { return (artist, "") }
        return (left, right)
    }

    /// VOX 在系统那份会话里拼歌手和专辑用的分隔(前后各一个空格的 em dash)。
    public static let systemArtistSeparator = " \u{2014} "

    /// 系统那份会话的锚点补成能外推的,脚本读不到时位置靠它:在放、没报位置、带着时刻的(开播、自然连播那一份)按
    /// `systemStartLeadSecs` 起算;在放、速率 0 的(恢复那一份,位置和时刻都对)当速率 1,media-control 按速率 0 外推出来的
    /// 那个冻结值作废。暂停着的、别的播放器原样返回。纯函数,selftest 覆盖。
    public static func systemAnchor(bundleID: String?, playing: Bool?, elapsed: Double?, elapsedNow: Double?,
                                    rate: Double?, hasTimestamp: Bool)
        -> (elapsed: Double?, elapsedNow: Double?, rate: Double?) {
        guard bundleID == Self.bundleID, playing == true else { return (elapsed, elapsedNow, rate) }
        if elapsed == nil {
            return hasTimestamp ? (systemStartLeadSecs, nil, rate == 0 ? 1 : rate) : (nil, elapsedNow, rate)
        }
        return rate == 0 ? (elapsed, nil, 1) : (elapsed, elapsedNow, rate)
    }

    /// 没报位置的那份按这个位置起算。VOX 开播时连发两份,第二份晚约 0.54 秒;第一份的时刻比真实开播晚 -0.07~0.01 秒(点播)、
    /// 0.11~0.18 秒(自然连播),取中间。必须大于 0:0 秒的锚点重发不按重发处理(`MediaControlClient.isStaleAnchorRepublish`),
    /// 会换成晚的第二份。见 02 章决策 153。
    public static let systemStartLeadSecs: Double = 0.05

    /// 这一份是不是 `systemAnchor` 补出来的开播那一份。每次开播都补成同一个数,同一首从头再放跟上一次逐 ms 相等,判陈旧重发时要按
    /// 开播算(`MediaControlClient.isStaleAnchorRepublish` 的 `startFrame`),不然一直按上一次的开播时刻外推。纯函数,selftest 覆盖。
    public static func isStartFrame(bundleID: String?, elapsed: Double?) -> Bool {
        bundleID == Self.bundleID && elapsed == systemStartLeadSecs
    }

    /// 单曲循环时开播、绕回开头连发的第二份自己带着位置(实测 0.007~0.012 秒)和时长,跟第一份不相等,时刻照样晚约 0.53 秒:
    /// 上一份是开播那一份、隔得又近时也当重发,留第一份。窗口只放到盖住第二份,开播后很快拖回开头的照旧采信。纯函数,selftest 覆盖。
    public static func isStartRepeat(bundleID: String?, lastElapsed: Double, elapsed: Double, gap: TimeInterval) -> Bool {
        isStartFrame(bundleID: bundleID, elapsed: lastElapsed) && elapsed < startRepeatMaxElapsed
            && gap > 0 && gap <= startRepeatWindowSecs
    }

    /// 见 `isStartRepeat`。
    public static let startRepeatMaxElapsed: Double = 0.1
    public static let startRepeatWindowSecs: TimeInterval = 1

    /// 按 bundle id 单问只看得到最新那份(第二份),它的时刻比真实开播晚 0.47~0.73 秒,单问那份按这个位置起算。
    public static let probedStartLeadSecs: Double = 0.6

    /// 在放时把同一个文件再打开一次(列表里多出一条一样的),VOX 从头放,系统那份却一字不变,只发换歌通知。这时按通知推出这次开播,
    /// 返回开播那一份该有的时刻(位置 `systemStartLeadSecs`);别的开播、拖动、恢复都会换新的时刻,通知只比它晚 1 秒上下,返回 nil。
    /// 不是 VOX、没在放、没收到过通知也返回 nil。见 02 章决策 409。纯函数,selftest 覆盖。
    public static func unpublishedRestart(bundleID: String?, playing: Bool?, timestamp: Date?, notice: Date?) -> Date? {
        guard bundleID == Self.bundleID, playing == true, let timestamp, let notice,
              notice.timeIntervalSince(timestamp) > restartNoticeMinGapSecs else { return nil }
        return notice.addingTimeInterval(systemStartLeadSecs - restartNoticeLagSecs)
    }

    /// 重开同一个文件时通知比真实开播晚多久(实测三次都是 0.63 秒)。
    public static let restartNoticeLagSecs: TimeInterval = 0.63
    /// 通知比系统那份的时刻晚过这么多,才算那次开播没报。正常开播的通知晚 0.6~1.2 秒。
    public static let restartNoticeMinGapSecs: TimeInterval = 2

    private static let trackChangeNotice = OSAllocatedUnfairLock<Date?>(initialState: nil)
    /// 收到换歌通知时记下(`LocalPlaybackSource`);传 nil 清掉。
    public static func noteTrackChange(at date: Date?) { trackChangeNotice.withLock { $0 = date } }
    public static func lastTrackChange() -> Date? { trackChangeNotice.withLock { $0 } }

    /// 系统那份会话的快照换成拆好的歌手、专辑:不是 VOX、已经有专辑(脚本读数)的原样返回。
    public static func splittingSystemArtist(_ snapshot: MediaControlSnapshot?) -> MediaControlSnapshot? {
        guard let snapshot, snapshot.bundleIdentifier == bundleID, (snapshot.album ?? "").isEmpty,
              let artist = snapshot.artist, artist.contains(systemArtistSeparator) else { return snapshot }
        let known = current.withLock { $0.map { (title: $0.title, artist: $0.artist, album: $0.album) } }
        let split = splitSystemArtist(artist, title: snapshot.title ?? "", known: known)
        var out = snapshot.withArtist(split.artist)
        if !split.album.isEmpty { out = out.withAlbum(split.album) }
        return out
    }

    /// 取封面那份载荷(系统会话)报的歌名、歌手 → 跟快照同一份歌名、歌手(算出来的曲目标识才对得上),连同这一首的文件
    /// (系统没带图时按它找同目录的图)。系统报的歌名是最近一次读数那首的歌名、或者它文件名的全小写(没写标签)时,
    /// 用那次读数的;否则只拆歌手、没有文件。不读盘。
    public static func artworkIdentity(title: String?, artist: String?) -> (title: String?, artist: String?, path: String?) {
        if let title, let parts = radioParts(title) { return (parts.title, parts.artist, nil) }
        if let title, let named = streamURLName(title) { return (named.title, named.artist, nil) }
        let entry = current.withLock { $0.map { (title: $0.title, artist: $0.artist, path: $0.path) } }
        return artworkIdentity(title: title, artist: artist, known: entry)
    }

    /// 同上,最近一次读数由调用方给。纯函数,selftest 覆盖。
    public static func artworkIdentity(title: String?, artist: String?,
                                       known entry: (title: String, artist: String, path: String?)?)
        -> (title: String?, artist: String?, path: String?) {
        if let entry, let title, !title.isEmpty,
           title == entry.title || entry.path.map({ URL(fileURLWithPath: $0).lastPathComponent.lowercased() }) == title {
            return (entry.title, entry.artist, entry.path)
        }
        guard let artist else { return (title, nil, nil) }
        return (title, splitSystemArtist(artist, title: title ?? "", known: nil).artist, nil)
    }

    // MARK: 脚本读不到时

    /// 脚本读不到(没授「自动化」权限、超时、`SourceKnockout` 关掉了这条)时,系统那份快照换成能用的:按 VOX 打开着的音频文件
    /// 认出这一首(`systemFile`),拿文件的标签当已知读数拆「歌手 — 专辑」,再过脚本那条路同一套 `identity`(两条路写出同一份
    /// 歌名、歌手,歌词缓存才是同一条),时长取文件的;记下这首和它的文件,写播放状态(`local_file`)、取封面时用。找不到文件时
    /// 只拆歌手。不是 VOX 的原样返回。会读盘(同一首只找一次),在轮询的后台线程上调。
    public static func systemFallback(_ snapshot: MediaControlSnapshot?, now: Date = Date()) -> MediaControlSnapshot? {
        if let snapshot, snapshot.bundleIdentifier == bundleID, let title = snapshot.title {
            if let named = streamURLName(title) { return snapshot.withTitle(named.title).withArtist(named.artist).withAlbum("") }
            // 电台那份歌手一栏是台标的地址(本地文件不会这样):当网络电台处理,台名拿不到。
            if (snapshot.artist ?? "").hasPrefix("http"), snapshot.duration == nil {
                return radioSnapshot(station: nil, system: snapshot, now: now)
            }
        }
        guard let snapshot, snapshot.bundleIdentifier == bundleID, let title = snapshot.title, !title.isEmpty,
              let pid = snapshot.processIdentifier,
              let file = systemFile(title: title, pid: pid_t(pid), now: now)
        else { return splittingSystemArtist(snapshot) }
        let out = systemFallback(snapshot, file: file)
        current.withLock { $0 = (out.title ?? "", out.artist ?? "", out.album ?? "", file.path) }
        return out
    }

    /// 同上,文件已经找好。纯函数,selftest 覆盖。
    public static func systemFallback(_ snapshot: MediaControlSnapshot,
                                      file: (path: String, tags: LocalAudioFileTags)) -> MediaControlSnapshot {
        let title = snapshot.title ?? ""
        let split = splitSystemArtist(snapshot.artist ?? "", title: title,
                                      known: (title: title, artist: file.tags.artist, album: file.tags.album))
        let id = identity(title: title, artist: split.artist, album: split.album, filePath: file.path)
        var out = snapshot.withTitle(id.title).withArtist(id.artist).withAlbum(id.album)
        if let duration = preciseDuration(reported: snapshot.duration, file: file.tags.duration) {
            out = out.withDuration(duration)
        }
        return out
    }

    /// 按 bundle id 单问到的那份(焦点被别的 App 占着、脚本又读不到时):在放、没报位置的按锚点时刻起算(补上
    /// `probedStartLeadSecs`),进程号从锚点补上(按它找文件)。不是 VOX 的原样返回。纯函数,selftest 覆盖。
    public static func probedSnapshot(_ snapshot: MediaControlSnapshot, anchorTimestamp: Double?, pid: Int32?,
                                      now: Date, notice: Date? = lastTrackChange()) -> MediaControlSnapshot {
        guard snapshot.bundleIdentifier == bundleID else { return snapshot }
        var out = snapshot
        if let restart = unpublishedRestart(bundleID: bundleID, playing: snapshot.playing,
                                            timestamp: anchorTimestamp.map { Date(timeIntervalSince1970: $0) }, notice: notice) {
            out = snapshot.withPlayerClock(max(0, now.timeIntervalSince(restart) + systemStartLeadSecs), capturedAt: now)
        } else if snapshot.playing == true, snapshot.elapsedTime == nil, let anchorTimestamp {
            out = snapshot.withPlayerClock(max(0, now.timeIntervalSince1970 - anchorTimestamp) + probedStartLeadSecs, capturedAt: now)
        }
        if out.processIdentifier == nil { out.processIdentifier = snapshot.processIdentifier ?? pid.map { Int($0) } }
        return out
    }

    /// VOX 打开着的音频文件里,系统那份报的歌名对得上的那一个(`pickSystemFile`)。按 VOX 进程和歌名记:按歌名对上的
    /// (`fileMatchesSystemTitle`)在它还开着时一直用;兜底规则挑中的、没找到的都隔 `systemFileRetry` 再找 —— 同名的另一首
    /// (两张专辑的《Intro》、两个目录里没标签的 01.flac)、VOX 提前打开的下一首不能被一次猜测钉住。
    static func systemFile(title: String, pid: pid_t, now: Date) -> (path: String, tags: LocalAudioFileTags)? {
        let key = "\(pid)|\(title)"
        let audioPaths = ProcessOpenFiles.paths(pid: pid)
            .filter { PlayerTitleSplit.audioExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
        if let hit = systemFiles.withLock({ $0[key] }) {
            let stillOpen = hit.found.map { audioPaths.contains($0.path) } ?? false
            if (hit.exact && stillOpen) || (now.timeIntervalSince(hit.checkedAt) < systemFileRetry && (hit.found == nil || stillOpen)) {
                return hit.found
            }
        }
        let candidates: [(path: String, tags: LocalAudioFileTags)] = audioPaths
            .compactMap { path in LocalAudioFileTags.read(path: path).map { (path, $0) } }
        let picked = pickSystemFile(title, candidates: candidates.map {
            (fileName: URL(fileURLWithPath: $0.path).lastPathComponent, tagsTitle: $0.tags.title)
        })
        let found = picked.map { candidates[$0] }
        let exact = found.map {
            fileMatchesSystemTitle(title, tagsTitle: $0.tags.title, fileName: URL(fileURLWithPath: $0.path).lastPathComponent)
        } ?? false
        systemFiles.withLock { entries in
            if entries.count > 32 { entries.removeAll() }
            entries[key] = (found, exact, now)
        }
        logger.notice("vox: no script reading, \(found == nil ? "no open file matches" : "found the open file for", privacy: .public) the system title")
        return found
    }

    static let systemFileRetry: TimeInterval = 3
    private static let systemFiles = OSAllocatedUnfairLock<[String: (found: (path: String, tags: LocalAudioFileTags)?, exact: Bool, checkedAt: Date)]>(
        initialState: [:])

    /// 系统那份报的歌名是哪个打开着的文件的:先按 `fileMatchesSystemTitle` 认;都对不上时,AudioToolbox 读不出歌名(VOX 自己读得出)
    /// 的文件只有一个就是它,再不行文件名(只留字母数字、小写)里含着这个歌名的只有一个就是它。VOX 快放完时会提前打开下一首,
    /// 后两条都要求只有一个候选。纯函数,selftest 覆盖。
    public static func pickSystemFile(_ title: String, candidates: [(fileName: String, tagsTitle: String)]) -> Int? {
        if let i = candidates.firstIndex(where: { fileMatchesSystemTitle(title, tagsTitle: $0.tagsTitle, fileName: $0.fileName) }) {
            return i
        }
        let untitled = candidates.indices.filter { candidates[$0].tagsTitle.isEmpty }
        if untitled.count == 1 { return untitled[0] }
        func letters(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let key = letters(title)
        guard !key.isEmpty else { return nil }
        let named = candidates.indices.filter {
            letters(PlayerTitleSplit.strippingAudioExtension(candidates[$0].fileName)).contains(key)
        }
        return named.count == 1 ? named[0] : nil
    }

    /// 系统那份报的歌名是不是这个文件的:VOX 报的是标签里的歌名(乱码照原样),没写标签时是文件名的全小写。纯函数,selftest 覆盖。
    public static func fileMatchesSystemTitle(_ title: String, tagsTitle: String, fileName: String) -> Bool {
        guard !title.isEmpty else { return false }
        if !tagsTitle.isEmpty, tagsTitle == title
            || PlayerTitleSplit.repairingCJKMojibake(tagsTitle) == PlayerTitleSplit.repairingCJKMojibake(title) {
            return true
        }
        return fileName.lowercased() == title
    }

    // MARK: 脚本里的封面

    /// 读 VOX 此刻那首的封面(`tiff artwork data`:它自己显示的那张,文件嵌着的或它挑的同目录图)写进 argv 第一项那个文件,
    /// 回它此刻的歌名;没在跑、没有图回空串。先判在不在跑,`tell` 不会把它拉起来。
    public static let artworkScriptLines = [
        "on run argv",
        "if application id \"com.coppertino.Vox\" is not running then return \"\"",
        "tell application id \"com.coppertino.Vox\"",
        "set t to track",
        "set d to tiff artwork data",
        "end tell",
        "if d is missing value then return \"\"",
        "set fh to open for access POSIX file (item 1 of argv) with write permission",
        "try",
        "set eof fh to 0",
        "write d to fh",
        "end try",
        "close access fh",
        "return t",
        "end run",
    ]

    /// 系统那份给不了封面时(焦点被别的 App 占着、media-control 通道坏了、系统那份没带图)问脚本要的那张,转成 JPEG。脚本回的歌名
    /// 不是记下的这首(`artworkBelongs`,已经换歌了)就不要。读不到、关掉了这条来源返回 nil。会起一个 osascript,只在换歌那一刻调。
    static func scriptArtwork(for entry: (title: String, path: String?)) -> Data? {
        guard !SourceKnockout.isOut(.voxScript) else { return nil }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-vox-artwork-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let arguments = artworkScriptLines.flatMap { ["-e", $0] } + [file.path]
        guard let r = ProcessRunner.run("/usr/bin/osascript", arguments, timeout: MusicPlaybackController.appleScriptTimeout),
              r.succeeded,
              let rawTitle = String(data: r.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              artworkBelongs(rawTitle: rawTitle, to: entry),
              let tiff = FileIO.read(file), let jpeg = CoverArtReplacementGate.jpegData(tiff),
              CoverArtReplacementGate.isImage(jpeg)
        else { return nil }
        return jpeg
    }

    /// 脚本回的歌名(VOX 原样报的:乱码、没写标签时文件名全小写)是不是记下的这首。纯函数,selftest 覆盖。
    public static func artworkBelongs(rawTitle: String, to entry: (title: String, path: String?)) -> Bool {
        guard !rawTitle.isEmpty else { return false }
        if rawTitle == entry.title || PlayerTitleSplit.repairingCJKMojibake(rawTitle) == entry.title { return true }
        return entry.path.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() } == rawTitle
    }

    // MARK: 网络流

    /// 脚本读数是不是网络电台:总时长不是正数(本地文件和网络上的音频文件都报时长)。这时脚本的歌名是台名(`icy-name`),
    /// 在放的这一首只在系统那份里(电台流的 ICY 标题,「歌手 - 歌名」)。只拿脚本读数判,系统那份播放中本来就不报时长。
    public static func isRadioReading(_ snapshot: MediaControlSnapshot) -> Bool {
        snapshot.bundleIdentifier == bundleID && PlayerTitleSplit.isStream(duration: snapshot.duration)
    }

    /// 网络电台这一拍的快照:歌名换成系统那份的 ICY 标题,位置是这个标题换上来之后过了多久(`PlayerTitleSplit` 拆歌手、
    /// 按 `streamLeadSecs(bundleID:)` 排延迟线)。系统那份不是 VOX 的、没有标题、标题就是台名或一个地址,都算这一拍没有歌,
    /// 返回 nil,别拿台名去搜歌词。`station`:脚本读到的台名,没有脚本读数时为 nil。`observedAt`:事件流看到这个标题换上来的
    /// 那一刻(`radioTitleSince` 判用不用),没有就按这一拍第一次看到的时刻起算。
    public static func radioSnapshot(station: MediaControlSnapshot?, system: MediaControlSnapshot?, now: Date,
                                     observedAt: Date? = nil) -> MediaControlSnapshot? {
        guard let system, system.bundleIdentifier == bundleID,
              let raw = system.title?.trimmingCharacters(in: .whitespaces),
              isSongTitle(raw, station: station?.title) else { return nil }
        let since = radioTitles.withLock { seen -> Date in
            if seen?.title != raw { seen = (raw, radioTitleSince(observedAt: observedAt, now: now)) }
            return seen?.since ?? now
        }
        let base = station ?? system
        var out = base.withStreamTrack(title: raw, elapsed: max(0, now.timeIntervalSince(since)), capturedAt: now)
        out.processIdentifier = system.processIdentifier ?? station?.processIdentifier
        return out
    }

    /// 新标题从哪一刻算起:事件流看到它换上来的那一刻比轮询准(轮询最多晚一拍),只认不晚于现在、在 `radioObservedMaxAge`
    /// 以内的;否则用现在。纯函数,selftest 覆盖。
    public static func radioTitleSince(observedAt: Date?, now: Date) -> Date {
        guard let observedAt, observedAt <= now, now.timeIntervalSince(observedAt) <= radioObservedMaxAge else { return now }
        return observedAt
    }
    static let radioObservedMaxAge: TimeInterval = 10

    /// 电台流的标题算不算一首歌:不空、不是台名、不是地址。纯函数,selftest 覆盖。
    public static func isSongTitle(_ title: String, station: String?) -> Bool {
        guard !title.isEmpty, !title.hasPrefix("http://"), !title.hasPrefix("https://") else { return false }
        return title != station?.trimmingCharacters(in: .whitespaces)
    }

    /// 最近换上来的那个电台标题和它第一次出现的时刻。
    private static let radioTitles = OSAllocatedUnfairLock<(title: String, since: Date)?>(initialState: nil)

    /// 这串标题是不是网络电台那条路交出去的:`PlayerTitleSplit` 只对这些标题按电台拆、排延迟线,VOX 放本地文件时不动。
    public static func isRadioTitle(_ title: String?) -> Bool {
        guard let title else { return false }
        return radioTitles.withLock { $0?.title == title }
    }

    /// 网络电台标题拆成的歌手和歌名(跟快照经 `PlayerTitleSplit` 拆出来的一致);不是电台那条路的标题为 nil。
    static func radioParts(_ title: String) -> (artist: String, title: String)? {
        guard isRadioTitle(title) else { return nil }
        return PlayerTitleSplit.split(bundleID: bundleID, title: title, artist: "", isStream: true) ?? ("", title)
    }

    /// 网络上的音频文件:VOX 不读流里的标签,歌名报成地址本身。按地址最后一段的文件名认,规则同没写标签的本地文件
    /// (去扩展名,有「 - 」按第一个拆)。不是 http(s) 地址、地址里没有文件名为 nil。纯函数,selftest 覆盖。
    public static func streamURLName(_ title: String) -> (title: String, artist: String)? {
        guard title.hasPrefix("http://") || title.hasPrefix("https://"), let url = URL(string: title) else { return nil }
        return fileNameIdentity(url.lastPathComponent)
    }

    /// 网上音频文件的文件名(地址最后一段)认成歌名和歌手:去扩展名,有「 - 」按第一个拆。空的、只有「/」的为 nil。
    /// Cog 放网上文件时标题就是这一段(`CogStream`)。纯函数,selftest 覆盖。
    public static func fileNameIdentity(_ name: String) -> (title: String, artist: String)? {
        guard !name.isEmpty, name != "/", !name.contains("/") else { return nil }
        let id = identity(title: name.lowercased(), artist: "", album: "", filePath: "/" + name)
        return id.title.isEmpty ? nil : (id.title, id.artist)
    }

    static func logTornReading(rereads: Int, settled: Bool) {
        logger.notice("vox: track changed but the position was still the previous track's, re-read \(rereads, privacy: .public)x, \(settled ? "settled" : "still carried over", privacy: .public)")
    }
}
