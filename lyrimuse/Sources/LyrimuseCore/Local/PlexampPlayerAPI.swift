import AppKit
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Plexamp 在本机开着的 Plex 播放器接口(优先 32500,被占时换端口;不要令牌):读它的时间线(状态、曲目、循环、随机、音量),
/// 发播放 / 暂停、上下首、循环档、音量。随机只读,没接写。
/// 时间线里的进度约每秒才更新一次,不拿来当位置。见 02 章决策 242。
public final class PlexampPlayerAPI: @unchecked Sendable {
    public static let shared = PlexampPlayerAPI()

    /// 它优先开的端口;被占着时换一个随机端口(实测 64239),连不上就按进程找(`discoverPort`)。
    public static let preferredPort = 32500
    /// 两次找端口至少隔这么久:Plexamp 没开、远程控制关着时每次都连不上,别每次都去扫。
    static let discoverIntervalSecs: TimeInterval = 10
    /// 本机回环,应答在几毫秒内;连不上(Plexamp 没开)时也很快失败。
    public static let requestTimeout: TimeInterval = 0.5
    static let clientIdentifier = "lyrimuse"

    /// 时间线里音乐那一条。
    public struct Timeline: Equatable, Sendable {
        public var state: String
        public var ratingKey: String?
        public var volume: Int?
        public var shuffle: Bool?
        public var repeatMode: Int?
        /// 进度(秒)。隔半秒到一秒才刷新一次,只给 `PlexampStartCalibration` 按刷新的那一刻用,不直接当位置。
        public var position: Double?

        public init(state: String, ratingKey: String?, volume: Int?, shuffle: Bool?, repeatMode: Int?, position: Double? = nil) {
            self.state = state
            self.ratingKey = ratingKey
            self.volume = volume
            self.shuffle = shuffle
            self.repeatMode = repeatMode
            self.position = position
        }
    }

    private let lock = NSLock()
    private var commandID = 0
    private var port = PlexampPlayerAPI.preferredPort
    private var lastDiscovery: Date?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = PlexampPlayerAPI.requestTimeout
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    private init() {}

    /// 从 `/player/timeline/poll` 的应答里取 `type="music"` 那一条。认不出为 nil。纯函数,selftest 覆盖。
    public static func parseTimeline(_ xml: String) -> Timeline? {
        guard let element = xml.components(separatedBy: "<Timeline ").dropFirst()
            .first(where: { $0.contains("type=\"music\"") }) else { return nil }
        let head = element.components(separatedBy: ">").first ?? element
        func attribute(_ name: String) -> String? {
            guard let range = head.range(of: " \(name)=\"") ?? (head.hasPrefix("\(name)=\"") ? head.range(of: "\(name)=\"") : nil)
            else { return nil }
            let rest = head[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            return String(rest[..<end])
        }
        guard let state = attribute("state") else { return nil }
        return Timeline(state: state, ratingKey: attribute("ratingKey"), volume: attribute("volume").flatMap { Int($0) },
                        shuffle: attribute("shuffle").map { $0 == "1" }, repeatMode: attribute("repeat").flatMap { Int($0) },
                        position: attribute("time").flatMap { Double($0) }.map { $0 / 1000 })
    }

    /// 循环档:Plex 的约定 0 关、1 单曲、2 列表。随机不进档位(没接写,开着也只影响下一首是谁)。纯函数,selftest 覆盖。
    public static func playbackMode(repeatMode: Int?) -> MusicPlaybackController.MusicPlaybackMode? {
        switch repeatMode {
        case 0?: return .list
        case 1?: return .repeatOne
        case 2?: return .repeatAll
        default: return nil
        }
    }

    /// 切到某一档要写的 `repeat` 值;随机没接,为 nil。纯函数,selftest 覆盖。
    public static func repeatValue(for mode: MusicPlaybackController.MusicPlaybackMode) -> Int? {
        switch mode {
        case .list: return 0
        case .repeatOne: return 1
        case .repeatAll: return 2
        case .shuffle: return nil
        }
    }

    public static let modeOptions: MusicPlaybackController.PlaybackModeOptions = [.repeatAll, .repeatOne]

    nonisolated(unsafe) private static var electronByPID: [Int: Bool] = [:]
    private static let electronLock = NSLock()

    /// 这个进程是不是 Electron 那一代(4.13 及以前):包里带 `Electron Framework`。4.50 起是 Tauri,两代的系统会话锚点不一样
    /// (见 LocalPlaybackSource.plexampFreshStartLead)。按进程号记一次。
    public static func isElectronBuild(pid: Int?) -> Bool {
        guard let pid, pid > 0 else { return false }
        electronLock.lock()
        defer { electronLock.unlock() }
        if let known = electronByPID[pid] { return known }
        let bundle = NSRunningApplication(processIdentifier: pid_t(pid))?.bundleURL
        let electron = bundle.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } ?? false
        electronByPID[pid] = electron
        return electron
    }

