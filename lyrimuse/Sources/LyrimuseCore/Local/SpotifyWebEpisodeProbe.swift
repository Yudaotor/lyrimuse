import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "spotifyepisode")

/// Spotify 网页版此刻放的是不是播客单集、是哪一集,以及页面自己已经下载好的那份同步文字稿。
///
/// 网页版单集的系统会话跟歌一个样(歌名 = 单集名、歌手 = 发布者、专辑 = 节目名),只有页面的播放器状态(`playerAPI.getState().item.type`)
/// 分得开。文字稿只从页面内存里读:网页打开右侧「正在播放」栏或点「转录」时自己下载,存在它的查询缓存里;页面没下载过的由
/// `SpotifyWebTranscriptLoader` 在看不见的单集页里替用户点。这里不向 Spotify 发请求,也不碰登录信息。见 02 章决策 383。
///
/// 跟 `SpotifyWebAdProbe` 一样后台读、只交缓存。Safari、Chromium 系走 AppleScript 注入的脚本,Firefox 系走扩展的 `spotifyEpisode`、
/// `spotifyTranscript` 命令,两边输出逐字一致,改一边另一边一起改。
public final class SpotifyWebEpisodeProbe: @unchecked Sendable {
    public static let shared = SpotifyWebEpisodeProbe()

    /// 页面此刻放的那一条。
    public struct Reading: Equatable, Sendable {
        public let type: String
        public let uri: String
        public let name: String
        public let show: String
        /// 单集原来的长度(秒),不含插播广告;单集资料和播放队列里都没有时为 nil。播放器状态里的时长放起来之后是连广告一起算的,不能当原长。
        public let originalDuration: Double?
        public let paused: Bool

        public init(type: String, uri: String, name: String, show: String, originalDuration: Double?, paused: Bool) {
            self.type = type
            self.uri = uri
            self.name = name
            self.show = show
            self.originalDuration = originalDuration
            self.paused = paused
        }

        /// 是单集时的 22 位 id。
        public var episodeID: String? { type == "episode" ? SpotifyEpisodes.episodeID(ofURI: uri) : nil }
    }

    public enum Verdict: Equatable, Sendable {
        case episode(Reading)
        /// 不是歌也不是单集(有声书章节、DJ 口播):当没在放音乐,口径同桌面版(`SpotifyNotificationHint.contentKind`)。
        case notMusic
        case notEpisode
    }

    /// 一次读数对这一条会话说明了什么。
    public enum Outcome: Equatable, Sendable {
        case verdict(Verdict)
        /// 页面在放,但名字还不是会话里的这一条:换曲那一下页面和会话谁先谁后不一定,接着读。
        case notYet
        /// 页面读不到,或停在别的东西上(在放的是另一个网站):别再等。
        case unrelated
    }

    /// 页面查询缓存里的一份文字稿。
    public struct Transcript: Equatable, Sendable {
        public struct Word: Equatable, Sendable {
            public let startMs: Int
            public let numChars: Int

            public init(startMs: Int, numChars: Int) {
                self.startMs = startMs
                self.numChars = numChars
            }
        }
        public struct Sentence: Equatable, Sendable {
            public let startMs: Int
            public let text: String
            public let words: [Word]

            public init(startMs: Int, text: String, words: [Word]) {
                self.startMs = startMs
                self.text = text
                self.words = words
            }
        }
        public let episodeID: String
        /// 页面自己的同步状态编号:2 逐词、3 逐句,1 是静态的(点了「转录」才下载的那种,多半也带逐词时间)。
        public let status: Int
        public let originalDuration: Double
        public let sentences: [Sentence]

        public init(episodeID: String, status: Int, originalDuration: Double, sentences: [Sentence]) {
            self.episodeID = episodeID
            self.status = status
            self.originalDuration = originalDuration
            self.sentences = sentences
        }

        /// 有时间轴可用。静态的看时间本身:每个起点都在同一刻就是没有。
        public var isSynced: Bool {
            switch status {
            case 2, 3: return true
            case 1:
                guard let first = sentences.first?.startMs else { return false }
                return sentences.contains { $0.startMs != first || $0.words.contains { $0.startMs != first } }
            default: return false
            }
        }
    }

