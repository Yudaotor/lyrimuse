import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "reamp-stream")

/// Reamp 2.x 放网络电台时系统会话跟 1.x 差两处:先放过本地歌的,会话里一直挂着那首歌的时长(1.x 放电台不带时长);换标题时进度
/// 不归零,从连上那一刻一直累计。这里在解码时换成 1.x 的样子——时长去掉、进度从这个标题第一次出现时起算,认流(`PlayerTitleSplit.isStream`)、
/// 拆标题、延迟线照旧用。
///
/// 认流:没有时长;或者标题是连接那一拍的「[connecting to host] 网址」,从这里起时长还是那个数、它又没开着本地媒体文件,就都是流。
/// 没看见连接那一拍的(Lyrimuse 半路启动、焦点被别家占着),在放、没开着本地媒体文件、标题末尾带台名那组括号或者进度已经超过时长,
/// 连着 `suspectSecs` 都是这样才算。见 02 章决策 442。
public enum ReampStreamSession {
    public struct State: Equatable, Sendable {
        public var inStream = false
        /// 放电台时会话里挂着的上一首歌的时长。
        public var leftover: Double?
        /// 当前标题和它第一次出现时的进度。
        public var title: String?
        public var base: Double = 0
        /// 看着像流的那个标题和第一次看到的时刻。
        public var suspect: String?
        public var suspectSince: Date?
        public init() {}
    }

    /// 会话报的一份读数。
    public struct Reading: Equatable, Sendable {
        public var title: String
        public var duration: Double?
        public var elapsed: Double?
        public var playing: Bool
        public init(title: String, duration: Double?, elapsed: Double?, playing: Bool) {
            self.title = title
            self.duration = duration
            self.elapsed = elapsed
            self.playing = playing
        }
    }

    /// 连接那一拍的标题开头(写死在 Reamp 里,不随界面语言变)。只认开头:本地文件的标签里也有带网址的。
    static let connectingPrefix = "[connecting to host] "
    public static let suspectSecs: TimeInterval = 2
    /// 进度超过时长这么多才算对不上。
    static let overrunSecs: Double = 2
    /// `PlayerTitleSplit.audioExtensions` 之外 Reamp 也能放的本地文件:视频和少见的音频。
    public static let otherMediaExtensions: Set<String> = [
        "mkv", "avi", "mov", "m4v", "webm", "wmv", "flv", "ts", "mpg", "mpeg", "ogv", "3gp",
        "caf", "m4r", "ac3", "eac3", "dts", "aa", "aax", "au", "snd", "w64", "tak", "ofr", "shn", "spx", "mid", "midi",
    ]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    /// 一份读数之后的状态。`openedLocalMedia`:它此刻开没开着本地媒体文件,读不到为 nil;只在要用时才问。纯函数,selftest 覆盖。
    public static func next(_ state: State, reading: Reading, now: Date, openedLocalMedia: () -> Bool?) -> State {
        var out = state
        out.suspect = nil
        out.suspectSince = nil
        if PlayerTitleSplit.isStream(duration: reading.duration) {
            out.inStream = true
            out.leftover = nil
        } else if let duration = reading.duration {
            if reading.title.hasPrefix(connectingPrefix) {
                out.inStream = true
                out.leftover = duration
            } else if state.inStream, let leftover = state.leftover, abs(leftover - duration) < 0.01 {
                out.inStream = openedLocalMedia() != true
            } else {
                out.inStream = false
                if looksLikeStream(reading, duration: duration), openedLocalMedia() == false {
                    out.suspect = reading.title
                    out.suspectSince = state.suspect == reading.title ? state.suspectSince : now
                    if let since = out.suspectSince, now.timeIntervalSince(since) >= suspectSecs {
                        out.inStream = true
                        out.leftover = duration
                    }
                }
            }
        }
        if reading.title != state.title {
            out.title = reading.title
            out.base = reading.elapsed ?? 0
        } else if let elapsed = reading.elapsed {
            out.base = min(state.base, elapsed)
        }
        return out
    }

