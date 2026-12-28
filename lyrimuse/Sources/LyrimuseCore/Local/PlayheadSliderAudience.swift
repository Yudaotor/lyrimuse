import Foundation
import os

/// Cog、IINA 的进度滑块(`CogPlayhead`、`IINAPlayhead`)在放时每 5 秒经辅助功能复查一次,只为屏上的歌词位置准。锁屏、熄屏时没有
/// 界面在用位置就不复查,由 App 报进来(`PositionAudience`)。每一段开头的校准照做:打卡、写给引擎的位置从那一次起按时间推,
/// 不靠后面的复查。见 02 章决策 416。
public enum PlayheadSliderAudience {
    private static let away = OSAllocatedUnfairLock<Bool>(initialState: false)
    private static let reads = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    /// 此刻没有界面在用播放位置。
    public static var isAway: Bool { away.withLock { $0 } }

    public static func setAway(_ value: Bool) { away.withLock { $0 = value } }

    /// 一段开头这么久以内没校准上的照样接着读(冷启动、输出设备慢起来时滑块要过一会儿才走),之后都算复查。
    public static let settleSecs: TimeInterval = 10

    static func noteRead(_ player: String) { reads.withLock { $0[player, default: 0] += 1 } }

    /// `debug/state` 的 `playheadSliders`:停没停、各读过几轮滑块。
    public static var debugState: [String: Any] {
        ["away": isAway, "reads": reads.withLock { $0 }]
    }
}
