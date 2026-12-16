import AppKit
import LyrimuseCore
import SwiftUI

extension WindowBoundTicker {
    /// 设置及相关窗口用的那份:屏幕锁着 / 熄屏(`WindowSurfaceState`)也算看不见。
    convenience init(windowScene name: String, interval: TimeInterval) {
        self.init(name: name, interval: interval, screenHidden: { WindowSurfaceState.screenHidden($0) },
                  screenChanges: WindowSurfaceState.screenChanges)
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