    private static func looksLikeStream(_ reading: Reading, duration: Double) -> Bool {
        guard reading.playing else { return false }
        return PlayerTitleSplit.trailingParenthetical(reading.title) != nil || (reading.elapsed ?? 0) > duration + overrunSecs
    }

    /// 在放流时进度要减掉多少;不在放流为 0。
    static func offset(_ state: State) -> Double { state.inStream ? state.base : 0 }

    static func openedLocalMedia(pid: Int?) -> Bool? {
        guard let pid, pid > 0 else { return nil }
        let paths = ProcessOpenFiles.paths(pid: pid_t(pid))
        guard !paths.isEmpty else { return nil }
        return paths.contains(where: isLocalMedia)
    }

    /// 纯函数,selftest 覆盖。
    static func isLocalMedia(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return PlayerTitleSplit.audioExtensions.contains(ext) || otherMediaExtensions.contains(ext)
    }

    private static func note(_ reading: Reading, pid: Int?) -> State {
        lock.lock()
        defer { lock.unlock() }
        let before = state
        state = next(state, reading: reading, now: Date(), openedLocalMedia: { openedLocalMedia(pid: pid) })
        if state.inStream, let leftover = state.leftover, before.leftover != leftover || !before.inStream {
            logger.notice("reamp stream: ignoring leftover duration \(leftover, format: .fixed(precision: 0))s")
        }
        return state
    }

    /// stream watcher 每行调一次(`merged` 是合并之后的状态):连接那一拍可能短过轮询间隔。
    static func noteStreamLine(merged: [String: Any], playing: Bool?) {
        guard merged["bundleIdentifier"] as? String == PlaybackPlayer.reamp.bundleIdentifier else { return }
        _ = note(.init(title: merged["title"] as? String ?? "", duration: (merged["duration"] as? NSNumber)?.doubleValue,
                       elapsed: (merged["elapsedTime"] as? NSNumber)?.doubleValue, playing: playing == true),
                 pid: (merged["processIdentifier"] as? NSNumber)?.intValue)
    }

    /// 解码系统会话时调:该用的时长,和进度要减掉多少。不是 Reamp 的原样交回。
    public static func adapted(bundleID: String?, title: String?, duration: Double?, elapsed: Double?, playing: Bool?,
                               pid: Int?) -> (duration: Double?, offset: Double) {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier else { return (duration, 0) }
        let state = note(.init(title: title ?? "", duration: duration, elapsed: elapsed, playing: playing == true), pid: pid)
        return (state.inStream ? nil : duration, offset(state))
    }

    /// 焦点被别的 App 占着时按 bundle id 单问到的那份(helper 的 JSON):同一套换法。不是 Reamp、不在放流的原样交回。
    public static func adaptedPayload(_ data: Data) -> Data {
        guard data.range(of: Data(PlaybackPlayer.reamp.bundleIdentifier.utf8)) != nil,
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        let duration = (object["duration"] as? NSNumber)?.doubleValue
        let anchor = (object["anchorElapsedTime"] as? NSNumber)?.doubleValue
        let out = adapted(bundleID: object["bundleIdentifier"] as? String, title: object["title"] as? String, duration: duration,
                          elapsed: anchor, playing: object["playing"] as? Bool, pid: (object["processIdentifier"] as? NSNumber)?.intValue)
        guard out.duration != duration || out.offset != 0 else { return data }
        if out.duration == nil { object.removeValue(forKey: "duration") }
        for key in ["elapsedTime", "anchorElapsedTime"] {
            if let value = (object[key] as? NSNumber)?.doubleValue { object[key] = value - out.offset }
        }
        return SafeSerialization.jsonData(object) ?? data
    }

    /// 回放测试用。
    public static func reset() {
        lock.lock()
        state = State()
        lock.unlock()
    }
}
