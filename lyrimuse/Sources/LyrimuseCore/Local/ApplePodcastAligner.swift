import Foundation
import os
import LyrimuseCoreBase

/// 给「播客」正在放的这一集算文字稿和播放位置的对应(`PodcastTimeline`)。引擎把指纹和整份音频克隆到缓存目录
/// (`lyrimuse-engine/applepodcastsmaterials.go`),这里在低优先级后台队列上算一次,算完删掉音频。
/// 只在正放着、有地方在看歌词时开始;算过的按单集记在内存里,重放不再算。见 02 章决策 453。
public final class ApplePodcastAligner: @unchecked Sendable {
    public static let shared = ApplePodcastAligner()

    /// 一集的这一次播放。插的广告变了,整集长度跟着变。
    struct Key: Hashable, Sendable {
        let episode: String
        let tenths: Int

        init(episode: String, duration: Double) {
            self.episode = episode
            tenths = Int((duration * 10).rounded())
        }

        /// 是不是同一次播放。会话每次报的长度会差零点几秒,差出一个广告位至少几秒。
        func isSamePlay(as other: Key) -> Bool { episode == other.episode && abs(tenths - other.tenths) <= 5 }
    }

    enum Outcome: Equatable, Sendable {
        case timeline(PodcastTimeline)
        /// 材料齐了也算不出来,这一次播放不再试。
        case failed
    }

    /// 引擎给的两份材料,缓存目录里的文件名。
    struct Material: Equatable, Sendable {
        let signature: String
        let audio: String
        /// 引擎确定音频就是这一集的,不是猜的。
        var exact = false
    }

    /// 文字稿这一拍怎么显示。
    enum Display: Equatable, Sendable {
        case hidden
        case original
        case moved(PodcastTimeline)
    }

    /// 音频跟会话报的整集长度差在这以内,算是同一份。从中间接着放时会话的总长是按字节估的,能差出几秒:确定是这一集的
    /// 放宽,只挡换过广告的旧文件(一个广告位一般至少十几秒);猜的那份要严。
    static func audioSlack(exact: Bool) -> Double { exact ? 10 : 2 }
    /// 会话长度跟文字稿那份原版音频差在这以内,当作没插广告。
    static let sameLength = 1.0
    public static let materialsDirectoryName = "podcast-align"
    private static let remembered = 20

