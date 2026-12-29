import Foundation

/// Plexamp Electron 那一代(4.13 及以前)按下一首时,系统会话不撤空、在放着直接换歌名,「进度 0」的锚点比声音早约 0.5 秒(先淡出旧歌);
/// 点播另一首会先把会话撤空,锚点反而晚约 0.4 秒。靠媒体事件流里换歌名之前有没有撤空过分开。见 02 章决策 465。
public enum PlexampSkipStart {
    /// 按下一首时锚点比声音早多少:咔哒文件对出声 0.514 / 0.523 秒。
    public static let leadSecs: Double = 0.5

    public struct State: Equatable, Sendable {
        public var identity: String?
        public var playing = false
        /// 在放着、会话没撤空就直接换过来的那一首。
        public var direct: String?
        public init() {}
    }

    /// 事件流来了一行之后的状态;`identity` 为 nil 是会话撤空或换了别的播放器。纯函数,selftest 覆盖。
    public static func next(_ state: State, identity: String?, playing: Bool) -> State {
        var out = state
        if identity != state.identity {
            out.direct = state.playing ? identity : nil
            out.identity = identity
        }
        out.playing = identity != nil && playing
        return out
    }

    public static func identity(title: String?, artist: String?, album: String?) -> String {
        [title ?? "", artist ?? "", album ?? ""].joined(separator: "\u{1F}")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func noteStreamLine(merged: [String: Any]) {
        let ours = merged["bundleIdentifier"] as? String == PlaybackPlayer.plexamp.bundleIdentifier
        let id = ours ? identity(title: merged["title"] as? String, artist: merged["artist"] as? String, album: merged["album"] as? String) : nil
        lock.withLock { state = next(state, identity: id, playing: merged["playing"] as? Bool == true) }
    }

    /// 这一首是不是在放着直接换过来的。事件流漏了那几行时答不是。
    static func isDirect(title: String?, artist: String?, album: String?) -> Bool {
        let id = identity(title: title, artist: artist, album: album)
        return lock.withLock { state.direct == id }
    }

    static func resetForTesting() { lock.withLock { state = State() } }
}
