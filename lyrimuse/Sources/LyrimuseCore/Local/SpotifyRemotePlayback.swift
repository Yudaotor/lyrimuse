import Foundation

/// 桌面版 Spotify 此刻是不是在遥控别的设备(Spotify Connect):它报在播、位置在走,这台 Mac 上它却没在出声。
/// 开播领先量、暂停淡出量、恢复那一拍的差都是拿本机声音量的,遥控时一样都不成立。见 02 章决策 394。
///
/// 只在读到「有把握没出声」(`.silent` / `.noAudioObject`)时往遥控判,`.unavailable` 一律当本机。静音播放、AirPlay、蓝牙都照常在输出。
public struct SpotifyRemotePlayback: Equatable, Sendable {
    /// 位置在走却没出声,连续这么久才算在遥控:开播缓冲、蓝牙耳机唤醒时位置会先走一两秒。
    public static let confirmSecs = 3.0

    public private(set) var isRemote = false
    private var silentSince: Date?
    private var last: (key: String, raw: Double, at: Date)?

    public init() {}

    /// 喂一拍读数,返回这一拍有没有翻转。`raw` 是播放器报的位置(秒)。
    /// 停着时沿用上次的结论:停着分不出是哪台设备停的,而且暂停后输出标记还会开一阵。
    public mutating func update(key: String, raw: Double, playing: Bool,
                                output: ProcessAudioOutput.OutputState, now: Date) -> Bool {
        let before = isRemote
        defer { last = playing ? (key, raw, now) : nil }
        guard playing else {
            silentSince = nil
            return false
        }
        switch output {
        case .outputting, .unavailable:
            isRemote = false
            silentSince = nil
        case .silent, .noAudioObject:
            let advancing = last.map { $0.key != key || raw - $0.raw > now.timeIntervalSince($0.at) * 0.5 } ?? false
            guard advancing || isRemote else {
                silentSince = nil
                break
            }
            let since = silentSince ?? last?.at ?? now
            silentSince = since
            if now.timeIntervalSince(since) >= Self.confirmSecs { isRemote = true }
        }
        return before != isRemote
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.isRemote == b.isRemote && a.silentSince == b.silentSince
            && a.last?.key == b.last?.key && a.last?.raw == b.last?.raw && a.last?.at == b.last?.at
    }
}
