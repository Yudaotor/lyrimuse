import AppKit
import LyrimuseCore

/// 「跟随当前窗口」:盯着焦点屏(`focusedScreen()`,前台 App 最前面那扇普通窗口所在那块屏),换屏判据在 Core 的
/// `ActiveScreenSettle`(换了、稳定一会儿才跟),这里接系统通知、定时器,跟过去时回调 `onFollow`。悬浮歌词和灵动岛各持一个。
/// 见 04 章决策 63、64、67,05 章决策 86。
///
/// 两个都开着「跟随当前窗口」时,每秒那一拍由 `FocusedScreenPoll` 统一打:一拍里只在
/// `FocusedScreenSampler` 问一次 WindowServer(列窗口清单是同步往返),结果两边共用;能不能搬、稳定多久才搬
/// 仍各算各的(`canMove` / `ActiveScreenSettle`)。
@MainActor
final class ActiveScreenFollower {
    /// 同一个 App 的窗口拖到另一块屏上时系统不发通知,靠这一拍兜底;前台 App 换了的通知让大多数换屏不用等这一拍。
    static let pollInterval: TimeInterval = 1

    /// 跟到了这块屏。`force`:刚开始盯、屏幕参数变了,宿主已经在这块屏上也该重新对一次位置。
    var onFollow: (_ screen: NSScreen, _ force: Bool) -> Void = { _, _ in }
    /// 此刻能不能搬(悬浮歌词拖着窗口、灵动岛展开着时不搬)。
    var canMove: () -> Bool = { true }

    private var settle = ActiveScreenSettle()
    private var appObserver: NSObjectProtocol?
    /// 挂进了共享的每秒节拍(见 `FocusedScreenPoll`);单屏时不挂。
    private var polling = false

    /// 要不要盯。开始盯的这一刻当场跟一次。每秒一次的兜底只在多屏时开:单屏时焦点屏不会变,每拍跨进程列一遍窗口
    /// (`focusedScreen`)是白做;屏幕数变了宿主在屏幕参数通知里再调一次。两个 follower 都在盯时共用一个计时器。
    func update(wanted: Bool) {
        let wantsPoll = wanted && NSScreen.screens.count > 1
        guard wanted != (appObserver != nil) || wantsPoll != polling else { return }
        stop()
        guard wanted else { return }
        settle.start()
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        if wantsPoll {
            polling = true
            FocusedScreenPoll.shared.join(self)
        }
        follow(force: true)
    }

    /// 忘掉上次跟过的屏(刚打开开关),下一次无论在哪块屏都跟。
    func reset() {
        settle.reset()
    }

    /// 当场跟一次焦点屏。前台 App 此刻没有在屏的普通窗口(只剩桌面)时不动。
    func follow(force: Bool) {
        guard let screen = Self.focusedScreen(), let id = ScreenIdentity.id(of: screen) else { return }
        settle.followed(id)
        onFollow(screen, force)
    }

    /// 焦点屏换了没有:换了先记下,稳定 `ActiveScreenSettle.delay` 再搬;不能搬的时候不动。
    /// 共享节拍(`FocusedScreenPoll`)和前台 App 通知两路都走这里。
    fileprivate func check() {
        guard canMove(), let id = Self.focusedScreen().flatMap(ScreenIdentity.id(of:)) else { return }
        switch settle.observe(id, at: Date()) {
        case .none:
            break
        case .wait:
            DispatchQueue.main.asyncAfter(deadline: .now() + ActiveScreenSettle.delay) { [weak self] in
                self?.check()
            }
        case .follow:
            follow(force: false)
        }
    }

    private func stop() {
        if polling {
            polling = false
            FocusedScreenPoll.shared.leave(self)
        }
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
        settle.stop()
    }

    /// 焦点屏:前台 App 最前面那扇普通窗口(layer 0)跟哪块屏重叠最多。别换回 `NSScreen.main`:Lyrimuse 不在前台时
    /// 它不跟别的 App 的焦点走,焦点在外接屏上照样报内置屏(见 04 章决策 64)。前台 App 此刻没有在屏的普通窗口时返回 nil,不换屏。
    /// 采样经 `FocusedScreenSampler`:共享节拍里两个 follower 只问一次。
    static func focusedScreen() -> NSScreen? {
        FocusedScreenSampler.sample()
    }
}

/// 焦点屏采样:共享节拍(`FocusedScreenPoll`)里第一问去问 WindowServer,同一拍里后面的调用直接用那一份。
@MainActor
private enum FocusedScreenSampler {
    /// 这一拍的结果;`inBeat` 之外恒 nil(通知、补查那几路要现问,不能拿上一拍的旧屏)。
    private static var beatScreen: NSScreen??
    private static var inBeat = false

    static func sample() -> NSScreen? {
        if inBeat, let beatScreen { return beatScreen }
        let screen = query()
        if inBeat { beatScreen = .some(screen) }
        return screen
    }

    /// 共享节拍开始 / 结束。只包住 `FocusedScreenPoll.tick` 里那串同步的 `check()`。
    static func beginBeat() {
        beatScreen = nil
        inBeat = true
    }

    static func endBeat() {
        inBeat = false
        beatScreen = nil
    }

    private static func query() -> NSScreen? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        // 列表按从前到后排:前台 App 的第一扇看得见的普通窗口就是它最前面那扇。太小的多半是看不见的辅助窗口。
        for info in windows where (info[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (info[kCGWindowLayer as String] as? Int) == 0
            && ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0 {
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 40, bounds.height >= 40 else { continue }
            let screens = NSScreen.screens
            return OverlayPlacement.screenIndex(ofWindowBounds: bounds, screens: screens.map(\.frame)).map { screens[$0] }
        }
        return nil
    }
}

/// 「跟随当前窗口」的每秒兜底:两个 follower 共用一个计时器,一拍只列一遍窗口清单(`FocusedScreenSampler`)。
/// 参与者弱引用:controller 释放时这里自己掉出去,不会因为忘了解绑一直空转。
@MainActor
private final class FocusedScreenPoll {
    static let shared = FocusedScreenPoll()

    private struct Participant {
        weak var follower: ActiveScreenFollower?
    }

    private var participants: [ObjectIdentifier: Participant] = [:]
    private var timer: Timer?

    func join(_ follower: ActiveScreenFollower) {
        let key = ObjectIdentifier(follower)
        if let existing = participants[key]?.follower {
            guard existing !== follower else { return }
        }
        participants[key] = Participant(follower: follower)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: ActiveScreenFollower.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = ActiveScreenFollower.pollInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func leave(_ follower: ActiveScreenFollower) {
        guard participants.removeValue(forKey: ObjectIdentifier(follower)) != nil else { return }
        if !liveParticipants { stopTimer() }
    }

    private var liveParticipants: Bool {
        participants = participants.filter { $0.value.follower != nil }
        return !participants.isEmpty
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard liveParticipants else {
            stopTimer()
            return
        }
        FocusedScreenSampler.beginBeat()
        for participant in participants.values {
            participant.follower?.check()
        }
        FocusedScreenSampler.endBeat()
    }
}
