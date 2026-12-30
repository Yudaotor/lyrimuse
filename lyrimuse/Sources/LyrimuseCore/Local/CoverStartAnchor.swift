import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "cover-start-anchor")

/// foobar2000、MyGo Music 新起一首有封面的歌时报两份开播锚点:第一份准,没有封面(foobar2000 挂的是光盘占位图);约 0.54 秒后挂上
/// 真封面再报一份,位置不变、时刻换成那一刻,晚这么多。两份都见到时后一份按重发忽略;只见到后一份(媒体事件流漏了换歌那几行,或者
/// 连着换歌时系统把前一份并掉了),整首就慢这么多,这里把它的时刻往前挪 `leadSecs`。
/// 认法:换到这一首之后只见过一份开播锚点,它已经打下 `settleSecs` 以上(后一份该来早来了),这一份又带着真封面。没有封面的歌只有
/// 准的那一份,靠封面分开。见 02 章决策 465。
public enum CoverStartAnchor {
    /// 后一份比前一份晚多少:foobar2000 实测 0.533~0.549 秒。
    public static let leadSecs: Double = 0.54
    /// 锚点打下多久之后还只有这一份,才去看封面。
    public static let settleSecs: Double = 0.7
    /// 开播锚点的位置不超过这么多。
    public static let maxElapsedSecs: Double = 0.3
    /// 问封面没问到(时刻对不上、超时)最多再问几次。
    static let maxAsks = 3

    static let players: Set<String> = [
        PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.mygoMusic.bundleIdentifier,
    ]

    public struct State: Equatable, Sendable {
        public var identity: String?
        /// 换到这一首之后第一份开播锚点报的时刻(1970 年起的秒数)。
        public var startAt: Double?
        /// 之后又来过别的锚点,或者停过。
        public var followed = false
        /// 这一份带没带真封面;没问到为 nil。
        public var cover: Bool?
        public var asks = 0
        public init(identity: String? = nil, startAt: Double? = nil) {
            self.identity = identity
            self.startAt = startAt
        }
    }

    /// 来了一份锚点(事件流一行或轮询一次)之后的状态。头一次见到的曲目不算换歌:分不出它是刚开播还是早就在放。纯函数,selftest 覆盖。
    public static func next(_ state: State, identity: String, moving: Bool, elapsed: Double?, at: Double?) -> State {
        guard state.identity == identity else {
            let starts = state.identity != nil && moving && (elapsed.map { $0 >= 0 && $0 <= maxElapsedSecs } ?? false)
            var new = State(identity: identity, startAt: starts ? at : nil)
            new.followed = !starts
            return new
        }
        guard let start = state.startAt, !state.followed else { return state }
        if moving, let at, MediaControlMicros.sameSeconds(at, start) { return state }
        var out = state
        out.followed = true
        return out
    }

    /// 要不要去问这一份带没带封面。纯函数,selftest 覆盖。
    public static func needsCover(_ state: State, at: Double?, now: Double) -> Bool {
        guard let start = state.startAt, !state.followed, state.cover == nil, state.asks < maxAsks,
              let at, MediaControlMicros.sameSeconds(at, start) else { return false }
        return now - start >= settleSecs
    }

    /// 这一份是晚的那份就交回挪过的时刻,不是为 nil。纯函数,selftest 覆盖。
    public static func movedStart(_ state: State, at: Double?) -> Double? {
        guard let start = state.startAt, !state.followed, state.cover == true,
              let at, MediaControlMicros.sameSeconds(at, start) else { return nil }
        return start - leadSecs
    }

    /// 问当前这一份带没带真封面;selftest 换成假的,用完放回。
    nonisolated(unsafe) static var coverProbe: (String, Double) -> Bool? = MediaControlClient.sessionHasRealCover

    private static let lock = NSLock()
    nonisolated(unsafe) private static var states: [String: State] = [:]

    private static func note(bundleID: String, identity: String, moving: Bool, elapsed: Double?, at: Double?) -> State {
        lock.lock()
        defer { lock.unlock() }
        let out = next(states[bundleID] ?? State(), identity: identity, moving: moving, elapsed: elapsed, at: at)
        states[bundleID] = out
        return out
    }

    /// stream watcher 每行调一次(`merged` 是合并之后的状态)。
    static func noteStreamLine(merged: [String: Any]) {
        guard let bundleID = merged["bundleIdentifier"] as? String, players.contains(bundleID),
              let title = merged["title"] as? String, !title.isEmpty else { return }
        _ = note(bundleID: bundleID, identity: identity(title: title, artist: merged["artist"] as? String, album: merged["album"] as? String),
                 moving: merged["playing"] as? Bool == true && (merged["playbackRate"] as? NSNumber)?.doubleValue != 0,
                 elapsed: (merged["elapsedTime"] as? NSNumber)?.doubleValue,
                 at: (merged["timestamp"] as? String).flatMap(MyGoSessionAnchor.seconds))
    }

    static func identity(title: String?, artist: String?, album: String?) -> String {
        [title ?? "", artist ?? "", album ?? ""].joined(separator: "|")
    }

    /// 解码系统会话时调:这两家之外原样交回。`hasCover` 问这个时刻的那一份带没带真封面。
    static func shifted(bundleID: String?, title: String?, artist: String?, album: String?, playing: Bool?, elapsed: Double?,
                        timestamp: String?, rate: Double?, now: Date = Date(),
                        hasCover: ((String, Double) -> Bool?)? = nil) -> String? {
        guard let bundleID, players.contains(bundleID), let title, !title.isEmpty else { return timestamp }
        let at = timestamp.flatMap(MyGoSessionAnchor.seconds)
        let key = identity(title: title, artist: artist, album: album)
        var state = note(bundleID: bundleID, identity: key, moving: playing == true && rate != 0, elapsed: elapsed, at: at)
        if needsCover(state, at: at, now: now.timeIntervalSince1970), let at {
            // 问封面不占着锁;问的这会儿事件流可能报来了后一份,按问完之后的状态算。
            let cover = (hasCover ?? coverProbe)(bundleID, at)
            lock.lock()
            if var current = states[bundleID], current.identity == key, current.startAt == state.startAt {
                current.asks += 1
                current.cover = current.cover ?? cover
                states[bundleID] = current
                state = current
            }
            lock.unlock()
            if cover == true, !state.followed {
                logger.notice("start anchor came with cover art, only one seen: moved back \(leadSecs, format: .fixed(precision: 2)) player=\(bundleID, privacy: .public)")
            }
        }
        guard let moved = movedStart(state, at: at) else { return timestamp }
        return MediaControlMicros.timestampString(moved * 1_000_000) ?? timestamp
    }

    /// 正在放的这一首的开播锚点是不是往前挪过的。
    static func isMoved(bundleID: String?) -> Bool {
        guard let bundleID, players.contains(bundleID) else { return false }
        lock.lock()
        defer { lock.unlock() }
        return states[bundleID].map { movedStart($0, at: $0.startAt) != nil } ?? false
    }

    static func resetForTesting() {
        lock.lock()
        states = [:]
        lock.unlock()
    }
}
