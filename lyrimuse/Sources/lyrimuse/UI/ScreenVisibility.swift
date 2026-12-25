import Combine
import Foundation
import LyrimuseCore

/// 屏幕上此刻看不看得见东西:锁屏、熄屏、系统睡眠、切到别的用户任一成立就是看不见。
///
/// 由 AppDelegate 汇总那几个系统通知后写进来(见 `startObservingScreenLock`),歌词那一拍的计时
/// 走 `LocalPlaybackSource.setScreenLocked`,菜单栏的常驻动画订阅这里 —— 两边口径同一份。
@MainActor
final class ScreenVisibility: ObservableObject {
    static let shared = ScreenVisibility()

    @Published private(set) var isHidden = false
    /// 屏幕锁着,但锁屏上摆着灵动岛(「锁屏时显示」)、屏幕亮着。只在 `isHidden` 时有意义。
    private(set) var lockScreenShowsNotch = false
    /// 上面两项有一项变了就发,这时两项都已是新值。
    let changes = PassthroughSubject<Void, Never>()

    /// 启动时问到的状态,只给 `debug/state` 看。
    var atLaunch: ScreenSnapshot?

    private var real = (hidden: false, lockScreenShowsNotch: false)
    /// `debug/screen-hidden`:当作看不见,到这一刻为止;nil = 照真实的来。
    private(set) var debugHiddenUntil: Date?
    private var debugExpiry: Timer?

    func setHidden(_ hidden: Bool, lockScreenShowsNotch: Bool) {
        real = (hidden, lockScreenShowsNotch)
        apply()
    }

    /// 全 App 的轮询、动画、采样当作屏幕看不见,`seconds` 秒后自己交还;nil 当场交还。只盖这一层:歌词那一拍
    /// (`setScreenLocked`)和锁屏上的灵动岛照真实状态走。期间真的锁屏 / 解锁照记,交还时按那时的真实状态。
    func setDebugHidden(seconds: Int?) {
        debugExpiry?.invalidate()
        debugExpiry = nil
        debugHiddenUntil = seconds.map { Date().addingTimeInterval(TimeInterval($0)) }
        if let seconds {
            let timer = Timer(timeInterval: TimeInterval(seconds), repeats: false) { _ in
                MainActor.assumeIsolated { ScreenVisibility.shared.setDebugHidden(seconds: nil) }
            }
            RunLoop.main.add(timer, forMode: .common)
            debugExpiry = timer
        }
        apply()
    }

    var debugState: [String: Any] {
        ["hidden": isHidden, "reallyHidden": real.hidden, "lockScreenShowsNotch": lockScreenShowsNotch,
         "atLaunch": atLaunch.map { ["locked": $0.locked, "displayAsleep": $0.displayAsleep, "sessionInactive": $0.sessionInactive] as Any } ?? NSNull(),
         "debugSecondsLeft": debugHiddenUntil.map { Int($0.timeIntervalSinceNow.rounded()) as Any } ?? NSNull()]
    }

    private func apply() {
        let hidden = real.hidden || debugHiddenUntil != nil
        let notch = real.hidden && debugHiddenUntil == nil && real.lockScreenShowsNotch
        guard hidden != isHidden || notch != lockScreenShowsNotch else { return }
        lockScreenShowsNotch = notch
        if hidden != isHidden { isHidden = hidden }
        changes.send()
    }
}