    /// 新的一条最多等这么久的结论:这段时间 Discord 保持上一份,页面也只读到这时候。
    public static let pendingSecs: TimeInterval = 2
    /// 写给引擎的「还没认出来」最多标这么久(`undecided`)。
    static let undecidedSecs: TimeInterval = 4
    static let rereadDelay: TimeInterval = 0.3
    /// 同一条最多问几轮。
    static let maxRounds = 3
    static let remembered = 16
    /// 文字稿没读到时隔多久再读一次,用完停在最后一档:文字稿可能是用户放到一半才打开「正在播放」栏下载的。
    static let pullDelays: [TimeInterval] = [1, 2, 4, 8, 15, 30, 60]
    /// 主页面读过这么多次都没有,才去替用户点「转录」:「正在播放」栏开着时页面开播几秒内自己会下载。
    static let readsBeforeLoading = 2
    static let platformID = "spotifyWeb"

    // MARK: - 页面脚本

    /// 从正在播放那块往上找播放器(`api`)和查询缓存(`qc`),两段脚本共用。不许有双引号和反斜杠(见 `BrowserTabProbeScript`)。
    /// 原长先取单集资料;那份资料页面不一定下载,没有就取播放队列里当前这一条的,它同样不含插播广告。
    static let findJS = [
        "var w = document.querySelector('\(SpotifyWebAdProbe.nowPlayingWidgetSelector)');",
        "var fk = w ? Object.keys(w).filter(function(k){ return k.indexOf('__reactFiber') === 0; })[0] : null;",
        "var f = fk ? w[fk] : null, api = null, qc = null;",
        "while (f && !(api && qc)) { var mp = f.memoizedProps; if (mp) {",
        " if (!api && mp.playerAPI && typeof mp.playerAPI.getState === 'function') api = mp.playerAPI;",
        " if (!qc && mp.client && typeof mp.client.getQueryCache === 'function') qc = mp.client.getQueryCache();",
        " } f = f.return; }",
        "var st = api ? api.getState() : null, it = st ? st.item : null, uri = String((it && it.uri) || '');",
        "var all = qc ? qc.getAll() : [], US = String.fromCharCode(31), len = '';",
        "all.forEach(function(q){ var d = q.state ? q.state.data : null, k = q.queryKey;",
        " if (k && k[0] === 'useEpisodeOrChapter' && d && d.uri === uri && d.duration && typeof d.duration.milliseconds === 'number') len = String(d.duration.milliseconds); });",
        "var cur = (!len && api && typeof api.getQueue === 'function') ? (api.getQueue() || {}).current : null;",
        "if (cur && cur.uri === uri && cur.duration && cur.duration.milliseconds > 0) len = String(cur.duration.milliseconds);",
    ].joined()

    /// 回 `类型 US 地址 US 名字 US 节目 US 原长毫秒 US 是否暂停`,暂停的前面带 `PAUSED:`。
    public static let episodeJS = BrowserTabProbeScript.inPageWorld(
        core: [
            "function(){", findJS,
            "if (!uri) return 'NOTFOUND';",
            "var show = (it.show && it.show.name) || (it.album && it.album.name) || '';",
            "return (st.isPaused ? 'PAUSED:' : '') + [String(it.type || ''), uri, String(it.name || ''), String(show), len, st.isPaused ? '1' : '0'].join(US);",
            "}",
        ].joined(),
        pageVisible: SpotifyWebAdProbe.pageWorldVisibleJS)

    /// 把查询缓存里的一份文字稿写成一串:一句一条、RS 分隔,第一条 `地址 US 同步状态 US 原长毫秒`,之后每条 `起点 US 句子 US 词`,词是
    /// `离句首的毫秒,字数;…`(36 进制)。只有空白的段并进前一个词。句子里的 `NOTFOUND` 换个等长写法,不然挑标签页那段 AppleScript
    /// 会当成没读到。太长的给空串。接在 `findJS` 后面用。
    static let encodeJS = [
        "var encode = function(doc){ var ctl = new RegExp('[' + String.fromCharCode(1) + '-' + US + ']', 'g');",
        "var out = [uri + US + String(doc.timeSyncedStatus) + US + len];",
        "for (var i = 0; i < doc.section.length; i++) { var t = doc.section[i].text, s = t ? t.sentence : null; if (!s) continue;",
        " var x = String(s.text || ''), h = s.highlight || [], b = Number(s.startMs) || 0, ws = [], at = 0;",
        " for (var j = 0; j < h.length; j++) { var n = Number(h[j].numChars) || 0, blank = !x.substr(at, n).trim(); at += n;",
        "  if (blank && ws.length) ws[ws.length - 1][1] += n; else ws.push([Number(h[j].startMs) - b, n]); }",
        " x = x.replace(ctl, ' ').replace(/notfound/gi, 'n0tf0und');",
        " out.push(b.toString(36) + US + x + US + ws.map(function(p){ return p[0].toString(36) + ',' + p[1].toString(36); }).join(';')); }",
        "out = out.join(String.fromCharCode(30));",
        "return out.length > \(maxTranscriptChars) ? '' : out; };",
    ].joined()

