import AppKit
import LyrimuseCore
import SwiftUI

/// 挂在 `SecureField` 的 `.background` 上:`pending` 为真时让这个输入框成为所在窗口的第一响应者并全选,做完把 `pending` 置回 false。
/// 窗口不是主窗口(设置窗隐身开着)时照样生效:直接对那扇窗 `makeFirstResponder`,不走发给主窗口的 `selectAll:` 动作。
/// 找输入框的办法同 SwiftUI-Introspect:从挂点往上逐层找跟它叠在同一块位置的 `NSSecureTextField`。
/// 挂点要紧贴输入框本身(在 `.settingsGlassTextField()` 之前),外面那层的内边距会让两块位置对不上。
struct SecureFieldSelectAll: NSViewRepresentable {
    @Binding var pending: Bool
    /// `debug/state` 从这里读输入框此刻的样子;nil = 不登记。
    var probe: SecureFieldProbe?

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        probe?.anchor = view
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        probe?.anchor = view
        guard pending, !view.selecting else { return }
        view.selecting = true
        let binding = $pending
        view.selectAll(retries: 5) {
            view.selecting = false
            binding.wrappedValue = false
        }
    }

    final class AnchorView: NSView {
        fileprivate var selecting = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// 布局还没排好(输入框刚出现、还没进窗口)就隔一拍再找,最多 `retries` 次。
        fileprivate func selectAll(retries: Int, done: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return done() }
                guard let window = self.window, let field = self.secureField() else {
                    if retries > 0 { self.selectAll(retries: retries - 1, done: done) } else { done() }
                    return
                }
                if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
                field.currentEditor()?.selectAll(nil)
                done()
            }
        }

        /// 跟挂点叠在同一块位置的那个密码框(在窗口坐标里两块框相交);找不到为 nil。
        func secureField() -> NSSecureTextField? {
            guard window != nil else { return nil }
            let frame = convert(bounds, to: nil)
            var level: NSView? = superview
            for _ in 0..<6 {
                guard let container = level else { return nil }
                if let field = Self.firstSecureField(in: container, overlapping: frame) { return field }
                level = container.superview
            }
            return nil
        }

        private static func firstSecureField(in view: NSView, overlapping frame: NSRect) -> NSSecureTextField? {
            for child in view.subviews {
                if let field = child as? NSSecureTextField, field.convert(field.bounds, to: nil).intersects(frame) { return field }
                if let found = firstSecureField(in: child, overlapping: frame) { return found }
            }
            return nil
        }
    }
}

/// `debug/state` 读密码框此刻的样子用:只报几个是 / 否,不带框里的字和长度。
@MainActor
final class SecureFieldProbe {
    static let listenBrainzToken = SecureFieldProbe()

    fileprivate(set) weak var anchor: SecureFieldSelectAll.AnchorView?

    /// `present`:输入框在不在页面上;`focused`:是所在窗口的第一响应者;`allSelected`:有字且整段选中;
    /// `matchesSaved`:框里的字(去掉首尾空白)等于 `saved`;`looksLikeToken`:框里是一把完整的 ListenBrainz Token。
    func snapshot(saved: String) -> [String: Any] {
        guard let field = anchor?.secureField() else { return ["present": false] }
        let editor = field.currentEditor() as? NSTextView
        let text = editor?.string ?? field.stringValue
        let length = (text as NSString).length
        let range = editor?.selectedRange()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTrimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["present": true,
                "focused": editor != nil && field.window?.firstResponder === editor,
                "allSelected": length > 0 && range == NSRange(location: 0, length: length),
                "empty": text.isEmpty,
                "matchesSaved": !savedTrimmed.isEmpty && trimmed == savedTrimmed,
                "looksLikeToken": ListenBrainzTokenEdit.looksLikeToken(trimmed)]
    }
}
