import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Spotube 报给系统会话的歌名、歌手要改的两处:
/// - 流媒体:YouTube 自动生成的频道把歌手报成「歌手 - Topic」,去掉这个后缀。
/// - 本机文件自然连播(内置 VLC 的 6.2 及以前):下一首出声了,会话里的歌名、歌手、专辑、时长还停在点播的那一首(它的界面和队列
///   文件也是),只有进度照常从头报。它放本机文件时只开着正在放的那一个,所以按开着的文件认(`follow`)。换成自带内核的版本会
///   自己换歌名,不按文件认;它「智能过渡」会提前打开下一首整个解一遍,开着的不一定是在放的。
/// 见 02 章决策 418、433。
public enum SpotubePlayerInfo {
    public static let bundleID = PlaybackPlayer.spotube.bundleIdentifier
    /// 6.x 的每夜构建,跟正式版同一套代码。
    public static let nightlyBundleID = "org.spotube.spotube.nightly"
    /// 5.x(Flutter,经 mpv 放音)。锚点比出声晚 0.02～0.2 秒,每次起播不一样,没有依据可纠正;换歌、本机文件自然连播时歌名都跟着换。
    /// 6.x 那些纠正都不能套上去。
    public static let legacyBundleID = "oss.krtirtho.spotube"

    /// 这份会话要不要按 6.x 纠正:`client` 是实际报会话的 bundle id(没记过为 nil,当本体)。纯函数,selftest 覆盖。
    public static func needsCorrection(bundleID: String?, client: String?) -> Bool {
        (bundleID == self.bundleID || bundleID == nightlyBundleID) && client != legacyBundleID
    }

    /// 同上,`client` 取最近一次记下的。
    public static func needsCorrection(bundleID: String?) -> Bool {
        needsCorrection(bundleID: bundleID, client: MediaControlClient.reportingClient(forBundleID: self.bundleID))
    }

    /// 6.x 的放音内核:6.2 及以前内置 VLC,6.3 起换成自带的。两种报的位置跟出声差得不一样(`SpotubeSessionAnchor`)。
    public enum AudioEngine: Equatable, Sendable {
        case vlc, builtIn
    }

    /// 看它的包里带没带 libvlc,不看版本号:每夜构建已经换了内核,版本号还写着 6.2.0。路径不知道时按新的算。
    /// 纯函数(文件在不在由调用方给),selftest 覆盖。
    public static func audioEngine(executablePath: String?, fileExists: (String) -> Bool) -> AudioEngine {
        guard let executablePath else { return .builtIn }
        let library = URL(fileURLWithPath: executablePath).deletingLastPathComponent().appendingPathComponent("lib/libvlc.dylib")
        return fileExists(library.path) ? .vlc : .builtIn
    }

    private static let engineLock = NSLock()
    nonisolated(unsafe) private static var knownEngine: (pid: pid_t, engine: AudioEngine)?

    /// 这个进程用的放音内核,同一个进程只看一次盘;`pid` 没有时自己找。
    public static func audioEngine(pid: Int?, bundleID: String?) -> AudioEngine {
        guard let pid = pid.flatMap({ pid_t(exactly: $0) }) ?? bundleID.flatMap(PlayerProcess.pid(exactBundleID:)) else { return .builtIn }
        engineLock.lock()
        defer { engineLock.unlock() }
        if let knownEngine, knownEngine.pid == pid { return knownEngine.engine }
        guard let path = ControlStripProcess.executablePath(of: pid) else { return .builtIn }
        let engine = audioEngine(executablePath: path, fileExists: FileManager.default.fileExists(atPath:))
        knownEngine = (pid, engine)
        return engine
    }

    /// 5.x 从专辑页、首页点播的歌整首不报时长,位置跟有时长时一样准,歌词按它走,进度条没有总长。
    /// 只认 5.x:6.x 量到的都报时长。`client` 同 `needsCorrection`。纯函数,selftest 覆盖。见 02 章决策 418。
    public static func keepsPositionWithoutDuration(bundleID: String?, client: String?, duration: Double?) -> Bool {
        bundleID == self.bundleID && client == legacyBundleID && duration == nil
    }

    /// 去掉歌手(几位用「, 」连着时每一位)末尾的「 - Topic」;不是 Spotube、没有这个后缀时为 nil。纯函数,selftest 覆盖。
    public static func artistWithoutTopic(bundleID: String?, artist: String?) -> String? {
        guard bundleID == self.bundleID, let artist else { return nil }
        let names = artist.components(separatedBy: ", ").map { name -> String in
            guard name.hasSuffix(topicSuffix) else { return name }
            return String(name.dropLast(topicSuffix.count)).trimmingCharacters(in: .whitespaces)
        }
        let joined = names.joined(separator: ", ")
        return joined == artist || names.contains(where: \.isEmpty) ? nil : joined
    }

    private static let topicSuffix = " - Topic"

