import Foundation

/// 一集里已经对上的几段:播放位置的哪一段,比文字稿时间多出多少秒。插播只会让差值变大,不会变小,
/// 上限是整段会话比原长多出的时长。纯值类型,selftest 覆盖。见 02 章决策 423。
public struct TranscriptOffsetMap: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var offset: Double
    }

    public enum Reading: Equatable, Sendable {
        case program(offset: Double)
        case unknown
    }

    /// 整集一共多出多少秒。
    public let inserted: Double
    public private(set) var segments: [Segment] = []

    /// 两次算出的偏移差在这以内算同一段。
    static let sameOffset = 1.0
    /// 偏移跟 0、跟总多出时长差在这以内,就算前面没有、后面不再有插播。
    public static let edgeSlack = 2.0

    public init(inserted: Double) { self.inserted = max(0, inserted) }

    /// 识别对上了一次。跟它矛盾的旧段(前面的偏移更大、后面的更小、位置重叠却不同)作废。
    public mutating func note(offset: Double, from: Double, to: Double) {
        var fresh = Segment(start: min(from, to), end: max(from, to), offset: offset)
        var kept: [Segment] = []
        for s in segments {
            if abs(s.offset - offset) <= Self.sameOffset {
                fresh.start = min(fresh.start, s.start)
                fresh.end = max(fresh.end, s.end)
                fresh.offset = s.offset
                continue
            }
            let before = s.end <= fresh.start && s.offset < offset
            let after = s.start >= fresh.end && s.offset > offset
            if before || after { kept.append(s) }
        }
        kept.append(fresh)
        segments = kept.sorted { $0.start < $1.start }
    }

    /// 声音还像文字稿这一段:把 `position` 所在的那段往后延。
    public mutating func extend(offset: Double, to position: Double) {
        guard let i = segments.firstIndex(where: { abs($0.offset - offset) <= Self.sameOffset }),
              position > segments[i].end else { return }
        if i + 1 < segments.count, position >= segments[i + 1].start { return }
        segments[i].end = position
    }

    /// 从 `position` 起听到的是插播:伸进这里的那段到此为止。
    public mutating func endSegment(at position: Double) {
        guard let i = segments.firstIndex(where: { $0.start < position && position < $0.end }) else { return }
        segments[i].end = position
    }

    /// 从这个位置往后还有多少秒是听过的。
    public func heardAhead(of position: Double) -> Double {
        segments.first { $0.start <= position && position <= $0.end }.map { $0.end - position } ?? 0
    }

    /// 这个播放位置不用听就知道的偏移。
    public func reading(at position: Double) -> Reading {
        if inserted <= Self.edgeSlack { return .program(offset: 0) }
        if let s = segments.first(where: { $0.start <= position && position <= $0.end }) { return .program(offset: s.offset) }
        if let first = segments.first, position < first.start, first.offset <= Self.edgeSlack { return .program(offset: first.offset) }
        if let last = segments.last, position > last.end, last.offset >= inserted - Self.edgeSlack { return .program(offset: last.offset) }
        return .unknown
    }

    /// 文字稿里的时刻落在播放位置的哪里。夹在两段之间的跟前一段走。
    public func offset(atTranscript time: Double) -> Double? {
        segments.last { $0.start - $0.offset <= time }?.offset ?? segments.first?.offset
    }
}

/// 把文字稿的时间挪到播放位置上。LRC 是 `[分:秒.百分秒]`,逐字是 `[起,长](起,长,0)词`(毫秒)。
public enum TranscriptShift {
    public static func lrc(_ text: String, offset: (Double) -> Double) -> String {
        mapLines(text) { line in
            guard line.first == "[", let close = line.firstIndex(of: "]") else { return line }
            let parts = line[line.index(after: line.startIndex)..<close].split(separator: ":")
            guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return line }
            let t = m * 60 + s
            let hundredths = max(0, Int(((t + offset(t)) * 100).rounded()))
            return String(format: "[%02d:%02d.%02d]", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
                + line[line.index(after: close)...]
        }
    }

    public static func yrc(_ text: String, offset: (Double) -> Double) -> String {
        mapLines(text) { line in
            guard line.first == "[", let comma = line.firstIndex(of: ","),
                  let start = Int(line[line.index(after: line.startIndex)..<comma]) else { return line }
            let delta = Int((offset(Double(start) / 1000) * 1000).rounded())
            var out = "[\(max(0, start + delta))"
            var rest = line[comma...]
            // 只认「(数字,数字,0)」,词里自己带的括号原样留着。
            while let open = rest.firstIndex(of: "(") {
                out += rest[..<open]
                let tail = rest[rest.index(after: open)...]
                if let end = tail.firstIndex(of: ")") {
                    let f = tail[..<end].split(separator: ",", omittingEmptySubsequences: false)
                    if f.count == 3, let t = Int(f[0]), Int(f[1]) != nil, f[2] == "0" {
                        out += "(\(max(0, t + delta)),\(f[1]),0)"
                        rest = tail[tail.index(after: end)...]
                        continue
                    }
                }
                out += "("
                rest = tail
            }
            return out + rest
        }
    }

    private static func mapLines(_ text: String, _ f: (Substring) -> any StringProtocol) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { String(f($0)) }.joined(separator: "\n")
    }
}

/// 把文字稿拆成带时间的词,给对时用。有逐字的用逐字,没有的整句算一个起点。每行末尾补一个空格,免得跟下一行的头一个词连上。
public enum TranscriptWords {
    public static func parse(lrc: String, yrc: String) -> [(time: Double, text: String)] {
        let lines = YRCParser.parse(yrc)
        guard lines.isEmpty else {
            return lines.flatMap { line in
                line.words.map { (time: Double($0.startMs) / 1000, text: $0.text) } + [(time: Double(line.words.last?.startMs ?? line.timeMs) / 1000, text: " ")]
            }
        }
        return LRCParser.parse(lrc).map { (time: Double($0.timeMs) / 1000, text: $0.text + " ") }
    }
}
