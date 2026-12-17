import AppKit
import Combine
import Foundation
import LyrimuseCore

/// 跟着窗口走的轮询拍子(Core `WindowBoundTicker`):窗口看得见才走,关窗 / 最小化 / 锁屏停,重新上屏补一拍;引导页用它。
@MainActor
func runWindowBoundTickerTests() {
    func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }
    let screen = PassthroughSubject<Void, Never>()
    var locked = false
    let ticker = WindowBoundTicker(name: "selftest", interval: 0.05, screenHidden: { _ in locked },
                                   screenChanges: screen.eraseToAnyPublisher())
    var received = 0
    let sink = ticker.ticks.sink { received += 1 }
    defer { sink.cancel(); ticker.stop() }

    // 没上屏的窗口(没 order 进来)算看不见。
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 60), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    ticker.attach(window)
    expectEqual(ticker.running, false, "窗口拍子: 窗口没上屏不走")

    // 替身:不真把窗口摆上屏,只换「看不看得见」那一项(屏幕锁仍走注入的那份)。
    var shown = true
    ticker.windowIsLive = { _ in shown && !locked }
    ticker.update()
    expectEqual(ticker.running && received == 1, true, "窗口拍子: 上屏那一刻就补一拍")
    spin(0.3)
    expectEqual(received >= 3, true, "窗口拍子: 看得见时按间隔走(0.3 秒里 \(received) 拍)")

    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
    let atClose = received
    spin(0.25)
    expectEqual(ticker.running == false && received == atClose, true, "窗口拍子: 关窗(willClose)当场停,之后一拍不发")

    shown = true
    ticker.update()
    expectEqual(ticker.running && received == atClose + 1, true, "窗口拍子: 重新打开时(onAppear 调 update)再走、补一拍")

    shown = false
    NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
    let atHide = received
    spin(0.25)
    expectEqual(ticker.running == false && received == atHide, true, "窗口拍子: 最小化 / 收起(窗口通知)就停")
    shown = true
    NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
    expectEqual(ticker.running, true, "窗口拍子: 还原回来接着走")

    locked = true
    screen.send()
    let atLock = received
    spin(0.25)
    expectEqual(ticker.running == false && received == atLock, true, "窗口拍子: 锁屏(注入的屏幕状态变了)就停")
    locked = false
    screen.send()
    expectEqual(ticker.running, true, "窗口拍子: 解锁接着走")

    let other = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: other)
    expectEqual(ticker.running, true, "窗口拍子: 只认自己那扇窗口的通知")

    // 挂着的拍子不攥窗口:拍子在窗口自己的视图树里(StateObject),攥着就成环,关了的窗口连视图树一起放不掉。
    weak var dropped: NSWindow?
    let probe = WindowBoundTicker(name: "selftest-retain", interval: 0.05)
    autoreleasepool {
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 60), styleMask: [.borderless],
                         backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        probe.attach(w)
        dropped = w
    }
    expectEqual(dropped == nil, true, "窗口拍子: 挂着的拍子不攥窗口(别处都放了,窗口就该释放)")
    probe.detach()

    ticker.stop()
    expectEqual((WindowBoundTicker.debugState["selftest"] as? [String: Any])?["running"] as? Bool, false,
                "窗口拍子: debug/state 按名字报在不在走")
    expectEqual((WindowBoundTicker.debugState["selftest"] as? [String: Any])?["fired"] as? Int, received,
                "窗口拍子: debug/state 报一共发过几拍")

    // ---- 接线(契约):引导页的轮询用它,不内联 Timer.publish ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let onboarding = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/OnboardingView.swift"), encoding: .utf8)) ?? ""
    expectEqual(onboarding.contains("Timer.publish"), false, "窗口拍子(契约): 引导页不内联 Timer.publish(关窗后照样醒)")
    expectEqual(sourceHas(onboarding, "@StateObject private var pollTicker = WindowBoundTicker(windowScene: \"onboarding\", interval: 2)")
                    && sourceHas(onboarding, ".background(WindowBoundTickerAnchor(ticker: pollTicker)) .onReceive(pollTicker.ticks) { _ in")
                    && sourceHas(onboarding, "DispatchQueue.main.async { pollTicker.update() }")
                    && sourceHas(onboarding, ".onDisappear { pollTicker.stop()"), true,
                "窗口拍子(契约): 引导页挂上窗口、onAppear 重算、onDisappear 停")
    let debugLinks = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(debugLinks, "\"windowTickers\": WindowBoundTicker.debugState,"), true, "窗口拍子(契约): debug/state 带 windowTickers")
    runClosedWindowReleaseTimerTests(spin: spin)
}

/// 关着的窗口到点拆内容的定时器(Core `ClosedWindowReleaseTimer`,歌词管理关窗后用):到点只触发一次,取消 / 重开不触发,再登记从头计时。
@MainActor
private func runClosedWindowReleaseTimerTests(spin: (TimeInterval) -> Void) {
    let timer = ClosedWindowReleaseTimer(delay: .milliseconds(60))
    var fired = 0
    timer.arm { fired += 1 }
    expectEqual(timer.isArmed && fired == 0, true, "关窗定时拆: 登记后没到点不拆")
    spin(0.2)
    expectEqual(fired == 1 && !timer.isArmed, true, "关窗定时拆: 关满时限拆一次(\(fired) 次)")
    spin(0.12)
    expectEqual(fired, 1, "关窗定时拆: 拆过之后不再触发")

    timer.arm { fired += 1 }
    spin(0.02)
    timer.cancel()
    spin(0.15)
    expectEqual(fired == 1 && !timer.isArmed, true, "关窗定时拆: 没到点就重开(取消)不拆")

    timer.arm { fired += 1 }
    spin(0.04)
    timer.arm { fired += 1 }
    spin(0.04)
    expectEqual(fired, 1, "关窗定时拆: 再登记从头计时(两次加起来过了时限也不拆)")
    spin(0.12)
    expectEqual(fired, 2, "关窗定时拆: 再登记只拆一次")
}
