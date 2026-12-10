import Foundation
import os
import LyrimuseCoreBase

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "ytm-rs-remote")

/// ytm-rs 自带的遥控接口(WebSocket,只听本机 `127.0.0.1:26540`,它设置里「连接 › Stream Deck」开着才有,不带鉴权)。
/// 连上先推一份快照,之后快照变了才推:歌名、歌手、专辑、封面地址、在不在放、喜欢、循环、随机、音量、整秒位置、时长;
/// 在放时每秒一帧。命令是一行 JSON(`{"cmd":"like","value":true}` 这类),没有跳转、没有倍速。
///
/// 这里拿它补系统会话缺的几样:加载中(系统那份已经报在放、声音还没出来)、开播时刻(`Clock`)、喜欢 / 模式 / 音量的读写、
/// 视频封面地址里的 videoId。播放 / 暂停、上下首照旧走系统会话。没开(连不上)时什么都不给,调用方只用系统会话;
/// 连接失败不打日志,只在连上、连上后断开时各打一行。连接由 `keepAlive` 每拍维持。见 02 章决策 354。
public final class YtmRsRemote: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let shared = YtmRsRemote()

    public static let endpoint = URL(string: "ws://127.0.0.1:26540")!

    public enum Event: Equatable, Sendable {
        case trackChanged
        case playState(playing: Bool)
        case seeked
    }

    /// 一帧快照里用得上的几样。
    public struct Frame: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var coverURL: String?
        public var playing: Bool
        public var liked: Bool
        public var repeatMode: String
        public var shuffle: Bool
        public var volume: Double
        public var position: Double
        public var duration: Double

        public init(title: String, artist: String, coverURL: String? = nil, playing: Bool, liked: Bool = false,
                    repeatMode: String = "off", shuffle: Bool = false, volume: Double = 1, position: Double, duration: Double = 0) {
            self.title = title
            self.artist = artist
            self.coverURL = coverURL
            self.playing = playing
            self.liked = liked
            self.repeatMode = repeatMode
            self.shuffle = shuffle
            self.volume = volume
            self.position = position
            self.duration = duration
        }

        /// 认「是不是同一首」的键:歌名、歌手去掉首尾空白。
        public var song: String { Self.song(title: title, artist: artist) }

        public static func song(title: String?, artist: String?) -> String {
            let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let a = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t + "\u{1F}" + a
        }
    }

    /// 快照正文 → `Frame`;不是 JSON、缺 `title` / `playing` / `position` 时 nil。纯函数,selftest 覆盖。
    public static func frame(from text: String) -> Frame? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let title = object["title"] as? String, let playing = object["playing"] as? Bool,
              let position = (object["position"] as? NSNumber)?.doubleValue else { return nil }
        return Frame(title: title, artist: object["artist"] as? String ?? "", coverURL: object["cover_url"] as? String,
                     playing: playing, liked: object["liked"] as? Bool ?? false,
                     repeatMode: object["repeat"] as? String ?? "off", shuffle: object["shuffle"] as? Bool ?? false,
                     volume: (object["volume"] as? NSNumber)?.doubleValue ?? 1, position: position,
                     duration: (object["duration"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// 封面地址是 YouTube 视频缩略图(`https://i.ytimg.com/vi/<videoId>/…`)时取出那个 videoId;歌曲版的封面
    /// (`yt3.googleusercontent.com/…`)不带 id,nil。纯函数,selftest 覆盖。
    public static func videoID(fromCoverURL url: String?) -> String? {
        guard let url, let components = URLComponents(string: url), components.scheme == "https",
              let host = components.host, host.hasSuffix(".ytimg.com") else { return nil }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "vi" || parts[0] == "vi_webp" else { return nil }
        let id = String(parts[1])
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard id.count == 11, id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return id
    }

    /// 系统会话那份该怎么用。
    public enum Reading: Equatable, Sendable {
        /// 照系统那份,不改。
        case system
        /// 报在放、声音没走起来:位置停在这里,等着出声。
        case waiting(position: Double)
        /// 位置换成按遥控接口的开播时刻算出来的。
        case clock(position: Double)
    }

    /// 按一帧帧的整秒位置夹出这一段连续播放的开播时刻。
    ///
    /// 位置是向下取整的秒数,所以每一帧的「到达时刻 − 位置」都不早于真开播时刻;取这一段里最小的那个(`startBound`)当上界。
    /// 这一首头一回从 0 秒翻成在放的那一帧(加载完)、和紧跟上一帧走了一秒的帧,离真值不到 0.2 秒,算夹准了(`settled`);暂停后恢复、跳转后的
    /// 第一帧落在一秒里的哪儿不知道,上界可能晚到 1 秒,等下一个整秒帧再夹准。
    /// 倍速不是 1 时位置走得比时钟快或慢,上界跟着每帧挪,读数是锯齿状的。纯数据,selftest 覆盖。
    public struct Clock: Equatable, Sendable {
        /// 系统那份的开播时刻比上界晚出这么多,就是它晚了(上界不会早于真值)。
        public static let lateSlack: Double = 0.15
        /// 夹准后,系统那份的开播时刻比上界早出这么多就不采信(开播那一帧报早了、声音还没出来)。
        public static let settledEarlySlack: Double = 0.45
        /// 没夹准时放宽到一整秒多一点。
        public static let looseEarlySlack: Double = 1.2
        /// 「到达时刻 − 位置」比上界大出这么多:往回跳了、或者卡了一阵,另起一段。
        public static let stallSecs: Double = 1.05
        /// 跳了这么多秒才发「拖了进度」;小的只另起一段,不发。
        public static let seekEventSecs: Double = 2.5
        /// 在放时这么久没有新帧,这块表就不用(它在放时每秒一帧)。
        public static let staleSecs: Double = 3.5

        public private(set) var song: String?
        public private(set) var playing = false
        public private(set) var startBound: Double?
        public private(set) var settled = false
        /// 这一首放起来过没有。
        public private(set) var played = false
        public private(set) var heldPosition: Double = 0
        public private(set) var lastPosition: Double = 0
        public private(set) var lastAt: Double = 0

        public init() {}

        /// 一帧进来(`at`:到达时刻,1970 秒),返回要发的事件(没有为 nil)。
        public mutating func handle(_ frame: Frame, at now: Double) -> Event? {
            defer {
                lastPosition = frame.position
                lastAt = now
            }
            let bound = now - frame.position
            guard frame.song == song else {
                let first = song == nil
                song = frame.song
                playing = frame.playing
                startBound = frame.playing ? bound : nil
                settled = false
                played = frame.playing
                heldPosition = frame.position
                return first ? nil : .trackChanged
            }
            guard frame.playing else {
                if playing {
                    playing = false
                    heldPosition = startBound.map { min(max(now - $0, frame.position), frame.position + 1) } ?? frame.position
                    startBound = nil
                    settled = false
                    return .playState(playing: false)
                }
                guard frame.position != lastPosition else { return nil }
                heldPosition = frame.position
                return .seeked
            }
            guard playing, let known = startBound else {
                playing = true
                startBound = bound
                settled = frame.position == 0 && lastPosition == 0 && !played
                played = true
                return .playState(playing: true)
            }
            let jump = bound - known
            if frame.position < lastPosition || jump > Self.stallSecs {
                startBound = bound
                settled = false
                return frame.position < lastPosition || jump > Self.seekEventSecs ? .seeked : nil
            }
            if jump < -(settled ? Self.settledEarlySlack : Self.stallSecs) {
                startBound = bound
                settled = false
                return jump < -Self.seekEventSecs ? .seeked : nil
            }
            if frame.position == lastPosition + 1, (0.7...1.4).contains(now - lastAt) { settled = true }
            startBound = min(known, bound)
            return nil
        }

        /// 系统会话报的这一首(`song`:`Frame.song(title:artist:)`)、在不在放、按它的锚点倒推的开播时刻(没有位置为 nil),该怎么用。
        public func reading(song systemSong: String, systemPlaying: Bool, systemStart: Double?, now: Double) -> Reading {
            guard systemSong == song, systemPlaying else { return .system }
            guard playing else { return .waiting(position: heldPosition) }
            guard let known = startBound, now - lastAt <= Self.staleSecs else { return .system }
            if let systemStart, systemStart <= known + Self.lateSlack,
               systemStart >= known - (settled ? Self.settledEarlySlack : Self.looseEarlySlack) {
                return .system
            }
            return .clock(position: max(0, now - known))
        }
    }

    /// 循环档 + 随机 → 播放模式,换算同 Kaset(单曲循环优先,其次随机)。
    public static func playbackMode(of frame: Frame) -> MusicPlaybackController.MusicPlaybackMode? {
        MusicPlaybackController.kasetPlaybackMode(shuffling: frame.shuffle, repeating: frame.repeatMode)
    }

    /// 换到某一档要发的命令,和发完应该读到的两项。语义同 Kaset:随机和循环互斥,「列表」「随机」只把单曲循环关掉,
    /// 列表循环开着就留着。随机只有切换命令,现在不是要的那样才发。纯函数,selftest 覆盖。
    public static func modeCommands(from frame: Frame, to target: MusicPlaybackController.MusicPlaybackMode)
        -> (commands: [String], shuffle: Bool, repeatMode: String) {
        let wantShuffle = target == .shuffle
        let wantRepeat: String
        switch target {
        case .list, .shuffle: wantRepeat = frame.repeatMode == "one" ? "off" : frame.repeatMode
        case .repeatAll: wantRepeat = "all"
        case .repeatOne: wantRepeat = "one"
        }
        var commands: [String] = []
        if frame.repeatMode != wantRepeat { commands.append(#"{"cmd":"repeat","value":"\#(wantRepeat)"}"#) }
        if frame.shuffle != wantShuffle { commands.append(#"{"cmd":"shuffle"}"#) }
        return (commands, wantShuffle, wantRepeat)
    }

    /// 设置页那一行的三种状态:没开、开了连不上(多半是 ytm-rs 没开着)、连着。
    public enum Link: Equatable, Sendable { case off, unreachable, connected }

    /// ytm-rs 存设置的文件;遥控接口开没开是其中 `remote_enabled` 那一格。
    static let settingsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ytm-rs/app.ron")

    /// 设置文件的原文里遥控接口是不是开着。它存盘比界面上拨开关晚,所以只拿来分「没开」和「开了连不上」。纯函数,selftest 覆盖。
    public static func enabled(inSettings text: String?) -> Bool {
        text?.contains(#""remote_enabled": "1""#) == true
    }

    /// 连不上时隔多久再试。
    public static let retrySecs: TimeInterval = 5
    /// 隔多久探一次连接还活着没有(它没在放时不推帧)。
    public static let pingSecs: TimeInterval = 20
    /// 发了命令等它推回新快照的上限。
    public static let writeWaitSecs: TimeInterval = 1.5

    private let state = NSCondition()
    /// 换模式一次只做一个:随机只有切换命令,两次同时按同一帧算会切两回。
    private let modeGate = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var opened = false
    private var lastAttempt: Date?
    private var lastPing: Date?
    private var clock = Clock()
    private var latest: Frame?
    private var lastVideo: (trackKey: String, videoID: String)?
    private var lastReading: String?
    private var lastReadingLogged: (song: String, at: Date)?
    private var loggedPodcast: String?
    private var settingsModified: Date?
    private var settingsEnabled = false
    private var onEvent: (@Sendable (Event) -> Void)?

    /// 有事件时叫谁(只留一个)。回调在后台队列上。
    public func setEventHandler(_ handler: (@Sendable (Event) -> Void)?) {
        state.lock()
        onEvent = handler
        state.unlock()
    }

    /// 每拍调:`wanted` = 该连着(设置认 ytm-rs、它开着、这条腿没被拔)。不该连时连着的断开。
    public func keepAlive(wanted: Bool) {
        state.lock()
        defer { state.unlock() }
        guard wanted, !SourceKnockout.isOut(.ytmRsRemote) else {
            if task != nil {
                task?.cancel(with: .goingAway, reason: nil)
                resetLocked()
            }
            return
        }
        let now = Date()
        if let task {
            guard opened, now.timeIntervalSince(lastPing ?? .distantPast) >= Self.pingSecs else { return }
            lastPing = now
            task.sendPing { [weak self] error in
                guard let self, error != nil else { return }
                self.dropped(task)
            }
            return
        }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < Self.retrySecs { return }
        lastAttempt = now
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: Self.endpoint)
        self.session = session
        self.task = task
        task.resume()
        receive(task)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                self.state.lock()
                let mine = task === self.task
                var event: Event?
                if mine, let frame = text.flatMap(Self.frame(from:)) {
                    event = self.clock.handle(frame, at: Date().timeIntervalSince1970)
                    self.latest = frame
                    self.state.broadcast()
                }
                let handler = self.onEvent
                self.state.unlock()
                guard mine else { return }
                if let event { handler?(event) }
                self.receive(task)
            case .failure:
                self.dropped(task)
            }
        }
    }

    private func dropped(_ task: URLSessionWebSocketTask) {
        state.lock()
        let mine = task === self.task
        let wasOpen = opened
        if mine { resetLocked() }
        state.unlock()
        if mine, wasOpen { logger.notice("ytm-rs remote: closed") }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        state.lock()
        let mine = webSocketTask === task
        if mine {
            opened = true
            lastPing = Date()
        }
        state.unlock()
        if mine { logger.notice("ytm-rs remote: connected") }
    }

    private func resetLocked() {
        task = nil
        session?.invalidateAndCancel()
        session = nil
        opened = false
        clock = Clock()
        latest = nil
        lastVideo = nil
        lastReading = nil
        lastReadingLogged = nil
        state.broadcast()
    }

    /// 最近一帧;没连上为 nil。
    public func frame() -> Frame? {
        state.lock()
        defer { state.unlock() }
        return latest
    }

    /// 系统会话这份该怎么用(`Clock.reading`),顺带记下这一首的 videoId(封面地址里有才有)。
    public func reading(trackKey: String, title: String?, artist: String?, playing: Bool, elapsed: Double?, capturedAt: Date?,
                        now: Date = Date()) -> Reading {
        state.lock()
        defer { state.unlock() }
        guard let frame = latest else { return .system }
        let song = Frame.song(title: title, artist: artist)
        if song == frame.song, let id = Self.videoID(fromCoverURL: frame.coverURL) {
            lastVideo = (trackKey, id)
        } else if lastVideo?.trackKey != trackKey {
            lastVideo = nil
        }
        let start = elapsed.map { (capturedAt ?? now).timeIntervalSince1970 - $0 }
        let reading = clock.reading(song: song, systemPlaying: playing, systemStart: start, now: now.timeIntervalSince1970)
        let label: String
        switch reading {
        case .system: label = "system"
        case .waiting: label = "waiting"
        case .clock: label = "clock"
        }
        if label != lastReading {
            lastReading = label
            // 倍速不是 1 时两种读数来回换,同一首 30 秒里只记一行。
            if lastReadingLogged?.song != song || now.timeIntervalSince(lastReadingLogged?.at ?? .distantPast) >= 30 {
                lastReadingLogged = (song, now)
                logger.notice("ytm-rs remote: position from \(label, privacy: .public)")
            }
        }
        return reading
    }

    /// 这一首(`trackKey`)的 videoId;封面地址里没有、或记的不是这一首时 nil。
    public func videoID(forTrackKey trackKey: String) -> String? {
        state.lock()
        defer { state.unlock() }
        return lastVideo?.trackKey == trackKey ? lastVideo?.videoID : nil
    }

    /// 这一首这一拍不当歌报:这一帧的封面带 videoId 的(视频、播客单集)按 YouTube Music 登记的类型认,播客单集和还没问出
    /// 结论的都不报(`KasetVideoKind`,问不成当不是)。没连上、不是同一首、封面里没有 videoId 的照常报。
    public func withholds(title: String?, artist: String?) -> Bool {
        state.lock()
        let frame = latest
        state.unlock()
        guard let frame, frame.song == Frame.song(title: title, artist: artist),
              let id = Self.videoID(fromCoverURL: frame.coverURL) else { return false }
        let verdict = KasetVideoKind.verdict(for: id)
        if verdict == .podcastEpisode {
            state.lock()
            let first = loggedPodcast != id
            loggedPodcast = id
            state.unlock()
            if first { logger.notice("ytm-rs remote: \(id, privacy: .public) is a podcast episode, not reported") }
        }
        return verdict != .notPodcast
    }

    public func liked() -> Bool? { frame()?.liked }

    /// 设成喜欢 / 不喜欢,等它推回的快照对上才算成。没登录时它不理这条命令,返回 false。会等到 `writeWaitSecs`,别在主线程调。
    public func setLiked(_ value: Bool) -> Bool {
        write([#"{"cmd":"like","value":\#(value)}"#]) { $0.liked == value }
    }

    public func playbackMode() -> MusicPlaybackController.PlaybackModeState? {
        guard let frame = frame(), let mode = Self.playbackMode(of: frame) else { return nil }
        return .init(mode: mode, options: .all)
    }

    public func setPlaybackMode(_ mode: MusicPlaybackController.MusicPlaybackMode) -> Bool {
        modeGate.lock()
        defer { modeGate.unlock() }
        guard let frame = frame() else { return false }
        let plan = Self.modeCommands(from: frame, to: mode)
        return write(plan.commands) { $0.shuffle == plan.shuffle && $0.repeatMode == plan.repeatMode }
    }

    /// 音量 0~100。
    public func volume() -> Int? {
        frame().map { Int(($0.volume * 100).rounded()) }
    }

    public func setVolume(_ percent: Int) -> Bool {
        let value = Double(max(0, min(100, percent))) / 100
        return write([#"{"cmd":"set_volume","value":\#(value)}"#]) { abs($0.volume - value) < 0.006 }
    }

    /// 发几条命令,等到最近一帧满足 `done`。已经满足就不发。
    private func write(_ commands: [String], until done: (Frame) -> Bool) -> Bool {
        state.lock()
        defer { state.unlock() }
        guard let task, opened, let frame = latest else { return false }
        if done(frame) { return true }
        for command in commands {
            task.send(.string(command)) { _ in }
        }
        let deadline = Date().addingTimeInterval(Self.writeWaitSecs)
        while task === self.task, let frame = latest, !done(frame) {
            guard state.wait(until: deadline) else { break }
        }
        return task === self.task && latest.map(done) == true
    }

    /// 设置页那一行画哪种状态。连着就是连着;没连上时看它设置文件里开没开(按修改时间缓存)。
    public func link() -> Link {
        let modified = (try? FileManager.default.attributesOfItem(atPath: Self.settingsURL.path))?[.modificationDate] as? Date
        state.lock()
        defer { state.unlock() }
        if opened { return .connected }
        if modified != settingsModified {
            settingsModified = modified
            settingsEnabled = modified != nil
                && Self.enabled(inSettings: FileIO.read(Self.settingsURL).flatMap { String(data: $0, encoding: .utf8) })
        }
        return settingsEnabled ? .unreachable : .off
    }

    /// 给 `debug/state` 看的现状。
    public var debugState: [String: Any] {
        state.lock()
        defer { state.unlock() }
        var out: [String: Any] = ["connected": opened]
        guard let frame = latest else { return out }
        out["title"] = frame.title
        out["artist"] = frame.artist
        out["playing"] = frame.playing
        out["liked"] = frame.liked
        out["repeat"] = frame.repeatMode
        out["shuffle"] = frame.shuffle
        out["volume"] = frame.volume
        out["position"] = frame.position
        out["settled"] = clock.settled
        if let bound = clock.startBound { out["startBound"] = bound }
        if let lastReading { out["reading"] = lastReading }
        if let id = Self.videoID(fromCoverURL: frame.coverURL) { out["videoID"] = id }
        return out
    }
}
