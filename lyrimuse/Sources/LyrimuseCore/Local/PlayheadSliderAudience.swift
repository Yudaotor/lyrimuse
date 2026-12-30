import Foundation
import os

/// 几家播放器在放时隔一会儿就去复查一次播放头,只为屏上的歌词位置准:Cog、IINA 每 5 秒经辅助功能读进度滑块(`CogPlayhead`、
/// `IINAPlayhead`),Swinsian 每 20 秒起一个脚本盯整秒跳变(`SwinsianPlayhead`),foobar2000 每拍读进度条量速度(`FoobarStretch`)。
/// 锁屏、熄屏时没有界面在用位置就不复查,由 App 报进来(`PositionAudience`)。每一段开头的校准照做:打卡、写给引擎的位置从那一次起
/// 按时间推,不靠后面的复查。见 02 章决策 416、02 章决策 417。
public enum PlayheadSliderAudience {
    private static let away = OSAllocatedUnfairLock<Bool>(initialState: false)
    private static let reads = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    /// 此刻没有界面在用播放位置。
    public static var isAway: Bool { away.withLock { $0 } }

    public static func setAway(_ value: Bool) { away.withLock { $0 = value } }

    /// 一段开头这么久以内没校准上的照样接着读(冷启动、输出设备慢起来时滑块要过一会儿才走),之后都算复查。
    public static let settleSecs: TimeInterval = 10

    /// 停着的复查要在又有人用时当场补一次的那几家。
    public static let bundleIDs: Set<String> = [
        CogPlayhead.bundleID, IINAPlayhead.bundleID, SwinsianPlayerInfo.bundleID, PlaybackPlayer.foobar2000.bundleIdentifier,
    ]

    static func noteRead(_ player: String) { reads.withLock { $0[player, default: 0] += 1 } }

    /// `debug/state` 的 `playheadSliders`:停没停、各复查(含开头校准)过几轮。
    public static var debugState: [String: Any] {
        ["away": isAway, "reads": reads.withLock { $0 }]
    }
}