    /// 会话报的那一首跟开着的文件对没对上,跨拍要记住的。
    public struct FollowState: Equatable, Sendable {
        /// 会话报的那一首(歌手、歌名)。
        public var key: String
        /// 这一首的文件从会话换到它以来开着过。
        public var settled = false
        /// 正在按哪个文件认(会话没跟着换时)。
        public var following: String?
        /// 开着的变成别的文件(`candidate`)是从什么时候开始的。
        public var candidate: String?
        public var candidateSince: Date?
        /// 正在认的那个文件(`following`)从什么时候起没开着、也没开着别的。
        public var closedSince: Date?
        public init(key: String) { self.key = key }
    }

    /// 会话换到这一首以来一直没开着过它的文件时,开着的别的文件要连着这么久才按它认:手动切歌时会话先换、文件约 0.3 秒后才换。
    /// 要比 `PlayerTitleSplit.retryInterval` 长:换歌那一拍没找到文件的,重找过一遍还对不上才算没跟着换。
    public static let unsettledSecs: TimeInterval = 2.2
    /// 开着的文件换了、会话的进度还是上一首末尾的,等新一份进度最多等这么久。
    public static let staleClockSecs: TimeInterval = 2
    /// 会话的进度不超过这么多才算已经是新一首的。
    public static let freshElapsedSecs: Double = 5

    /// 队列文件(`spotube_audio_player_queue.preferences_pb`,protobuf 包着一段 JSON)里当前这首是本机文件时它的路径;是流媒体、
    /// 认不出为 nil。引擎读同一份文件(`spotubequeue.go`)。纯函数,selftest 覆盖。
    public static func queuedLocalPath(_ data: Data) -> String? {
        guard let start = data.range(of: Data(#"{"entries""#.utf8))?.lowerBound, let end = data.lastIndex(of: UInt8(ascii: "}")), start < end,
              let queue = try? JSONSerialization.jsonObject(with: data[start...end]) as? [String: Any],
              let entries = queue["entries"] as? [[String: Any]], let index = queue["currentIndex"] as? Int, entries.indices.contains(index),
              entries[index]["type"] as? String == "local", let path = entries[index]["url"] as? String, path.hasPrefix("/") else { return nil }
        return path
    }

    /// 开着的音频文件里哪些算本机文件。缓存目录的一般是流媒体,不算;队列里当前这首就是缓存目录里的文件(`queued`:从「本地」里点开
    /// 缓存文件夹放的)时,同一个目录里的都算。纯函数,selftest 覆盖。
    public static func localOpen(_ open: [String], queued: String?, isCache: (String) -> Bool) -> [String] {
        func folder(_ path: String) -> String { URL(fileURLWithPath: path).deletingLastPathComponent().path }
        let cacheFolder = queued.flatMap { isCache($0) ? folder($0) : nil }
        return open.filter { !isCache($0) || folder($0) == cacheFolder }
    }

    /// 会话没跟着换时该按哪个文件认;会话报的就是在放的、认不准时 `path` 为 nil。`reportedOpen`:会话报的那一首的文件此刻开着;
    /// `open`:此刻开着的本机音频文件(`localOpen`),恰好一个才认。自带内核的只记会话那一首的文件开没开着,不按别的文件认。
    /// 认了的文件关掉满 `unsettledSecs` 就撤回会话报的:在放的本机文件一直开着,关了的只是提前解析下一首。纯函数,selftest 覆盖。
    public static func follow(key: String, reportedOpen: Bool, open: [String], elapsed: Double?, now: Date,
                              engine: AudioEngine, state: FollowState?) -> FollowState {
        var next = state?.key == key ? state! : FollowState(key: key)
        if reportedOpen {
            next = FollowState(key: key)
            next.settled = true
            return next
        }
        guard engine == .vlc else { return next }
        if next.following != nil, open.isEmpty {
            let since = next.closedSince ?? now
            next.closedSince = since
            if now.timeIntervalSince(since) >= unsettledSecs { next = FollowState(key: key) }
            return next
        }
        next.closedSince = nil
        // 两首之间那一瞬一个都没开着、或两个都开着:先照旧。
        guard open.count == 1, let path = open.first else {
            next.candidate = nil
            next.candidateSince = nil
            return next
        }
        if next.following == path { return next }
        if next.candidate != path {
            next.candidate = path
            next.candidateSince = now
        }
        let waited = now.timeIntervalSince(next.candidateSince ?? now)
        if next.settled || next.following != nil {
            guard (elapsed ?? 0) <= freshElapsedSecs || waited >= staleClockSecs else { return next }
        } else {
            guard waited >= unsettledSecs else { return next }
        }
        next.following = path
        next.candidate = nil
        next.candidateSince = nil
        return next
    }

    /// 按开着的文件认出来的身份:标签里的歌手按它报的写法把「;」隔开的几位换成「, 」连着;没写歌名的用文件名。纯函数,selftest 覆盖。
    public static func identity(path: String, tags: LocalAudioFileTags?) -> PlayerTitleSplit.FileIdentity {
        guard let tags, var found = PlayerTitleSplit.identity(from: tags) else {
            let base = PlayerTitleSplit.strippingAudioExtension(URL(fileURLWithPath: path).lastPathComponent)
            return PlayerTitleSplit.FileIdentity(artist: tags?.artist ?? "", title: base, album: tags?.album ?? "",
                                                 duration: tags?.duration)
        }
        found.artist = found.artist.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        return found
    }
}