    /// 此刻这一集的文字稿(写法见 `encodeJS`)。上一集的数据会留在页面里,所以按此刻的地址对查询键。
    public static let transcriptJS = BrowserTabProbeScript.inPageWorld(
        core: [
            "function(){", findJS, encodeJS,
            "if (uri.indexOf('spotify:episode:') !== 0 || !len) return 'NOTFOUND';",
            "var best = null, count = 0;",
            "all.forEach(function(q){ var k = q.queryKey, d = q.state ? q.state.data : null;",
            " if (!k || k[0] !== 'transcriptV2' || !k[1] || k[1].episodeUri !== uri || !d || !d.section) return;",
            " if (d.section.length > count) { best = d; count = d.section.length; } });",
            "if (!best) return 'NOTFOUND';",
            "var text = encode(best);",
            "return text ? (st.isPaused ? 'PAUSED:' : '') + text : 'NOTFOUND';",
            "}",
        ].joined(),
        pageVisible: SpotifyWebAdProbe.pageWorldVisibleJS)

    /// 编码后超过这么多字符的不要(两小时四十分钟的英文单集约 45 万)。全是汉字时一个字符三个字节,也要装得进扩展通道的一帧
    /// (`BrowserExtensionServer.maxFramePayload`)。
    public static let maxTranscriptChars = 1_200_000
    static let eventTimeoutSeconds = 4
    static let processTimeout: TimeInterval = 6

    // MARK: - 解析

    public static func parseEpisode(_ raw: String) -> Reading? {
        let f = trimmed(raw).components(separatedBy: "\u{1f}")
        guard f.count == 6, !f[1].isEmpty else { return nil }
        let ms = Double(f[4]).flatMap { $0 > 0 ? $0 : nil }
        return Reading(type: f[0], uri: f[1], name: f[2], show: f[3], originalDuration: ms.map { $0 / 1000 }, paused: f[5] == "1")
    }

    public static func parseTranscript(_ raw: String) -> Transcript? {
        let records = trimmed(raw).components(separatedBy: "\u{1e}")
        let head = records[0].components(separatedBy: "\u{1f}")
        guard head.count == 3, let id = SpotifyEpisodes.episodeID(ofURI: head[0]), let status = Int(head[1]),
              let ms = Double(head[2]), ms > 0 else { return nil }
        var sentences: [Transcript.Sentence] = []
        sentences.reserveCapacity(records.count)
        for record in records.dropFirst() {
            let f = record.components(separatedBy: "\u{1f}")
            guard f.count == 3, let start = Int(f[0], radix: 36) else { return nil }
            var words: [Transcript.Word] = []
            for word in f[2].split(separator: ";") {
                let p = word.split(separator: ",")
                guard p.count == 2, let offset = Int(p[0], radix: 36), let n = Int(p[1], radix: 36) else { return nil }
                words.append(.init(startMs: start + offset, numChars: n))
            }
            sentences.append(.init(startMs: start, text: f[1], words: words))
        }
        guard !sentences.isEmpty else { return nil }
        return Transcript(episodeID: id, status: status, originalDuration: ms / 1000, sentences: sentences)
    }

    /// osascript 在输出末尾补一个换行。
    private static func trimmed(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    }

    /// `document` 写出的 JSON 的形状。
    private struct Document: Encodable {
        struct Highlight: Encodable { let startMs: Int, numChars: Int }
        struct Sentence: Encodable { let startMs: Int, text: String, highlight: [Highlight] }
        struct Text: Encodable { let sentence: Sentence }
        struct Section: Encodable { let startMs: Int, text: Text }
        let episode: String, section: [Section], timeSyncedStatus: String
    }

