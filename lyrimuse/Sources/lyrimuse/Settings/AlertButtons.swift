import AppKit

/// `NSAlert` 的按钮一律经这几个加:不加按钮时系统补的那颗、Esc 归哪颗都按系统语言认,跟界面语言不一致就对不上。
/// 先加的排第一,`runModal()` 按加的先后返回。见 14 章决策 407。
@MainActor
extension NSAlert {
    /// 回车触发的那颗,最先加。
    func addDefaultButton(_ title: String) {
        addButton(withTitle: title).keyEquivalent = "\r"
    }

    /// 会删东西的那颗:标红,不接回车。
    func addDestructiveButton(_ title: String) {
        let button = addButton(withTitle: title)
        button.hasDestructiveAction = true
        button.keyEquivalent = ""
    }

    func addCancelButton(_ title: String = L10n.t("取消")) {
        addButton(withTitle: title).keyEquivalent = "\u{1b}"
    }

    /// 只有一颗「好」的提示。
    static func notice(_ message: String, detail: String = "") -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addDefaultButton(L10n.t("好"))
        return alert
    }
}