    /// 失焦时发的那一条的路径。播放 / 暂停按它此刻的状态选 play 或 pause;状态读不到时发 play。纯函数,selftest 覆盖。
    public static func commandPath(_ command: PlaybackMenuControl.Command, state: String?) -> String {
        switch command {
        case .playPause: return state == "playing" ? "/player/playback/pause" : "/player/playback/play"
        case .nextTrack: return "/player/playback/skipNext"
        case .previousTrack: return "/player/playback/skipPrevious"
        }
    }

    /// 读时间线。Plexamp 没开、连不上、认不出为 nil。最多等 `requestTimeout`,别在主线程调。
    public func timeline() -> Timeline? {
        guard let data = request("/player/timeline/poll", query: [("wait", "0")]),
              let xml = String(data: data, encoding: .utf8) else { return nil }
        return Self.parseTimeline(xml)
    }

    public func playbackMode() -> MusicPlaybackController.PlaybackModeState? {
        Self.playbackMode(repeatMode: timeline()?.repeatMode).map { .init(mode: $0, options: Self.modeOptions) }
    }

    public func setPlaybackMode(_ mode: MusicPlaybackController.MusicPlaybackMode) -> Bool {
        guard let value = Self.repeatValue(for: mode) else { return false }
        return request("/player/playback/setParameters", query: [("repeat", String(value)), ("type", "music")]) != nil
    }

    public func volume() -> Int? { timeline()?.volume }

    public func setVolume(_ value: Int) -> Bool {
        let clamped = min(100, max(0, value))
        return request("/player/playback/setParameters", query: [("volume", String(clamped)), ("type", "music")]) != nil
    }

    /// 失焦时的播放 / 暂停、上下首。连不上为 false。
    @discardableResult
    public func send(_ command: PlaybackMenuControl.Command) -> Bool {
        let state = command == .playPause ? timeline()?.state : nil
        return request(Self.commandPath(command, state: state), query: [("type", "music")]) != nil
    }

    /// 同步 GET,最多等 `requestTimeout`;200 才交回正文。连不上时找一次端口再试(见 `discoverPort`)。
    private func request(_ path: String, query: [(String, String)]) -> Data? {
        lock.lock()
        let current = port
        lock.unlock()
        if let data = request(path, query: query, port: current) { return data }
        guard let found = discoverPort(), found != current else { return nil }
        return request(path, query: query, port: found)
    }

