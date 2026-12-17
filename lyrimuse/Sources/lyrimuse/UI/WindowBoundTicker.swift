import AppKit
import Combine
import LyrimuseCore
import SwiftUI

extension WindowBoundTicker {
    /// 设置及相关窗口用的那份:屏幕锁着 / 熄屏(`WindowSurfaceState`)也算看不见。`pausesWhenCovered`:被别的窗口整扇挡住、
    /// 在别的桌面上也停,给只为刷新界面的轮询用。
    convenience init(windowScene name: String, interval: TimeInterval, pausesWhenCovered: Bool = false) {
        self.init(name: name, interval: interval,
                  screenHidden: { pausesWhenCovered ? !WindowSurfaceState.occlusionVisible($0) : WindowSurfaceState.screenHidden($0) },
                  screenChanges: WindowSurfaceState.screenChanges)
    }
}

/// 窗口看得见时每 `interval` 秒做一次 `action`,挂上时和重新露出来时各补一次;被整扇挡住、最小化、关窗、锁屏时不做。
/// 只为刷新界面的轮询用它(`.background { WindowPoll(…) }`),别写成 `.task` 里的 `while` + `Task.sleep`:那种窗口看不见时照样走,
/// `.task(id: 可见性)` 在关着的窗口里又收不到变化、停不住。见 07 章决策 238。
struct WindowPoll: View {
    @StateObject private var ticker: WindowBoundTicker
    private let action: () -> Void

    init(_ name: String, every interval: TimeInterval, action: @escaping () -> Void) {
        _ticker = StateObject(wrappedValue: WindowBoundTicker(windowScene: name, interval: interval, pausesWhenCovered: true))
        self.action = action
    }

    var body: some View {
        WindowBoundTickerAnchor(ticker: ticker)
            .frame(width: 0, height: 0)
            .onReceive(ticker.ticks) { _ in action() }
            .onAppear { DispatchQueue.main.async { ticker.update() } }
            .onDisappear { ticker.detach() }
    }
}

/// 零尺寸的 NSView,把所在窗口交给 `WindowBoundTicker`(下一拍:makeNSView 时还没进窗口)。
struct WindowBoundTickerAnchor: NSViewRepresentable {
    let ticker: WindowBoundTicker

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { ticker.attach(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { DispatchQueue.main.async { ticker.attach(window) } }
    }
}
