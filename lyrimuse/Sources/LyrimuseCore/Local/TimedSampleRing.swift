import Foundation
import os

/// 最近若干秒的单声道声音,每次回调记下它对应的墙钟时刻,取出来时能说清哪个采样是什么时候出声的。只在内存里,停下就清。
/// tap 报的采样率可能跟实际送来的不一样(报 48k、来 44.1k),实际采样率按回调的时刻算。
public final class TimedSampleRing: @unchecked Sendable {
    public struct Clip: Sendable {
        public var samples: [Float]
        /// 第一个采样出声的墙钟时刻。
        public var startedAt: Date
        /// 按回调时刻量出来的采样率。
        public var sampleRate: Double
        public var duration: Double { Double(samples.count) / sampleRate }
        /// 一个非零采样都没有:播放器自己静音了,或者没给授权。
        public var isSilent: Bool { !samples.contains { $0 != 0 } }
    }

    private struct Mark { var frame: Int; var at: Double }

    private let capacity: Int
    private let nominalRate: Double
    private var buffer: [Float]
    private var written = 0
    private var marks: [Mark] = []
    private var lock = os_unfair_lock()

    /// 相邻两次回调的时刻比声音本身多出这么多,就是中间断过(暂停、换设备),断点之前的不要。
    static let gapSecs = 0.25

    public init(seconds: Double, nominalRate: Double) {
        self.nominalRate = nominalRate
        capacity = max(1, Int(seconds * nominalRate))
        buffer = [Float](repeating: 0, count: capacity)
    }

    /// 写一次回调的声音。`at` 是第一帧的墙钟时刻(1970 起的秒数)。
    public func write(_ data: UnsafePointer<Float>, frames: Int, stride: Int, at: Double) {
        guard frames > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if let last = marks.last, at - last.at - Double(written - last.frame) / nominalRate > Self.gapSecs || at < last.at {
            marks.removeAll(keepingCapacity: true)
            written = 0
        }
        marks.append(Mark(frame: written, at: at))
        for i in 0..<frames {
            buffer[(written + i) % capacity] = data[i * max(1, stride)]
        }
        written += frames
        let oldest = written - capacity
        if marks.count > 64, let keep = marks.firstIndex(where: { $0.frame >= oldest }), keep > 32 { marks.removeFirst(keep) }
    }

    public func clear() {
        os_unfair_lock_lock(&lock)
        marks.removeAll(keepingCapacity: true)
        written = 0
        os_unfair_lock_unlock(&lock)
    }

    /// 最近 `seconds` 秒;攒够 `minimum` 秒才给。
    public func clip(last seconds: Double, minimum: Double) -> Clip? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let oldest = max(0, written - capacity)
        guard let first = marks.first(where: { $0.frame >= oldest }), let last = marks.last, last.at > first.at else { return nil }
        let measured = Double(last.frame - first.frame) / (last.at - first.at)
        // 量出来的离谱(刚开始回调抖动)就用报的那个。
        let rate = last.at - first.at > 1 && measured > nominalRate * 0.5 && measured < nominalRate * 1.5 ? measured : nominalRate
        let start = max(first.frame, written - Int(seconds * rate))
        guard Double(written - start) / rate >= minimum else { return nil }
        let samples = (start..<written).map { buffer[$0 % capacity] }
        return Clip(samples: samples, startedAt: Date(timeIntervalSince1970: last.at - Double(last.frame - start) / rate), sampleRate: rate)
    }
}