    /// Plexamp 的本机接口这会儿在哪个端口:32500,或它主进程、子进程(Electron 那一代开在渲染进程里)正在监听的端口里
    /// 回 `/resources` 说自己是 Plexamp 的那个。找到了记下;隔 `discoverIntervalSecs` 内不重找。
    private func discoverPort() -> Int? {
        lock.lock()
        if let last = lastDiscovery, Date().timeIntervalSince(last) < Self.discoverIntervalSecs {
            lock.unlock()
            return nil
        }
        lastDiscovery = Date()
        lock.unlock()
        guard let main = PlayerProcess.pid(bundleID: PlaybackPlayer.plexamp.bundleIdentifier) else { return nil }
        var candidates = [Self.preferredPort]
        for pid in [main] + ProcessOpenFiles.childPIDs(of: main) {
            for p in ProcessOpenFiles.listeningTCPPorts(pid: pid) where !candidates.contains(p) { candidates.append(p) }
        }
        for candidate in candidates {
            guard let data = request("/resources", query: [], port: candidate),
                  String(data: data, encoding: .utf8)?.contains("product=\"Plexamp\"") == true else { continue }
            lock.lock()
            port = candidate
            lock.unlock()
            return candidate
        }
        return nil
    }

    /// 同步 GET 一个端口,最多等 `requestTimeout`;200 才交回正文。每次带递增的 `commandID` 和客户端标识(Plex 播放器接口按它们认请求方)。
    private func request(_ path: String, query: [(String, String)], port: Int) -> Data? {
        lock.lock()
        commandID += 1
        let id = commandID
        lock.unlock()
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } + [URLQueryItem(name: "commandID", value: String(id))]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.setValue(Self.clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("Lyrimuse", forHTTPHeaderField: "X-Plex-Device-Name")
        let done = DispatchSemaphore(value: 0)
        var result: (data: Data?, status: Int?) = (nil, nil)
        session.dataTask(with: request) { data, response, _ in
            result = (data, (response as? HTTPURLResponse)?.statusCode)
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + Self.requestTimeout + 0.1) == .success else { return nil }
        return result.status == 200 ? result.data : nil
    }
}

/// Plexamp 4.50 起(Tauri)系统那份会话的位置补全:每发一份带位置的锚点,约 0.5 秒后紧跟一份把位置清空的(时刻是那一刻、
/// 歌名不变),之后再读会话也一直没有位置;新起一首那一份本来就没有位置。不补的话每读到一份没位置的就当位置 0、按跳转处理,
/// 屏上位置隔一两秒归零一次。见 02 章决策 242。
public enum PlexampSessionAnchor {
    public struct Anchor: Equatable, Sendable {
        public var identity: String
        public var elapsed: Double
        /// media-control 那份时刻原文(`MediaControlMicros.timestampString` 的写法)。
        public var timestamp: String
        public var rate: Double
        /// 跟着这份锚点来的那份清空位置的会话的时刻;之后读到同一个时刻的都是它。
        public var echoTimestamp: String?
        /// 这份的位置接得上同一首上一份锚点推到这一刻的位置:是这首自己报的(暂停、恢复、换歌前报停下的位置),
        /// 不是新歌带着旧歌名先到的那份。
        public var continuesLast: Bool

        public init(identity: String, elapsed: Double, timestamp: String, rate: Double, echoTimestamp: String? = nil,
                    continuesLast: Bool = false) {
            self.identity = identity
            self.elapsed = elapsed
            self.timestamp = timestamp
            self.rate = rate
            self.echoTimestamp = echoTimestamp
            self.continuesLast = continuesLast
        }
    }

    /// 清空位置的那份比锚点晚到多久之内算它的回声(实测 0.45~0.56 秒)。
    public static let echoWindowSecs: Double = 1.5
    /// 自然连播时新歌的锚点先带着上一首的歌名到、约 0.5 秒后歌名才换(换的那份不带位置),这份锚点比声音早这么多。
    public static let naturalStartLeadSecs: Double = 0.5
    /// 自然连播那份锚点的位置是新歌刚开头(实测 1.6 秒);换歌前先报旧歌停下位置的(点播另一首)大得多,不接。
    public static let naturalStartMaxElapsedSecs: Double = 4
    /// 带位置的锚点跟同一首上一份推到这一刻的位置差在这之内,算这首自己接着报的(`Anchor.continuesLast`)。旧歌刚放几秒就点播
    /// 另一首时,报的停下位置也只有几秒,只按位置大小分不出来。见 02 章决策 251。
    public static let continuationToleranceSecs: Double = 1

    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: Anchor?

