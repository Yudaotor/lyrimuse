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

    /// 从播放位置 `fromMs` 起这一层加多少。
    public struct Step: Equatable, Sendable {
        public let fromMs: Int
        public let offsetMs: Int
        public init(fromMs: Int, offsetMs: Int) {
            self.fromMs = fromMs
            self.offsetMs = offsetMs
        }
    }

    /// 每一段各加多少,跟 `offsetMs(atMs:companionMs:)` 同一个算法。
    public func steps(companionMs: (Int) -> Int) -> [Step] {
        guard state == .aligned else { return [] }
        return segments.map { Step(fromMs: $0.fromMs, offsetMs: $0.neededMs - manualMs - playerMs - companionMs($0.atMs)) }
    }

    /// 在 `new.atMs` 处听出 `new.neededMs`,从 `new.fromMs` 起换成它,给出新的分段(按起点升序)。
    /// 在它后面听出来过的段是证实过的,不动:它管到下一段为止,那一段原来连它这一处也管着的,改从当初听出来的地方起。
    /// 它是最早的一段时管到歌头。
    public static func inserting(_ new: Segment, into old: [Segment]) -> [Segment] {
        let later = old.filter { $0.atMs > new.atMs }.map { segment -> Segment in
            var kept = segment
            if kept.fromMs <= new.atMs { kept.fromMs = kept.atMs }
            return kept
        }
        let earlier = old.filter { $0.atMs <= new.atMs && $0.fromMs < new.fromMs }
        var middle = new
        if earlier.isEmpty, !old.isEmpty { middle.fromMs = 0 }
        return earlier + [middle] + later
    }
}

/// 键是 `LyricsOffsetStore.trackKey`(带歌词内容指纹,换一份歌词就不再套用)加录音:同一份歌词配 MV、配歌曲版差多少不一样,
/// 按时长分开存;电台按台。
@MainActor
public final class LyricsAutoAlignStore: ObservableObject {
    public static let shared = LyricsAutoAlignStore(defaults: storage)
    private static var storage = UserDefaults.standard
    /// **只给 selftest 用**:`shared` 换到一份内存里的偏好,要在头一次用它之前调。
    public static func redirectForTesting(to defaults: UserDefaults) { storage = defaults }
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
    private nonisolated static func nearbyKeys(_ key: String) -> [String] {
        guard let bar = key.lastIndex(of: "|"), let secs = Int(key[key.index(after: bar)...]) else { return [] }
        let stem = key[...bar]
        return [secs - 1, secs + 1].map { stem + String($0) }
    }

    /// 两个键是不是同一份歌词配同一份录音。播放器报的时长在半秒附近抖动时,按整秒取的键会来回变。
    public nonisolated static func isSameRecording(_ a: String, _ b: String) -> Bool {
        a == b || nearbyKeys(a).contains(b)
    }

    private func storedKey(_ key: String) -> String? {
        entries[key] != nil ? key : Self.nearbyKeys(key).first { entries[$0] != nil }
    }

    public var isEmpty: Bool { entries.isEmpty }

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
        alignment(forKey: key) != nil || ([key] + Self.nearbyKeys(key)).reduce(0) { $0 + misses[$1, default: 0] } >= Self.maximumMisses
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
