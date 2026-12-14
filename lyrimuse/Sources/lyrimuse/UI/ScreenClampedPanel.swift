import AppKit
import LyrimuseCore
import os

/// 改帧入口先夹在屏幕内的 NSPanel:宽高不超过所在屏幕,非有限值、负数拿当前帧顶上(`WindowFrameClamp`)。
///
/// 起因是崩溃 C12:SwiftUI App 生命周期下 NSHostingView 做 contentView 就带着窗口尺寸桥,27.2.1 上它把灵动岛窗口的宽度
/// 一趟趟放大到 20 多亿,撞上 AppKit 帧范围断言中止。尺寸由代码算好的面板没有合法理由比所在屏幕还大,这里兜底:
/// 正常值原样放行,只有被夹住时才记一条诊断(限频),留下尺寸失控的证据。灵动岛窗口和挂在它下面的几个面板
/// (编辑面板、声音面板、快捷「+」面板)用它。见 05 章决策 208。
///
/// SwiftUI 的窗口尺寸桥改窗口走的是公开的 setFrame(_:display:)(本机逆向和探针实测的调用栈),
/// 控制器自己走 setFrame(_:display:animate:) 和 setFrame(_:display:),三个入口都覆写才不漏。
class ScreenClampedPanel: NSPanel {
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(guardedFrame(frameRect, via: "setFrame"), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(guardedFrame(frameRect, via: "setFrameAnimate"), display: displayFlag, animate: animateFlag)
    }

    override func setContentSize(_ size: NSSize) {
        let guarded = WindowFrameClamp.clamp(size: size, current: frame, screens: NSScreen.screens.map(\.frame))
        if guarded.clamped { noteClamp(via: "setContentSize", requested: NSRect(origin: frame.origin, size: size)) }
        super.setContentSize(guarded.size)
    }

    private func guardedFrame(_ frameRect: NSRect, via entry: String) -> NSRect {
        let result = WindowFrameClamp.clamp(frameRect, current: frame, screens: NSScreen.screens.map(\.frame))
        if result.clamped { noteClamp(via: entry, requested: frameRect) }
        return result.frame
    }

    private static let frameClampLog = Logger(subsystem: "me.yudaotor.lyrimuse", category: "window-frame-clamp")
    /// 同一扇窗口最多每 `frameClampLogInterval` 秒记一条,中间被夹的次数攒进下一条的 `count`。
    static let frameClampLogInterval: TimeInterval = 5
    private var lastFrameClampLog: TimeInterval?
    private var unloggedFrameClamps = 0

    private func noteClamp(via entry: String, requested: NSRect) {
        unloggedFrameClamps += 1
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastFrameClampLog, now - last < Self.frameClampLogInterval { return }
        lastFrameClampLog = now
        let count = unloggedFrameClamps
        unloggedFrameClamps = 0
        Self.frameClampLog.error("""
            window frame clamped: class=\(String(describing: type(of: self)), privacy: .public) \
            via=\(entry, privacy: .public) count=\(count, privacy: .public) \
            requested=\(NSStringFromRect(requested), privacy: .public) current=\(NSStringFromRect(self.frame), privacy: .public) \
            content=\(self.contentView.map { String(describing: type(of: $0)) } ?? "nil", privacy: .public)
            """)
    }
}
