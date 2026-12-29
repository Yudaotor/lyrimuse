import AppKit
import SwiftUI

/// 启动占位窗:场景列表的第一项,替设置窗口挨 SwiftUI 启动时那次默认开窗。一挂进窗口就透明、下一拍关掉,
/// 不出现在屏幕、「窗口」菜单和窗口存档里。
struct LaunchPlaceholderWindow: View {
    static let sceneID = "launch-placeholder"

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(Closer())
    }

    private struct Closer: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { HookView() }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    private final class HookView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.animationBehavior = .none
            window.isExcludedFromWindowsMenu = true
            window.isRestorable = false
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            DispatchQueue.main.async { window.close() }
        }
    }
}
