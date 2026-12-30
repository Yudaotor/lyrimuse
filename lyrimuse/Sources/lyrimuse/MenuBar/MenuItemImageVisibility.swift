import AppKit
import SwiftUI

extension NSMenuItem {
    /// 让这一项的图标在 macOS 27 上也画出来:那一版的菜单默认不画菜单项图标,要逐项声明。更早的系统本来就画,什么都不做。
    /// 接口只在 macOS 27 的 SDK 里有,而正式版用 26 的 SDK 编,所以按名字设(1 = `NSMenuItemImageVisibilityVisible`)。
    func showImageAlways() {
        guard #available(macOS 27.0, *),
              responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        setValue(1, forKey: "preferredImageVisibility")
    }
}

extension NSImage {
    /// 菜单项前面的图标;名字是空串(不配图标的项)时是 nil。`textformat` 这一族在中日韩系统上会画成汉字(「格式」「大小」),
    /// 又宽又不像图标,钉成拉丁样式;`character.bubble` 照旧跟系统语言。
    @MainActor static func menuIcon(_ name: String, pointSize: CGFloat = 14) -> NSImage? {
        guard !name.isEmpty, let image = symbol(named: name, pointSize: pointSize, weight: .regular) else { return nil }
        return name.hasPrefix("textformat") ? image.withLocale(Locale(identifier: "en")) : image
    }
}

extension View {
    /// 动作类右键菜单:每一项带图标(`Button` / `Label` 都要给 `systemImage`)。macOS 27 的菜单默认不画图标,要声明图标和文字都要。
    /// 选取值、靠勾选表示的菜单不配图标,直接用 `.contextMenu`。
    func actionContextMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        contextMenu { items().labelStyle(.titleAndIcon) }
    }
}
