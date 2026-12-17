import AppKit
import Combine
import LyrimuseCore

/// 「跟随当前窗口」:盯着焦点屏(前台 App 最前面那扇普通窗口所在那块屏),换屏判据在 Core 的
/// `ActiveScreenSettle`(换了、稳定一会儿才跟),这里接系统通知、定时器,跟过去时回调 `onFollow`。悬浮歌词和灵动岛各持一个。
/// 焦点屏在后台问(`frontWindowBounds`),问回来才判、才跟。见 04 章决策 63、64、67,05 章决策 86。
@MainActor
final class ActiveScreenFollower {
    /// 同一个 App 的窗口拖到另一块屏上时系统不发通知,靠这一拍兜底;前台 App 换了的通知让大多数换屏不用等这一拍。
    static let pollInterval: TimeInterval = 1
    /// 读前台 App 的进程号、列窗口清单都要同步等别的进程回话,放这条队列上,别挪回主线程(04 章决策 131)。
    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.active-screen", qos: .userInitiated)

    /// 跟到了这块屏。`force`:刚开始盯、屏幕参数变了,宿主已经在这块屏上也该重新对一次位置。
    var onFollow: (_ screen: NSScreen, _ force: Bool) -> Void = { _, _ in }
    /// 此刻能不能搬(悬浮歌词拖着窗口、灵动岛展开着时不搬)。
    var canMove: () -> Bool = { true }

    private var settle = ActiveScreenSettle()
    private var appObserver: NSObjectProtocol?
    private var timer: Timer?
    /// 后台正问着。问着时又来的请求并进 `queued`,问回来再发。
    private var asking = false
    private var queued: ActiveScreenAsk?
    /// 多屏、要每秒兜底(表此刻可能因为屏幕看不见停着)。
    private var wantsPoll = false
    private var screenObserver: AnyCancellable?
    /// `stop()` / `reset()` 加一:那之前发出去的一问回来时作废,关掉跟随后不再搬。
    private var generation = 0
    /// 最近一次问回来的前台进程号和焦点屏(`debug/state`;没有前台 App、没有在屏的普通窗口时为 nil)。
    private var lastAnswer: (pid: pid_t?, screenID: String?)?
    private var answers = 0

    /// 要不要盯。开始盯的这一刻问一次焦点屏、问回来就跟。每秒一次的兜底只在多屏时开:单屏时焦点屏不会变,每拍跨进程列一遍窗口
    /// 是白做;屏幕看不见时也停。屏幕数变了宿主在屏幕参数通知里再调一次。
    func update(wanted: Bool) {
        let wantsPoll = wanted && NSScreen.screens.count > 1
        guard wanted != (appObserver != nil) || wantsPoll != self.wantsPoll else { return }
        stop()
        guard wanted else { return }
        settle.start()
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        self.wantsPoll = wantsPoll
        if wantsPoll {
            screenObserver = ScreenVisibility.shared.changes.sink { [weak self] in
                MainActor.assumeIsolated { self?.screenVisibilityChanged() }
            }
            startPolling()
        }
        follow(force: true)
    }

    private func startPolling() {
        guard wantsPoll, timer == nil, !ScreenVisibility.shared.isHidden else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = Self.pollInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 锁屏、熄屏时停掉每秒那一拍,重新看得见时接上并当场问一次。
    private func screenVisibilityChanged() {
        if ScreenVisibility.shared.isHidden {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            startPolling()
            check()
        }
    }

    /// 忘掉上次跟过的屏(刚打开开关),下一次无论在哪块屏都跟。
    func reset() {
        settle.reset()
        dropPendingAsks()
    }

    /// 问一次焦点屏,问回来就跟,不等稳定。前台 App 此刻没有在屏的普通窗口(只剩桌面)时不动。
    func follow(force: Bool) {
        ask(.follow(force: force))
    }

    /// 焦点屏换了没有:换了先记下,稳定 `ActiveScreenSettle.delay` 再搬;不能搬的时候不动。
    private func check() {
        guard canMove() else { return }
        ask(.check)
    }

    private func ask(_ request: ActiveScreenAsk) {
        guard !asking else {
            queued = queued.map { $0.merged(with: request) } ?? request
            return
        }
        asking = true
        let app = NSWorkspace.shared.frontmostApplication
        let generation = generation
        Self.queue.async { [weak self] in
            let answer = Self.frontWindowBounds(of: app)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.answered(request, answer, generation: generation) }
            }
        }
    }

    private func answered(_ request: ActiveScreenAsk, _ answer: (pid: pid_t, bounds: CGRect?)?, generation: Int) {
        asking = false
        defer {
            if let next = queued {
                queued = nil
                ask(next)
            }
        }
        let screens = NSScreen.screens
        let screen = answer?.bounds
            .flatMap { OverlayPlacement.screenIndex(ofWindowBounds: $0, screens: screens.map(\.frame)) }
            .map { screens[$0] }
        let id = screen.flatMap(ScreenIdentity.id(of:))
        answers += 1
        lastAnswer = (answer?.pid, id)
        guard generation == self.generation, let screen, let id else { return }
        switch request {
        case let .follow(force):
            settle.followed(id)
            onFollow(screen, force)
        case .check:
            guard canMove() else { return }
            switch settle.observe(id, at: Date()) {
            case .none:
                break
            case .wait:
                DispatchQueue.main.asyncAfter(deadline: .now() + ActiveScreenSettle.delay) { [weak self] in
                    self?.check()
                }
            case .follow:
                settle.followed(id)
                onFollow(screen, false)
            }
        }
    }

    private func dropPendingAsks() {
        generation += 1
        queued = nil
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        wantsPoll = false
        screenObserver = nil
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
        settle.stop()
        dropPendingAsks()
    }

    /// 在后台队列上调:前台 App 的进程号,和它最前面那扇普通窗口(layer 0)的框(窗口清单坐标,左上角为原点)。
    /// 焦点屏按这扇窗口跟哪块屏重叠最多认,别换回 `NSScreen.main`:Lyrimuse 不在前台时它不跟别的 App 的焦点走,焦点在外接屏上
    /// 照样报内置屏(见 04 章决策 64)。没有前台 App 时为 nil;前台 App 此刻没有在屏的普通窗口时框为 nil,不换屏。
    private nonisolated static func frontWindowBounds(of app: NSRunningApplication?) -> (pid: pid_t, bounds: CGRect?)? {
        guard let pid = app?.processIdentifier else { return nil }
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        // 列表按从前到后排:前台 App 的第一扇看得见的普通窗口就是它最前面那扇。太小的多半是看不见的辅助窗口。
        for info in windows where (info[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (info[kCGWindowLayer as String] as? Int) == 0
            && ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0 {
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 40, bounds.height >= 40 else { continue }
            return (pid, bounds)
        }
        return (pid, nil)
    }

    /// `debug/state`:盯没盯、开没开每秒一拍、跟到的屏、最近一次后台问回来的前台进程号和焦点屏。
    var debugState: [String: Any] {
        [
            "tracking": appObserver != nil,
            "polling": timer != nil,
            "followed": settle.followedID.map { $0 as Any } ?? NSNull(),
            "answers": answers,
            "last": lastAnswer.map {
                ["pid": $0.pid.map { $0 as Any } ?? NSNull(), "screen": $0.screenID.map { $0 as Any } ?? NSNull()] as [String: Any]
            } ?? NSNull(),
        ]
    }
}
