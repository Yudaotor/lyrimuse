import Foundation

/// 最近连着发给 Apple Music 的一串跳转。它一次一次地跳,设位置的脚本返回了前几次也可能还没跳完,机器忙时要好几秒,这期间读到的
/// 是更早那几次的目标。`shouldRejectStalePositionAfterSeek` 只跟上一个位置比、只管 1.2 秒,认不出来,采信了位置就倒回去,
/// 下一次「上一句」「快退」从错的地方算起。只记 Apple Music(别家没量过)。见 14 章决策 371。
public struct AppleSeekTrail: Equatable, Sendable {
    /// 最后一次跳转之后多久以内认;隔得比这久的下一次跳转另起一串。
    public static let window: TimeInterval = 5
    /// 读数离一个目标多远以内算是它(秒)。
    public static let toleranceSecs = 1.0

    struct Point: Equatable, Sendable {
        let seconds: Double
        let at: Date
    }

    private let trackKey: String
    /// 起跳前的位置和更早那几次的目标。
    private let earlier: [Point]
    private let target: Point

    public init(after previous: AppleSeekTrail?, trackKey: String, from: Double, to: Double, at: Date) {
        self.trackKey = trackKey
        target = Point(seconds: to, at: at)
        if let previous, previous.trackKey == trackKey, at.timeIntervalSince(previous.target.at) <= Self.window {
            earlier = (previous.earlier + [previous.target]).filter { at.timeIntervalSince($0.at) <= Self.window * 2 }
        } else {
            earlier = [Point(seconds: from, at: at)]
        }
    }

    /// 读数落在更早的位置上(在放时加上走过的时间),又不在这次的目标附近。
    public func isEarlierReading(_ reported: Double, trackKey: String, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(target.at)
        guard self.trackKey == trackKey, elapsed >= 0, elapsed <= Self.window, !Self.fits(reported, target, now) else { return false }
        return earlier.contains { Self.fits(reported, $0, now) }
    }

    private static func fits(_ reported: Double, _ point: Point, _ now: Date) -> Bool {
        reported >= point.seconds - toleranceSecs && reported <= point.seconds + now.timeIntervalSince(point.at) + toleranceSecs
    }
}
