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

/// 带图标的菜单里没有自己图标的项(打勾项、灰色说明行)用它当标签:配一张透明占位图,标题才跟带图标的项对齐(系统按分隔线
/// 分段决定留不留图标列,整段没图标就不留)。分节小标题(`Section` 的 `header`)不用,系统本来就不缩进它。占位图跟动作项的图标同一种画法、同样大小。
struct MenuBlankIconLabel: View {
    let title: String

    var body: some View {
        Label { Text(title) } icon: { Image(nsImage: .menuIconBlank) }
    }
}

extension NSImage {
    /// `MenuBlankIconLabel` 的占位图,尺寸取动作项里「移除」那枚。
    @MainActor static let menuIconBlank: NSImage = {
        let size = menuIcon("minus.circle")?.size ?? NSSize(width: 15, height: 15)
        return NSImage(size: size, flipped: false) { _ in true }
    }()
}

extension View {
    /// 动作类右键菜单:每一项带图标(`Button` / `Label` 都要给 `systemImage`,打勾项和说明行用 `MenuBlankIconLabel`)。macOS 27 的菜单默认不画图标,要声明图标和文字都要。
    /// 选取值、靠勾选表示的菜单不配图标,直接用 `.contextMenu`。
    func actionContextMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        contextMenu { items().labelStyle(.titleAndIcon) }
    }
}