    static func seconds(_ timestamp: String) -> Double? {
        MediaControlMicros.date(fromTimestampString: timestamp)?.timeIntervalSince1970
            ?? ISO8601DateFormatter().date(from: timestamp)?.timeIntervalSince1970
    }

    /// 补全后的位置、时刻、速率,和要记下的锚点。带位置的原样交回(速率缺了按在不在放补成 1 / 0)并记下;
    /// 没位置的:同一首、是上一份锚点的回声的沿用那份锚点;换了一首、上一份锚点刚到(还没跟过回声)的是自然连播,接过那份锚点;
    /// 在放、带时刻、不是这两种的当新起一首,从 0 起算。纯函数,selftest 覆盖。
    public static func fill(identity: String, playing: Bool?, elapsed: Double?, timestamp: String?, rate: Double?, last: Anchor?)
        -> (elapsed: Double?, timestamp: String?, rate: Double?, remember: Anchor?) {
        let effectiveRate = rate ?? (playing == true ? 1 : 0)
        if let elapsed, let timestamp {
            var continues = false
            if let last, last.identity == identity, let t = seconds(timestamp), let a = seconds(last.timestamp), t >= a {
                continues = abs(last.elapsed + (t - a) * last.rate - elapsed) <= continuationToleranceSecs
            }
            let anchor = Anchor(identity: identity, elapsed: elapsed, timestamp: timestamp, rate: effectiveRate,
                                continuesLast: continues)
            return (elapsed, timestamp, effectiveRate, anchor)
        }
        guard elapsed == nil else { return (elapsed, timestamp, rate, last) }
        if let last, last.identity != identity, last.echoTimestamp == nil, !last.continuesLast,
           last.elapsed <= naturalStartMaxElapsedSecs,
           let ts = timestamp,
           let t = seconds(ts), let a = seconds(last.timestamp), t >= a, t - a <= echoWindowSecs {
            // 自然连播:上一份锚点是这首新歌的(先带着上一首的歌名到),接过来、扣掉它的超前量。
            let anchor = Anchor(identity: identity, elapsed: last.elapsed - naturalStartLeadSecs, timestamp: last.timestamp,
                                rate: last.rate, echoTimestamp: ts)
            return (anchor.elapsed, anchor.timestamp, anchor.rate, anchor)
        }
        if let last, last.identity == identity {
            let isEcho = timestamp.map { ts -> Bool in
                if ts == last.echoTimestamp { return true }
                guard let t = seconds(ts), let a = seconds(last.timestamp) else { return false }
                return t >= a && t - a <= echoWindowSecs
            } ?? true
            if isEcho {
                var kept = last
                if kept.echoTimestamp == nil { kept.echoTimestamp = timestamp }
                return (last.elapsed, last.timestamp, last.rate, kept)
            }
        }
        if playing == true, let timestamp {
            let anchor = Anchor(identity: identity, elapsed: 0, timestamp: timestamp, rate: effectiveRate)
            return (0, timestamp, effectiveRate, anchor)
        }
        return (elapsed, timestamp, rate, last)
    }

    /// 按量到的第 0 秒改过进度的那份锚点:认的是它原来的时刻,之后跳转、暂停、恢复各有新锚点,不受影响。改进度、不改时刻:
    /// 进度一样只换了时刻的会被 `MediaControlClient.isStaleAnchorRepublish` 当成重发,照旧按原来的时刻走。
    public struct Calibration: Equatable, Sendable {
        public var identity: String
        public var anchorTimestamp: String
        public var elapsed: Double
        public var timestamp: String
    }

    /// 改动超过这么多就不信:量到的不是这份锚点那一段。
    public static let maxCalibrationShiftSecs: Double = 1

