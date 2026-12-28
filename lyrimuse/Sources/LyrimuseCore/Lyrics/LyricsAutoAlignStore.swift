import Foundation

/// 听声音对出来的歌词偏移,单独一层:不写进用户手调的那份(`LyricsOffsetStore`),不影响「已校准」名单,能单独清掉。
/// 见 02 章决策 455。
public struct LyricsAutoAlignment: Codable, Equatable, Sendable {
    /// 从播放位置 `fromMs` 起,歌词自己的偏移一共该是 `neededMs`(引擎口径,正数 = 歌词提前;不含「全部播放器」基准,那是耳机、
    /// 音响的延迟)。`atMs` 是在哪听出来的:MV 的偏移随位置变,换算时按那一处的算。
    public struct Segment: Codable, Equatable, Sendable {
        public var fromMs: Int
        public var atMs: Int
        public var neededMs: Int
        public init(fromMs: Int, atMs: Int, neededMs: Int) {
            self.fromMs = fromMs
            self.atMs = atMs
            self.neededMs = neededMs
        }
    }

    public enum State: String, Codable, Sendable {
        /// 挪过。
        case aligned
        /// 听过,本来就对得上。
        case fine
        /// 用户撤回、归零或者自己接着调了,别再自动听。
        case declined
    }

    public var state: State
    public var segments: [Segment]
    /// 得出结论时用户自己的那几档:单曲(电台上是电台那一档),和单独给这个播放器设的比「全部播放器」多出来的部分。
    public var manualMs: Int
    public var playerMs: Int

    public init(state: State, segments: [Segment] = [], manualMs: Int = 0, playerMs: Int = 0) {
        self.state = state
        self.segments = segments
        self.manualMs = manualMs
        self.playerMs = playerMs
    }

    /// 播放位置 `positionMs` 处这一层该加多少。`companionMs(at:)` 是此刻另外几份跟着歌词走的偏移(MV、空间音频、歌词自带)之和:
    /// 它们晚到或变了,总和仍是当初听出来的那个数。用户那两档是冻住的,之后再改照样看得见效果。
    public func offsetMs(atMs positionMs: Int, companionMs: (Int) -> Int) -> Int {
        guard state == .aligned, let segment = segments.last(where: { $0.fromMs <= positionMs }) ?? segments.first else { return 0 }
        return segment.neededMs - manualMs - playerMs - companionMs(segment.atMs)
    }
}

/// 键是 `LyricsOffsetStore.trackKey`(带歌词内容指纹,换一份歌词就不再套用)加录音:同一份歌词配 MV、配歌曲版差多少不一样,
/// 按时长分开存;电台按台。
@MainActor
public final class LyricsAutoAlignStore: ObservableObject {
    public static let shared = LyricsAutoAlignStore()
    public static let defaultsKey = "np:lyricsAutoAlignJSON"

    private let defaults: UserDefaults
    private var entries: [String: LyricsAutoAlignment]
    /// 有几首挪着(设置里显示、清除用)。
    @Published public private(set) var alignedCount = 0
    /// 这次运行里没听出来的次数,到两次就不再自动听。
    private var misses: [String: Int] = [:]
    private static let maximumMisses = 2

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.string(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: LyricsAutoAlignment].self, from: Data($0.utf8)) } ?? [:]
        alignedCount = entries.values.filter { $0.state == .aligned }.count
    }

    /// 还没有歌词、不知道时长时是空串,那时不存也不用。
    public nonisolated static func key(trackKey: String, stationHash: String?, durationSecs: Double?) -> String {
        guard !trackKey.isEmpty, !trackKey.hasSuffix("|") else { return "" }
        if let stationHash { return stationHash.isEmpty ? "" : trackKey + "|@" + stationHash }
        guard let durationSecs, durationSecs > 0, durationSecs < 86400 else { return "" }
        return trackKey + "|" + String(Int(durationSecs.rounded()))
    }

    /// 时长各处报的差一秒以内算同一份录音。
    private func storedKey(_ key: String) -> String? {
        if entries[key] != nil { return key }
        guard let bar = key.lastIndex(of: "|"), let secs = Int(key[key.index(after: bar)...]) else { return nil }
        let stem = key[...bar]
        return [secs - 1, secs + 1].map { stem + String($0) }.first { entries[$0] != nil }
    }

    public func alignment(forKey key: String) -> LyricsAutoAlignment? {
        guard !key.isEmpty, !entries.isEmpty else { return nil }
        return storedKey(key).flatMap { entries[$0] }
    }

    public func set(_ alignment: LyricsAutoAlignment?, forKey key: String) {
        guard !key.isEmpty else { return }
        let stored = storedKey(key) ?? key
        guard entries[stored] != alignment else { return }
        entries[stored] = alignment
        persist()
    }

    public func noteMiss(forKey key: String) { misses[key, default: 0] += 1 }

    /// 自动听那条不用再听这首了。
    public func isSettled(forKey key: String) -> Bool {
        alignment(forKey: key) != nil || misses[key, default: 0] >= Self.maximumMisses
    }

    /// 清掉全部听出来的值,撤回过的记号也一起清。
    public func removeAll() {
        entries = [:]
        misses = [:]
        persist()
    }

    private func persist() {
        let count = entries.values.filter { $0.state == .aligned }.count
        if count != alignedCount { alignedCount = count }
        guard !entries.isEmpty else { return defaults.removeObject(forKey: Self.defaultsKey) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.defaultsKey)
    }
}
