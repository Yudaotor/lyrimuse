import AppKit

// Dock 图标右键菜单里 App 自己的那几条:歌词窗口、歌词管理、设置、Last.fm,连着 ListenBrainz 时再加一条。前三条的先后跟
// 菜单栏右键菜单一致。开着的窗口列表、「选项」子菜单、隐藏和退出由 AppKit 接在下面,这里不画。
//
// 跟 MenuBarStatusMenu 分成两个类:`applicationDockMenu(_:)` 每次右键都重新要一份,不需要 delegate 重建,也没有状态开关和子菜单。
@MainActor
final class DockMenuController: NSObject {
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(item(L10n.t("歌词窗口…"), symbol: "text.quote",
                          selector: #selector(openLyricsWindow)))
        menu.addItem(item(L10n.t("歌词管理…"), symbol: "music.note.list",
                          selector: #selector(openLyricsManager)))
        menu.addItem(item(L10n.t("设置…"), symbol: "gearshape",
                          selector: #selector(openSettings)))
        // Last.fm 用品牌图标(`lastfmBadgeImage`)。固定入口:没连也指向设置里那一页,那页自带连接引导,所以不显示账号名。
        menu.addItem(item("Last.fm", image: lastfmBadgeImage,
                          selector: #selector(openLastfm)))
        // ListenBrainz 只在连着时出现:Last.fm 那条是固定入口、没连也指向连接引导,这条是给已连上的人直达 ListenBrainz 页,
        // 不随统计来源换掉 Last.fm 那条(12 章决策 131)。判据同侧栏「关联平台」里 ListenBrainz 算连着。
        if Self.listsListenBrainz(config: .shared) {
            menu.addItem(item("ListenBrainz", image: listenBrainzBadgeImage,
                              selector: #selector(openListenBrainz)))
        }
        return menu
    }

    /// Dock 菜单里有没有 ListenBrainz 那一条:连着(存着令牌)才有。
    static func listsListenBrainz(config: ConfigStore) -> Bool {
        config.isListenBrainzConfigured
    }

    private func item(_ title: String, symbol: String, selector: Selector) -> NSMenuItem {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        return makeItem(title, image: image, selector: selector)
    }

    /// 品牌图标是按原图尺寸载进来的共享图,菜单照图自己的尺寸画:这里另画一张 `brandIconSize` 见方的,不动共享那张。
    /// Last.fm 那张四角是不透明的白,按圆角裁掉(比例同 `lastfmBadge`),不然深色菜单上露四个白点。
    private func item(_ title: String, image: NSImage, selector: Selector) -> NSMenuItem {
        let size = NSSize(width: Self.brandIconSize, height: Self.brandIconSize)
        let icon = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.22, yRadius: rect.width * 0.22).addClip()
            image.draw(in: rect)
            return true
        }
        return makeItem(title, image: icon, selector: selector)
    }

    private static let brandIconSize: CGFloat = 16

    private func makeItem(_ title: String, image: NSImage?, selector: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        menuItem.target = self
        menuItem.isEnabled = true
        menuItem.image = image
        menuItem.showImageAlways()
        return menuItem
    }

    // 下面几个动作都走 AppActions——那几个闭包里已经带了 NSApp.activate(ignoringOtherApps:),
    // 这里不需要另外激活一次(跟 MenuBarStatusMenu 里同名动作同一个理由)。
    @objc private func openSettings() { AppActions.shared.openSettings?() }
    @objc private func openLyricsManager() { AppActions.shared.openLyricsManager?() }
    @objc private func openLyricsWindow() { AppActions.shared.openLyricsWindow?() }

    @objc private func openLastfm() {
        AppActions.shared.requestSettings(.account(.lastfm))
        AppActions.shared.openSettings?()
    }

    @objc private func openListenBrainz() {
        AppActions.shared.requestSettings(.account(.listenBrainz))
        AppActions.shared.openSettings?()
    }
}