    /// 这一份是不是新起了一首:在放,换了歌,或同一首又从头起了一份没位置的。`previous` 是读到它之前记着的锚点,`remember` 是
    /// 读完记下的。刚打开 Lyrimuse 时歌已经放了一阵的(锚点时刻早于 `echoWindowSecs`)不算。纯函数,selftest 覆盖。
    public static func isTrackStart(identity: String, playing: Bool?, elapsed: Double?, previous: Anchor?, remember: Anchor?,
                                    now: Double) -> Bool {
        guard playing == true, let remember, remember.identity == identity, let at = seconds(remember.timestamp),
              now - at <= echoWindowSecs else { return false }
        return previous?.identity != identity || (elapsed == nil && previous?.timestamp != remember.timestamp)
    }

    /// 换了锚点、新的已经过了开头:中间暂停、跳转过。新起一首后面跟来的那份也换时刻,进度还在开头。纯函数,selftest 覆盖。
    static func leftStart(previous: Anchor?, remember: Anchor?) -> Bool {
        guard let previous, let remember, remember.identity == previous.identity, remember.timestamp != previous.timestamp else { return false }
        return remember.elapsed > naturalStartMaxElapsedSecs
    }

    /// 第 0 秒是 `zero` 那一刻时,这份锚点该是多少。锚点比出声还早(在缓冲)时进度是负的,往后一秒取。换了一首、停着、差得太多为 nil。
    /// 纯函数,selftest 覆盖。
    public static func calibration(anchor: Anchor?, identity: String, zero: Double) -> Calibration? {
        guard let anchor, anchor.identity == identity, anchor.rate == 1, let at = seconds(anchor.timestamp),
              abs(zero + anchor.elapsed - at) <= maxCalibrationShiftSecs else { return nil }
        if at >= zero {
            return Calibration(identity: identity, anchorTimestamp: anchor.timestamp, elapsed: at - zero, timestamp: anchor.timestamp)
        }
        guard let later = MediaControlMicros.timestampString(((at + 1) * 1_000_000).rounded()) else { return nil }
        return Calibration(identity: identity, anchorTimestamp: anchor.timestamp, elapsed: at + 1 - zero, timestamp: later)
    }

    nonisolated(unsafe) private static var calibrated: Calibration?

    /// 正在用的开播校准;没校准过、锚点已经换了为 nil。位置那一侧读到新的就对齐一次。
    public static func calibratedStart() -> Calibration? {
        lock.lock()
        defer { lock.unlock() }
        guard let calibrated, calibrated.identity == last?.identity, calibrated.anchorTimestamp == last?.timestamp else { return nil }
        return calibrated
    }

    /// 解码系统会话时调:不是 Plexamp 的原样交回。Tauri 那一代新起一首时顺带起一次校准(见 `PlexampStartCalibration`)。
    static func filled(bundleID: String?, pid: Int?, identity: String, playing: Bool?, elapsed: Double?, timestamp: String?,
                       rate: Double?) -> (elapsed: Double?, timestamp: String?, rate: Double?) {
        guard bundleID == PlaybackPlayer.plexamp.bundleIdentifier else { return (elapsed, timestamp, rate) }
        lock.lock()
        let previous = last
        let out = fill(identity: identity, playing: playing, elapsed: elapsed, timestamp: timestamp, rate: rate, last: previous)
        last = out.remember
        let start = calibrated.flatMap { $0.identity == identity && $0.anchorTimestamp == out.timestamp ? $0 : nil }
        lock.unlock()
        if leftStart(previous: previous, remember: out.remember) { PlexampStartCalibration.dropDeferred() }
        if let pid, pid > 0,
           isTrackStart(identity: identity, playing: playing, elapsed: elapsed, previous: previous, remember: out.remember,
                        now: Date().timeIntervalSince1970),
           !PlexampPlayerAPI.isElectronBuild(pid: pid) {
            PlexampStartCalibration.begin { zero in
                lock.lock()
                defer { lock.unlock() }
                calibrated = calibration(anchor: last, identity: identity, zero: zero)
                return calibrated != nil
            }
        }
        return (start?.elapsed ?? out.elapsed, start?.timestamp ?? out.timestamp, out.rate)
    }
}
