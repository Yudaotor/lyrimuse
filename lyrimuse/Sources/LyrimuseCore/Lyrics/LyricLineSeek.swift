import Foundation

/// 按句跳(重听这句 / 上一句 / 下一句)跳到哪一句。纯函数,位置和闸在 `LocalPlaybackSource.seekLyricLine`。
/// 见 14 章决策 371。
public enum LyricLineSeek {
    public enum Command: Equatable, Sendable {
        case replay, previous, next
    }

    /// 屏上的一句。
    public struct Line: Equatable, Sendable {
        /// 开始时刻(歌词时间轴),选当前句用。
        public let startMs: Int
        /// 下一句开始之前就从屏上让开(间奏、提前亮出下一句、换成署名行)的时刻;一直停到下一句开始的为 nil。
        public let leavesAtMs: Int?
        /// 跳到这一句要发给播放器的位置(播放时间轴,已扣掉歌词偏移,可以是负的)。
        public let seekMs: Int
        /// 没有字的行(空行、只有符号的占位行):不当作一句,跳过。
        public let isBlank: Bool

        public init(startMs: Int, leavesAtMs: Int? = nil, seekMs: Int, isBlank: Bool = false) {
            self.startMs = startMs
            self.leavesAtMs = leavesAtMs
            self.seekMs = seekMs
            self.isBlank = isBlank
        }
    }

    /// 此刻在哪:第一句之前、正在第几句上、第几句已经让开而下一句还没开始。
    public enum Spot: Equatable, Sendable {
        case beforeFirst
        case on(Int)
        case after(Int)
    }

    /// 没跳成的原因;`sent` 是跳了。
    public enum Outcome: Equatable, Sendable {
        case sent
        case notPlaying, adBreak, unsupported, noLyrics
        /// 第一句之前按「重听这句」「上一句」。
        case beforeFirstLine
        /// 最后一句(或它之后)按「下一句」。
        case atLastLine
        /// 指令没发出去(系统媒体焦点被别的 App 占着),提示由 `MusicPlaybackController` 给。
        case withheld
    }

    /// 落点往句子里让这么一点(毫秒):播放器回报的位置常按浮点秒截断,正好落在起点上会读成早一毫秒、亮的是上一句。
    public static let landingSlackMs = 10

    /// 跳得到的句子,按时间升序:去掉没字的行(它前面那句到它开始时算已经让开);同一刻开始的只留最后一句
    /// (屏上亮的是它);曲长之外的、位置 0 时已经唱过去的跳不到,也去掉。
    public static func playable(_ lines: [Line], durationMs: Int?) -> [Line] {
        var out: [Line] = []
        for line in lines {
            if line.isBlank {
                guard let last = out.last, last.startMs < line.startMs else { continue }
                out[out.count - 1] = Line(startMs: last.startMs, leavesAtMs: min(last.leavesAtMs ?? .max, line.startMs),
                                          seekMs: last.seekMs)
                continue
            }
            if let last = out.last, last.startMs == line.startMs { out.removeLast() }
            out.append(line)
        }
        if let durationMs, durationMs > 0 { out.removeAll { $0.seekMs >= durationMs } }
        while out.count > 1, out[1].seekMs <= 0 { out.removeFirst() }
        return out
    }

    /// `posMs` 是歌词时间轴上的位置。
    public static func spot(in lines: [Line], atMs posMs: Int) -> Spot {
        guard let i = lines.lastIndex(where: { $0.startMs <= posMs }) else { return .beforeFirst }
        if let leaves = lines[i].leavesAtMs, posMs >= leaves { return .after(i) }
        return .on(i)
    }

    /// 要跳到的那一句的下标;没有可跳的为 nil(第一句之前重听 / 上一句,最后一句之后下一句)。
    /// 一句已经让开、下一句还没开始时,「上一句」就是刚唱完的那句。第一句上按「上一句」回到第一句开头。
    public static func target(_ command: Command, from spot: Spot, count: Int) -> Int? {
        guard count > 0 else { return nil }
        switch (command, spot) {
        case (.next, .beforeFirst): return 0
        case (_, .beforeFirst): return nil
        case let (.replay, .on(i)), let (.replay, .after(i)), let (.previous, .after(i)): return i
        case let (.previous, .on(i)): return max(0, i - 1)
        case let (.next, .on(i)), let (.next, .after(i)): return i + 1 < count ? i + 1 : nil
        }
    }

    /// 这一下的结论:发给播放器的位置,或者没跳成的原因。`recentLine` 是连着按时上次跳到的那一句(`RecentSeek.lineIndex`),
    /// 有它就从那一句数起,不看位置。
    public enum Resolution: Equatable, Sendable {
        case jump(toMs: Int)
        case refused(Outcome)
    }

    public static func resolve(_ command: Command, in lines: [Line], atMs posMs: Int, recentLine: Int?) -> Resolution {
        guard !lines.isEmpty else { return .refused(.noLyrics) }
        let from = recentLine.map(Spot.on) ?? spot(in: lines, atMs: posMs)
        guard let index = target(command, from: from, count: lines.count) else {
            return .refused(command == .next ? .atLastLine : .beforeFirstLine)
        }
        return .jump(toMs: seekPosition(of: index, in: lines))
    }

    /// 发给播放器的位置:往句子里让 `landingSlackMs`,不越过下一句的起点,也不早于 0。
    public static func seekPosition(of index: Int, in lines: [Line]) -> Int {
        let room = index + 1 < lines.count ? lines[index + 1].startMs - lines[index].startMs - 1 : landingSlackMs
        return max(0, lines[index].seekMs + min(landingSlackMs, max(0, room)))
    }
}

/// 上一次由 Lyrimuse 发出的跳转。连着按时接着它数,不看播放器回报的位置:位置更新要零点几秒,短句也可能一秒内就唱过去,
/// 按读数算会一直跳回同一句。
public struct RecentSeek: Equatable, Sendable {
    /// 隔多久以内算连着按。
    public static let chainWindow: TimeInterval = 1

    public let trackKey: String
    public let targetMs: Int
    public let at: Date

    public init(trackKey: String, targetMs: Int, at: Date) {
        self.trackKey = trackKey
        self.targetMs = targetMs
        self.at = at
    }

    private func chains(trackKey: String, now: Date) -> Bool {
        let gap = now.timeIntervalSince(at)
        return self.trackKey == trackKey && gap >= 0 && gap <= Self.chainWindow
    }

    /// 这一下从哪个播放位置算起:连着按时是上次的目标加上这段时间(`advancing` = 在放),否则就是读数。
    public func position(reportedMs: Int, trackKey: String, advancing: Bool, now: Date) -> Int {
        guard chains(trackKey: trackKey, now: now) else { return reportedMs }
        return targetMs + (advancing ? Int((now.timeIntervalSince(at) * 1000).rounded()) : 0)
    }

    /// 连着按、上次跳的就是某一句的开头时,给出那一句。
    public func lineIndex(in lines: [LyricLineSeek.Line], trackKey: String, now: Date) -> Int? {
        guard chains(trackKey: trackKey, now: now) else { return nil }
        return lines.indices.first { LyricLineSeek.seekPosition(of: $0, in: lines) == targetMs }
    }
}