    /// 换成 Spotify 客户端缓存里那种 JSON,引擎用同一段代码解析;单集 id 写在最前面,引擎只看文件头就知道是哪一集。
    public static func document(_ transcript: Transcript) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(Document(
            episode: transcript.episodeID,
            section: transcript.sentences.map { s in
                Document.Section(startMs: s.startMs, text: .init(sentence: .init(
                    startMs: s.startMs, text: s.text, highlight: s.words.map { .init(startMs: $0.startMs, numChars: $0.numChars) })))
            },
            timeSyncedStatus: transcript.status == 2 ? "SYLLABLE_SYNCED" : transcript.status == 3 ? "SENTENCE_SYNCED" : "STATIC"))
    }

    /// 名字对得上会话的歌名才算说的是这一条。
    public static func outcome(_ reading: Reading?, sessionTitle: String) -> Outcome {
        guard let reading else { return .unrelated }
        guard SpotifyNotificationHint.fold(reading.name) == SpotifyNotificationHint.fold(sessionTitle) else {
            return reading.paused ? .unrelated : .notYet
        }
        if reading.episodeID != nil { return .verdict(.episode(reading)) }
        return .verdict(SpotifyNotificationHint.contentKind(ofURI: reading.uri) == .notMusic ? .notMusic : .notEpisode)
    }

    static func pullDelay(afterAttempts n: Int) -> TimeInterval { n <= 0 ? 0 : pullDelays[min(n, pullDelays.count) - 1] }

    // MARK: - 状态

    private struct Pull {
        var episodeID = ""
        var attempts = 0
        var nextAt = Date.distantPast
        var inFlight = false
        /// 页面里那份已经读到过(没有时间轴,或者引擎解析不出来):不用再替用户点。
        var known = false
    }

    private let lock = NSLock()
    /// 最近认过的几条,最后一个最新。
    private var verdicts: [(key: String, verdict: Verdict)] = []
    private var current: (key: String, since: Date, rounds: Int, settled: Bool)?
    private var inFlightKey: String?
    private var failureBackoff = ProbeFailureBackoff()
    private var pull = Pull()
    private var resultSink: (@Sendable () -> Void)?

    private init() {}

    /// 有结论、等不到结论不再等、文字稿读到时各调一次(在后台队列上)。
    public func setResultSink(_ sink: @escaping @Sendable () -> Void) {
        lock.lock()
        resultSink = sink
        lock.unlock()
    }

    static func key(bundleID: String, artist: String?, title: String?) -> String {
        bundleID + "\u{0}" + MediaControlSnapshot.trackKey(artist: artist, title: title)
    }

    /// 这个浏览器的会话值不值得问:配对了 Spotify 网页版,歌名、歌手都有(广告没有歌手,归 `SpotifyWebAdProbe`)。
    static func applies(bundleID: String, title: String?, artist: String?) -> Bool {
        guard !(title ?? "").isEmpty, !(artist ?? "").isEmpty else { return false }
        return BrowserPositionProbe.shared.isPaired(bundleID: bundleID, platformID: platformID)
    }

    /// 会话这一条认出来的单集;还没结论时后台去问、返回 nil。在轮询的后台线程上调,每拍一次。
    func episode(bundleID: String, title: String?, artist: String?) -> Reading? {
        guard Self.applies(bundleID: bundleID, title: title, artist: artist) else { return nil }
        let key = Self.key(bundleID: bundleID, artist: artist, title: title)
        lock.lock()
        if let known = verdicts.last(where: { $0.key == key })?.verdict {
            if let state = current, state.key != key { current = nil }
            lock.unlock()
            if case .episode(let reading) = known { return reading }
            return nil
        }
        lock.unlock()
        kick(bundleID: bundleID, key: key, title: title ?? "")
        return nil
    }

    /// 会话这一条页面已经说了不是歌也不是单集。只看记下的结论,不去问;还没结论、读不到页面都是 false。
    public func knownNotMusic(bundleID: String, title: String?, artist: String?) -> Bool {
        let key = Self.key(bundleID: bundleID, artist: artist, title: title)
        lock.lock()
        defer { lock.unlock() }
        return verdicts.last { $0.key == key }?.verdict == .notMusic
    }

    /// 单测用:直接记一条结论。
    public func note(_ verdict: Verdict, bundleID: String, title: String, artist: String) {
        finish(key: Self.key(bundleID: bundleID, artist: artist, title: title), verdict: verdict)
    }

    /// 这个浏览器此刻这一条还在等结论:Discord 等到什么时候;不在等为 nil。
    public func pendingUntil(bundleID: String?, now: Date = Date()) -> Date? {
        guard let since = askingSince(bundleID: bundleID, now: now) else { return nil }
        let until = since.addingTimeInterval(Self.pendingSecs)
        return now < until ? until : nil
    }

    /// 这个浏览器此刻这一条是歌还是单集还没认出来(写给引擎的那个标记)。读页面慢时比 `pendingUntil` 等得久:这段时间歌词、封面
    /// 照常出,晚的只有「正在播放」。上限同引擎的 `spokenVerdictWait`。
    public func undecided(bundleID: String?, now: Date = Date()) -> Bool {
        askingSince(bundleID: bundleID, now: now).map { now < $0.addingTimeInterval(Self.undecidedSecs) } ?? false
    }

    /// 正在问的这一条从什么时候开始问的;有结论、问不到为 nil。刚听出这个浏览器在放 YouTube Music 时也为 nil。
    private func askingSince(bundleID: String?, now: Date) -> Date? {
        guard let bundleID else { return nil }
        lock.lock()
        let state = current
        lock.unlock()
        guard let state, state.key.hasPrefix(bundleID + "\u{0}"), !state.settled,
              BrowserPositionProbe.shared.playingPlatformID(forBundleID: bundleID, now: now) != BrowserExtensionBridge.youTubeMusicPlatformID
        else { return nil }
        return state.since
    }

    private func kick(bundleID: String, key: String, title: String) {
        guard let host = BrowserPositionProbe.probeTargetBundleID(forReported: bundleID) else { return }
        let family = BrowserAutomationPermission.family(forBundleID: host)
        guard family != nil || BrowserExtensionBridge.isExtensionBrowser(host) else { return }
        let now = Date()
        lock.lock()
        if current?.key != key { current = (key, now, 0, false) }
        guard inFlightKey != key, let state = current, state.rounds < Self.maxRounds,
              !failureBackoff.suppresses(key: key, now: now) else {
            lock.unlock()
            return
        }
        current?.rounds += 1
        inFlightKey = key
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.finish(key: key, verdict: Self.settle(host: host, family: family, title: title, deadline: now.addingTimeInterval(Self.pendingSecs)))
        }
    }

    /// 读到有结论、读不到或到点为止。Chromium 系每页第一次读只装上读取脚本、必然读不到(见 `BrowserTabProbeScript.inPageWorld`),
    /// 所以头一次没读到也再读一次。
    private static func settle(host: String, family: BrowserAutomationPermission.Family?, title: String, deadline: Date) -> Verdict? {
        var reads = 0
        while true {
            let raw = read(host: host, family: family, js: episodeJS, action: "spotifyEpisode", label: "spotify-episode")
            reads += 1
            switch outcome(raw.flatMap(parseEpisode), sessionTitle: title) {
            case .verdict(let verdict): return verdict
            case .unrelated where reads > 1: return nil
            case .unrelated, .notYet: break
            }
            guard Date().addingTimeInterval(rereadDelay) < deadline else { return nil }
            Thread.sleep(forTimeInterval: rereadDelay)
        }
    }

    private func finish(key: String, verdict: Verdict?) {
        lock.lock()
        if inFlightKey == key { inFlightKey = nil }
        if current?.key == key { current?.settled = true }
        if let verdict {
            verdicts.removeAll { $0.key == key }
            verdicts.append((key, verdict))
            if verdicts.count > Self.remembered { verdicts.removeFirst() }
            failureBackoff.reset()
        } else {
            failureBackoff.noteFailure(key: key, now: Date())
        }
        let sink = resultSink
        lock.unlock()
        if case .episode(let reading) = verdict {
            logger.notice("spotify web: podcast episode on the page episode=\(reading.episodeID ?? "", privacy: .public) original=\(reading.originalDuration ?? 0, format: .fixed(precision: 3))")
        }
        if verdict == .notMusic {
            logger.notice("spotify web: the page is not playing music, not reported as a song track=\(key.split(separator: "\u{0}").last.map(String.init) ?? "", privacy: .public)")
        }
        sink?()
    }

    static func read(host: String, family: BrowserAutomationPermission.Family?, js: String, action: String, label: String) -> String? {
        let out = family.map {
            BrowserTabProbeScript.run(bundleID: host, family: $0, hostMarker: SpotifyWebAdProbe.hostMarker, js: js,
                                      eventTimeoutSeconds: eventTimeoutSeconds, processTimeout: processTimeout, label: label)
        } ?? BrowserExtensionStore.shared.run(bundleID: host, host: SpotifyWebAdProbe.hostMarker, action: action, timeout: processTimeout)
        guard let out, !out.hasPrefix("NOTFOUND") else { return nil }
        return out
    }

    // MARK: - 文字稿

    /// 屏上这一集还没有文字稿:到点就去页面里读一次,读到了写成文件交给引擎解析。在放的时候每拍调一次。
    func pullTranscript(for episode: SpotifyEpisodes.Episode, now: Date = Date()) {
        guard let bundleID = episode.webBundleID, let host = BrowserPositionProbe.probeTargetBundleID(forReported: bundleID) else { return }
        let family = BrowserAutomationPermission.family(forBundleID: host)
        guard family != nil || BrowserExtensionBridge.isExtensionBrowser(host) else { return }
        lock.lock()
        if pull.episodeID != episode.id { pull = Pull(episodeID: episode.id) }
        let load = !pull.inFlight && pull.attempts >= Self.readsBeforeLoading && !pull.known
        lock.unlock()
        if load, SpotifyWebTranscriptLoader.shared.want(episode, browser: .init(bundleID: host, family: family), now: now) { return }
        lock.lock()
        guard !pull.inFlight, now >= pull.nextAt else {
            lock.unlock()
            return
        }
        pull.inFlight = true
        pull.attempts += 1
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var raw = Self.read(host: host, family: family, js: Self.transcriptJS, action: "spotifyTranscript", label: "spotify-transcript")
            if raw == nil, family != nil {
                Thread.sleep(forTimeInterval: Self.rereadDelay)
                raw = Self.read(host: host, family: family, js: Self.transcriptJS, action: "spotifyTranscript", label: "spotify-transcript")
            }
            self?.received(raw.flatMap(Self.parseTranscript), for: episode)
        }
    }

    /// 主页面里读到的,或者 `SpotifyWebTranscriptLoader` 拿到的。
    func received(_ transcript: Transcript?, for episode: SpotifyEpisodes.Episode) {
        let mine = transcript?.episodeID == episode.id
        var delivered = false
        if let transcript, mine, transcript.isSynced {
            SpotifyEpisodes.noteWebOriginalDuration(transcript.originalDuration, id: episode.id, bundleID: episode.webBundleID)
            delivered = Self.document(transcript).map { ApplePodcastTranscripts.deliverPageTranscript($0, episodeID: episode.id) } ?? false
        }
        lock.lock()
        if pull.episodeID == episode.id {
            pull.inFlight = false
            // 没有时间轴的、交给引擎却解析不出来的,再读多半还是那份:隔最久那一档再来。
            if mine { (pull.attempts, pull.known) = (Self.pullDelays.count, true) }
            pull.nextAt = Date().addingTimeInterval(Self.pullDelay(afterAttempts: pull.attempts))
        }
        // 页面上已经是同名的另一集:把认过的那条作废,重新认。
        if transcript != nil, !mine {
            verdicts.removeAll { if case .episode(let r) = $0.verdict { return r.episodeID == episode.id } else { return false } }
            current = nil
        }
        let sink = resultSink
        lock.unlock()
        if let transcript, mine {
            logger.notice("spotify web: transcript on the page episode=\(episode.id, privacy: .public) status=\(transcript.status) sentences=\(transcript.sentences.count) delivered=\(delivered)")
        }
        if transcript != nil { sink?() }
    }
}

/// 网页版单集在放时什么时候再读一次页面位置。
///
/// 拖动、变速、恢复播放之后声音会断一截(实测 0.6～1.4 秒,负载高时更久),系统会话的新锚点按没断算,一直偏快到下一次操作;
/// 页面的播放器状态会自己改过来,快的约半秒后,慢的要等它约 15 秒一次的例行上报。所以锚点一变就约好两次重读。
/// 只给单集用:单集能变速、一放几十分钟,偏了没有换歌来纠;网页版的歌照旧一首读一次。见 02 章决策 383。
struct WebEpisodeRereads {
    static let delays: [TimeInterval] = [2.5, 17]
    private var dueAt: [Date] = []

    mutating func anchorMoved(at now: Date) { dueAt = Self.delays.map { now.addingTimeInterval($0) } }
    mutating func cancel() { dueAt = [] }

    /// 到点了没有;到点的一次用掉。
    mutating func takeDue(now: Date) -> Bool {
        let left = dueAt.filter { $0 > now }
        defer { dueAt = left }
        return left.count < dueAt.count
    }
}
