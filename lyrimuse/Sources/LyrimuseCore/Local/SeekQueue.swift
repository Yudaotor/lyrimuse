import Foundation

/// 连着跳时,排在队里还没发、已经被后一次跳转盖过的那次不用再发。每次跳转起一个子进程,按得比它快就越积越长,播放器停在
/// 更早那次的目标上,位置读数随之被当成又跳了一次。只跟同一条通路的后一次比:中间换了播放器,前一次照发。见 14 章决策 371。
public final class SeekQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: (serial: Int, route: MusicPlaybackController.ControlRoute)?

    public init() {}

    /// 登记一次要发的跳转;返回的闭包在真要发之前调,true = 已经被盖过。
    public func enqueue(_ route: MusicPlaybackController.ControlRoute) -> @Sendable () -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let serial = (latest?.serial ?? 0) + 1
        latest = (serial, route)
        return { [self] in
            lock.lock()
            defer { lock.unlock() }
            guard let latest else { return false }
            return latest.serial > serial && latest.route == route
        }
    }
}
