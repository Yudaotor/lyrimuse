import AppKit
import LyrimuseCore
import SwiftUI

extension View {
    /// 用 `onTapGesture` 做的整行 / 整块可点:Tab 走得到,按空格跟点一下一样(14 章决策 402)。
    /// 只认空格不认回车,同系统按钮:行里自己的按钮拿着焦点时,回车会往上冒到这一行。
    /// `.activate`:系统的「键盘导航」没开时不进 Tab 顺序、点了也不拿焦点,跟按钮一样。
    func keyboardPressable(_ enabled: Bool = true, action: @escaping () -> Void) -> some View {
        focusable(enabled, interactions: .activate)
            .onKeyPress(.space) {
                guard enabled else { return .ignored }
                action()
                return .handled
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