    private struct State {
        var watched = false
        var outcomes: [(key: Key, outcome: Outcome)] = []
        var running: Key?
        var generation = 0
        var sink: (@Sendable () -> Void)?
        var directory: URL?
    }

    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())
    /// 单测停住它来造「排着队就换了集」。
    let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.podcast-align", qos: .utility)
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "podcast-align")

    init() {}

    /// 有没有地方在看歌词;由 App 侧的 `LyricsAudience` 告知。
    public func setWatched(_ watched: Bool) {
        let sink = state.withLock { s -> (@Sendable () -> Void)? in
            let turnedOn = watched && !s.watched
            s.watched = watched
            return turnedOn ? s.sink : nil
        }
        sink?()
    }

    /// 算出来、或开始有人看时调,轮询据此马上补一拍。
    func setSink(_ sink: (@Sendable () -> Void)?) { state.withLock { $0.sink = sink } }

    /// 单测把材料目录指到临时目录。
    func useDirectory(_ url: URL?) { state.withLock { $0.directory = url } }

    func outcome(_ key: Key) -> Outcome? {
        state.withLock { s in s.outcomes.last { $0.key.isSamePlay(as: key) }?.outcome }
    }

    /// 该不该向引擎要这一集的材料。
    func wantsMaterial(_ key: Key, playing: Bool) -> Bool {
        state.withLock { s in playing && s.watched && s.running?.isSamePlay(as: key) != true && !s.outcomes.contains { $0.key.isSamePlay(as: key) } }
    }

    /// 怎么显示(纯函数)。算出来的按对应挪;还没算、算不出来时,会话长度跟文字稿那份原版音频一样长才照原样显示,
    /// 不然时间多半是错的,不显示。
    static func display(outcome: Outcome?, sessionDuration: Double?, transcriptDuration: Double?) -> Display {
        if case .timeline(let timeline) = outcome { return .moved(timeline) }
        guard let sessionDuration, let transcriptDuration, abs(sessionDuration - transcriptDuration) <= sameLength else { return .hidden }
        return .original
    }

    /// 材料已经在本机就开始算,返回有没有开始。同时只算一集;换了集,前一集停下。
    @discardableResult
    func start(_ key: Key, material: Material) -> Bool {
        let directory = state.withLock { $0.directory } ?? LyrimusePaths.cachesDir.appendingPathComponent(Self.materialsDirectoryName)
        let signature = directory.appendingPathComponent(material.signature), audio = directory.appendingPathComponent(material.audio)
        guard FileIO.fileStat(signature) != nil, FileIO.fileStat(audio) != nil else { return false }
        let generation = state.withLock { s -> Int? in
            guard s.running?.isSamePlay(as: key) != true else { return nil }
            s.running = key
            s.generation += 1
            return s.generation
        }
        guard let generation else { return true }
        queue.async { [self] in
            let began = ProcessInfo.processInfo.systemUptime
            let result = Swift.Result {
                try PodcastSignatureMatcher.run(signature: signature, audio: audio, sessionDuration: Double(key.tenths) / 10,
                                                slack: Self.audioSlack(exact: material.exact),
                                                isCancelled: { self.state.withLock { $0.generation != generation } })
            }
            // 同一集换了长度重新排上的那一次还要用,留给它删。
            if state.withLock({ $0.generation == generation || $0.running?.episode != key.episode }) {
                FileIO.remove(audio)
            }
            finish(key, generation: generation, result: result, seconds: ProcessInfo.processInfo.systemUptime - began)
        }
        return true
    }

    /// 收尾。已经被别的一集顶替的那一次不碰正在算的状态。
    func finish(_ key: Key, generation: Int, result: Swift.Result<PodcastSignatureMatcher.Result, any Error>, seconds: Double) {
        let outcome: Outcome?
        switch result {
        case .success(let r):
            let usable = r.timeline.isUsable
            outcome = usable ? .timeline(r.timeline) : .failed
            let shifts = r.timeline.segments.map { String(format: "%.0f-%.0f:%+.2f", $0.start, $0.end, $0.shift) }.joined(separator: " ")
            logger.notice("podcast align: episode=\(key.episode, privacy: .public) usable=\(usable, privacy: .public) windows=\(r.windows, privacy: .public) seconds=\(seconds, format: .fixed(precision: 1), privacy: .public) segments=\(shifts, privacy: .public)")
        case .failure(let error):
            // 拿错了音频、文件已经不在、被换集打断、比对没回来的,下次还能再算。
            let retryable: [PodcastSignatureMatcher.Failure] = [.otherAudio, .missing, .cancelled, .stuck]
            outcome = (error as? PodcastSignatureMatcher.Failure).map(retryable.contains) == true ? nil : .failed
            logger.notice("podcast align: episode=\(key.episode, privacy: .public) not computed: \(String(describing: error), privacy: .public)")
        }
        let sink = state.withLock { s -> (@Sendable () -> Void)? in
            guard s.generation == generation else { return nil }
            s.running = nil
            return outcome == nil ? nil : s.sink
        }
        if let outcome { record(outcome, for: key) }
        sink?()
    }

    func record(_ outcome: Outcome, for key: Key) {
        state.withLock { s in
            s.outcomes.removeAll { $0.key.isSamePlay(as: key) }
            s.outcomes.append((key, outcome))
            if s.outcomes.count > Self.remembered { s.outcomes.removeFirst() }
        }
    }
}
