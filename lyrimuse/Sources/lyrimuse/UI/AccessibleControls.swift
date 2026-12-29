import AppKit
import LyrimuseCore
import SwiftUI

extension View {
    /// 用 `onTapGesture` 做的整行 / 整块可点:Tab 走得到,按空格跟点一下一样(14 章决策 402)。
    /// 只认空格不认回车,同系统按钮:行里自己的按钮拿着焦点时,回车会往上冒到这一行。
    /// `.activate`:系统的「键盘导航」没开时不进 Tab 顺序、点了也不拿焦点,跟按钮一样。
    /// `holdsControls`:里面还有自己的按钮、开关。此刻按不动(`enabled` 为假)就整个不挂:`focusable(false)` 会让里面的控件也进不了
    /// Tab 顺序。`enabled` 变的那一下这一块会重建,里面没有控件的别传。
    @ViewBuilder
    func keyboardPressable(_ enabled: Bool = true, holdsControls: Bool = false, action: @escaping () -> Void) -> some View {
        if holdsControls, !enabled {
            self
        } else {
            modifier(KeyboardPressable(enabled: enabled, action: action))
        }
    }
}

private struct KeyboardPressable: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @State private var focused = false

    func body(content: Content) -> some View {
        content
            .background(FocusProbe(focused: $focused))
            .focusable(enabled, interactions: .activate)
            .onKeyPress(.space) {
                // 焦点在行里的开关、按钮上时空格也先到这里:放过去,让那颗控件自己接。
                guard enabled, focused else { return .ignored }
                action()
                return .handled
            }
    }

    /// 焦点是不是就在这一行自己身上。别换成 `@FocusState`:焦点在行里的控件上时它也报真。
    private struct FocusProbe: View {
        @Environment(\.isFocused) private var isFocused
        @Binding var focused: Bool

        var body: some View {
            Color.clear.onChange(of: isFocused, initial: true) { _, now in focused = now }
        }
    }
}

/// 播放键的读屏名字,按画的符号取。菜单栏面板和灵动岛共用。
enum TransportControlName {
    static func text(_ systemName: String) -> String {
        switch systemName {
        case "backward.fill": return L10n.t("上一首")
        case "forward.fill": return L10n.t("下一首")
        case "play.fill", "pause.fill": return L10n.t("播放/暂停")
        case "shuffle": return L10n.t("随机播放")
        case "repeat.1": return L10n.t("单曲循环")
        case "repeat": return L10n.t("循环播放")
        default: return ""
        }
    }
}

/// 画出来的进度条给读屏的那一份:名字、现在的位置,能拖时可以增减。盖在进度条上,自己不画、不接鼠标。
/// 位置在读屏来问时才算,不跟着逐帧时钟更新(05 章决策 237)。
struct PlaybackProgressAccessibility: NSViewRepresentable {
    let durationMs: Int
    let seekable: Bool
    let positionMs: () -> Int

    func makeNSView(context: Context) -> ElementView { ElementView() }

    func updateNSView(_ nsView: ElementView, context: Context) {
        nsView.durationMs = durationMs
        nsView.seekable = seekable
        nsView.positionMs = positionMs
    }

    final class ElementView: NSView {
        /// 每次增减的幅度,同歌词窗口那根。
        private static let stepMs = 10_000
        var durationMs = 0
        var seekable = false
        var positionMs: () -> Int = { 0 }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { durationMs > 0 }
        override func accessibilityRole() -> NSAccessibility.Role? { .slider }
        override func accessibilityLabel() -> String? { L10n.t("播放进度") }
        override func isAccessibilityEnabled() -> Bool { seekable }
        override func accessibilityValue() -> Any? {
            NotchTimeFormat.mmss(ms: positionMs()) + " / " + NotchTimeFormat.mmss(ms: durationMs)
        }
        override func accessibilityPerformIncrement() -> Bool { step(Self.stepMs) }
        override func accessibilityPerformDecrement() -> Bool { step(-Self.stepMs) }

        private func step(_ delta: Int) -> Bool {
            guard seekable, durationMs > 0 else { return false }
            PlaybackCoordinator.shared.seek(toMs: min(durationMs, max(0, positionMs() + delta)))
            return true
        }
    }
}
