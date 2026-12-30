import AppKit

extension NSMenuItem {
    /// 让这一项的图标在 macOS 27 上也画出来:那一版的菜单默认不画菜单项图标,要逐项声明。更早的系统本来就画,什么都不做。
    /// 接口只在 macOS 27 的 SDK 里有,而正式版用 26 的 SDK 编,所以按名字设(1 = `NSMenuItemImageVisibilityVisible`)。
    func showImageAlways() {
        guard #available(macOS 27.0, *),
              responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        setValue(1, forKey: "preferredImageVisibility")
    }
}
