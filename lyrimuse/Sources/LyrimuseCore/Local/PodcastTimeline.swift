import Foundation

/// 「播客」一集里播放位置和文字稿时间的对应。文字稿的时间轴是原版音频的,插了动态广告的单集放出来的声音跟它不一样长:
/// 一集分成几段,每段差一个固定的秒数,可正可负。段与段之间是文字稿里没有的广告;文字稿里有、放出来没有的,不落在任何一段。
/// 纯值类型,量窗的那一步由调用方给(`PodcastSignatureMatcher`)。见 02 章决策 453。
public struct PodcastTimeline: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        /// 播放位置(秒)。
        public var start: Double
        public var end: Double
        /// 播放位置比文字稿时间多出多少秒。
        public var shift: Double

        public init(start: Double, end: Double, shift: Double) {
            self.start = start
            self.end = end
            self.shift = shift
        }

        var transcriptStart: Double { start - shift }
        var transcriptEnd: Double { end - shift }
    }

    public let segments: [Segment]
    /// 整集放出来多长(秒)。
    public let duration: Double

    public init(segments: [Segment], duration: Double) {
        self.segments = segments
        self.duration = duration
    }

    /// 量的网格;两头都对上、差值又一样的,中间那格不用量。
    static let step = 8.0
    /// 两窗的差值在这以内算同一段。
    static let sameShift = 0.15
    /// 换一次差值扣几窗。单独一窗的假匹配不划算,两窗起才成一段。
    static let switchCost = 1.5
    /// 同一段中间空出这么久对不上,算一条跟原来等长的广告。节目里重复用的片花会对到另一处去,空出十几秒,不算。
    static let holeSeconds = 20.0
    /// 相邻两段在文字稿里隔得比这近,中间没有别的内容,取中点接上。
    static let seamSeconds = 3.0
    /// 一窗里有这么多秒是节目就对得上,段的边界据此从最后对上的那一窗往外推。
    static let matchableSeconds = 2.0
    /// 片头、片尾几秒对不上(淡入淡出、音乐),离头尾不到这么久时延过去。
    static let edgeSeconds = 16.0
    /// 差这么一点当没差。
    static let noShift = 0.1
    /// 对上的段加起来不到整集的这么多,算没算出来。
    static let minimumCoverage = 0.5

    struct Point: Equatable {
        var time: Double
        var shift: Double
        var slot: Int
    }

    /// 整集量一遍、分好段。`probe` 量从这个播放位置起的一窗,返回播放位置比文字稿多出多少秒,对不上为 nil;它抛错就整个不算。
    public static func solve(duration: Double, window: Double, probe: (Double) throws -> Double?) rethrows -> PodcastTimeline {
        let last = duration - window
        guard last > 0 else { return PodcastTimeline(segments: [], duration: duration) }
        var times = (0...Int(last / step)).map { Double($0) * step }
        if last - times[times.count - 1] > 1 { times.append(last) }

        var shifts = [Double?](repeating: nil, count: times.count)
        for i in stride(from: 0, to: times.count, by: 2) { shifts[i] = try probe(times[i]) }
        for i in stride(from: 1, to: times.count, by: 2) {
            if i + 1 < times.count, let a = shifts[i - 1], let b = shifts[i + 1], abs(a - b) <= sameShift {
                shifts[i] = a
            } else {
                shifts[i] = try probe(times[i])
            }
        }

        let points = times.indices.compactMap { i in shifts[i].map { Point(time: times[i], shift: $0, slot: i) } }
        var segments: [Segment] = []
        for run in runs(points) {
            let shift = median(run.map(\.shift))
            func matches(_ t: Double) throws -> Bool { try probe(t).map { abs($0 - shift) <= sameShift } ?? false }
            /// 从对得上的 `hit` 往对不上的 `miss` 收到一秒内,返回最靠外的那个对得上的窗。
            func edge(hit: Double, miss: Double) throws -> Double {
                var hit = hit, miss = miss
                while abs(hit - miss) > 1 {
                    let mid = (hit + miss) / 2
                    if try matches(mid) { hit = mid } else { miss = mid }
                }
                return hit
            }
            func starts(_ p: Point) throws -> Double {
                p.slot == 0 ? 0 : try edge(hit: p.time, miss: times[p.slot - 1]) + window - matchableSeconds
            }
            func ends(_ p: Point) throws -> Double {
                p.slot == times.count - 1 ? duration : try edge(hit: p.time, miss: times[p.slot + 1]) + matchableSeconds
            }
            var start = try starts(run[0])
            for (a, b) in zip(run, run.dropFirst()) where b.slot > a.slot + 1 {
                let holeStart = try ends(a), holeEnd = try starts(b)
                guard holeEnd - holeStart >= holeSeconds else { continue }
                segments.append(Segment(start: start, end: holeStart, shift: shift))
                start = holeEnd
            }
            segments.append(Segment(start: start, end: try ends(run[run.count - 1]), shift: shift))
        }
        return PodcastTimeline(segments: joined(segments, duration: duration), duration: duration)
    }

    /// 从对上的窗里挑出一条播放位置、文字稿时间都递增的链,按差值分成几串。同一条广告在一集里放两遍会对到几千秒外,
    /// 跟前后都接不上,在这里去掉。
    static func runs(_ points: [Point]) -> [[Point]] {
        guard !points.isEmpty else { return [] }
        var score = [Double](repeating: 1 - switchCost, count: points.count)
        var previous = [Int](repeating: -1, count: points.count)
        for i in points.indices {
            for j in 0..<i {
                let same = abs(points[i].shift - points[j].shift) <= sameShift
                guard same || points[i].time - points[i].shift > points[j].time - points[j].shift else { continue }
                let s = score[j] + 1 - (same ? 0 : switchCost)
                if s > score[i] { score[i] = s; previous[i] = j }
            }
        }
        guard var at = score.indices.max(by: { score[$0] < score[$1] }), score[at] > 0 else { return [] }
        var chain = [points[at]]
        while previous[at] >= 0 {
            at = previous[at]
            chain.append(points[at])
        }
        chain.reverse()
        var out: [[Point]] = []
        for p in chain {
            if let last = out.last?.last, abs(last.shift - p.shift) <= sameShift { out[out.count - 1].append(p) } else { out.append([p]) }
        }
        return out
    }

    private static func joined(_ raw: [Segment], duration: Double) -> [Segment] {
        var s = raw
        for i in s.indices where abs(s[i].shift) < noShift { s[i].shift = 0 }
        if let first = s.first, first.start > 0, first.transcriptStart < (first.shift == 0 ? edgeSeconds : seamSeconds) {
            s[0].start = max(0, first.shift)
        }
        if let last = s.last, duration - last.end < edgeSeconds { s[s.count - 1].end = duration }
        for i in s.indices.dropLast() where s[i + 1].transcriptStart - s[i].transcriptEnd < seamSeconds {
            let seam = (s[i + 1].transcriptStart + s[i].transcriptEnd) / 2
            s[i].end = seam + s[i].shift
            s[i + 1].start = seam + s[i + 1].shift
        }
        return s
    }

    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// 对上的够不够多,够才拿来显示。
    public var isUsable: Bool {
        segments.reduce(0) { $0 + $1.end - $1.start } >= duration * Self.minimumCoverage
    }

    /// 文字稿里的时刻放在播放位置的哪一段;这一刻没有放出来的为 nil。
    func segment(atTranscript time: Double) -> Int? {
        segments.firstIndex { $0.transcriptStart <= time && time < $0.transcriptEnd }
    }

    /// 逐行、逐字两份一起挪到播放位置。一行按中点算在哪一段;不在任何一段的是没放出来的广告,去掉。
    /// 段后接着文字稿里没有的广告时补一行空的时间,上一句到那里为止。
    public func moved(_ t: ApplePodcastTranscripts.Transcript) -> ApplePodcastTranscripts.Transcript {
        var lengths: [Int: Int] = [:]
        let yrc = Self.lines(t.yrc).filter { line in
            guard let (start, length) = Self.yrcHead(line) else { return true }
            lengths[start / 10] = length
            return segment(atTranscript: Double(start + length / 2) / 1000) != nil
        }
        let lrc = Self.lines(t.lrc)
        let starts = lrc.map(Self.lrcHead)
        var out: [String] = []
        var current: (segment: Int, end: Double)?
        /// 补了没有。
        @discardableResult
        func closeSegment(before next: Int?) -> Bool {
            guard let c = current, next != c.segment else { return false }
            let end = max(segments[c.segment].end, c.end)
            let following = next ?? c.segment + 1
            let resumes = following < segments.count ? segments[following].start : duration
            guard resumes - end >= Self.seamSeconds else { return false }
            out.append(Self.lrcTime(end))
            return true
        }
        /// 这一行放多久(秒):有逐字的照它,没有的到下一行为止。
        func lineLength(at i: Int, start: Int) -> Double {
            for near in [start, start - 1, start + 1] {
                if let ms = lengths[near] { return Double(ms) / 1000 }
            }
            for case let next? in starts[(i + 1)...] { return min(5, Double(next - start) / 100) }
            return 0
        }
        for (i, line) in lrc.enumerated() {
            guard let start = starts[i] else {
                out.append(String(line))
                continue
            }
            let length = lineLength(at: i, start: start)
            let from = Double(start) / 100
            guard let index = segment(atTranscript: from + length / 2) else { continue }
            closeSegment(before: index)
            let shift = segments[index].shift
            current = (index, from + length + shift)
            out.append(shift == 0 ? String(line) : TranscriptShift.lrc(String(line)) { _ in shift })
        }
        // 末尾的空行留在最后,补的那行放在它前面。
        let tail = out.last == "" ? out.removeLast() : nil
        let silentTail = closeSegment(before: nil)
        if let tail { out.append(tail) }
        let movedYRC = yrc.map { line -> String in
            guard let (start, length) = Self.yrcHead(line),
                  let index = segment(atTranscript: Double(start + length / 2) / 1000), segments[index].shift != 0 else { return String(line) }
            return TranscriptShift.yrc(String(line)) { _ in segments[index].shift }
        }
        return .init(episode: t.episode, lrc: out.joined(separator: "\n"), yrc: movedYRC.joined(separator: "\n"),
                     originalDuration: t.originalDuration, end: t.end,
                     silentUntilMs: silentTail ? Int((duration * 1000).rounded()) : nil)
    }

    private static func lines(_ text: String) -> [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

    /// 逐字行头 `[起,长]`(毫秒)。
    private static func yrcHead(_ line: Substring) -> (start: Int, length: Int)? {
        guard line.first == "[", let close = line.firstIndex(of: "]") else { return nil }
        let f = line[line.index(after: line.startIndex)..<close].split(separator: ",")
        guard f.count == 2, let start = Int(f[0]), let length = Int(f[1]) else { return nil }
        return (start, length)
    }

    /// 行头 `[分:秒.百分秒]`,换成百分秒。
    private static func lrcHead(_ line: Substring) -> Int? {
        guard line.first == "[", let close = line.firstIndex(of: "]") else { return nil }
        let f = line[line.index(after: line.startIndex)..<close].split(separator: ":")
        guard f.count == 2, let m = Double(f[0]), let s = Double(f[1]) else { return nil }
        return Int(((m * 60 + s) * 100).rounded())
    }

    private static func lrcTime(_ seconds: Double) -> String {
        let h = max(0, Int((seconds * 100).rounded()))
        return String(format: "[%02d:%02d.%02d]", h / 6000, h / 100 % 60, h % 100)
    }
}
