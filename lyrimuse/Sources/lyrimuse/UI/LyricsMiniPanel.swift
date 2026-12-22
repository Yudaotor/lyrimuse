import AppKit
import Combine
import LyrimuseCore
import os
import SwiftUI

/// 迷你尺寸的歌词窗口:一扇不激活 App 的面板(07 章决策 133)。
///
/// 迷你窗要在每个桌面都出现、能浮在别的 App 的全屏上、点它不抢键盘焦点。SwiftUI 的 `Window` 场景是普通 NSWindow:
/// App 显示在 Dock 里时进不了别人的全屏 Space,点一下也会把 App 切到前台,这两样只有 `.nonactivatingPanel` 的面板做得到。
/// 完整尺寸仍是场景那扇窗,两种形态之间切换是两扇窗交接(`LyricsWindowController.toggleMini`)。
///
/// 不当 key(`becomesKeyOnlyIfNeeded`):点歌词、点播控键都不会把键盘从用户正在用的 App 拿走,代价是迷你时空格 / ← → 不控制播放。
final class LyricsMiniPanel: NSPanel {
    /// 迷你窗内容的最小尺寸(`LyricsWindowController.miniMinSize` 取的就是它)。
    static let minimumContentSize = CGSize(width: 300, height: 110)

    init(frame: NSRect) {
        super.init(contentRect: frame,
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = L10n.t("歌词窗口")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        setFrame(frame, display: false)
    }

    override var canBecomeMain: Bool { false }
}

/// 面板里的 SwiftUI 宿主,认下第一次点击:App 不在前台时 NSHostingView 默认把第一下点击只用来激活 App,控件收不到
/// (同菜单栏面板的 `FirstMouseHostingView`)。
final class LyricsMiniHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 建、放迷你面板。同一时刻最多一扇;关掉之后放掉整棵 SwiftUI 树(播放订阅、逐帧时钟一起停),下次进迷你重建。
@MainActor
enum LyricsMiniPanelHost {
    private(set) static var panel: LyricsMiniPanel?
    private static var closeObserver: NSObjectProtocol?
    private static var captureHideObserver: AnyCancellable?
    /// 切桌面后面板不在当前桌面时重新摆出来(05 章决策 188);面板放掉时一起停。
    private static var spaceGuard: SpaceMembershipGuard?

    /// 建好面板、摆到 `frame`,还不上屏(上屏由调用方决定:交接时先藏在桌面以下再亮出来)。已经有一扇就挪过去。
    static func make(frame: NSRect) -> LyricsMiniPanel {
        if let panel {
            panel.setFrame(frame, display: false)
            return panel
        }
        OpenWindowsObserver.expect("lyrics-mini")
        let panel = LyricsMiniPanel(frame: frame)
        let host = LyricsMiniHostingView(rootView: LyricsWindowView(hostsMiniPanel: true))
        // 尺寸全由我们自己管(摆位、恢复、换屏都是 setFrame),最小尺寸也自己设:让 SwiftUI 按内容推最小尺寸的话,
        // 内容的真实下限比声明的大时它在布局回调里改面板,跟我们的 setFrame 争。
        host.sizingOptions = []
        panel.contentMinSize = LyricsMiniPanel.minimumContentSize
        panel.contentView = host
        panel.setFrame(frame, display: false)
        self.panel = panel
        WindowActivation.hideBeforeShowing(panel, scene: "lyrics-window")
        LyricsMiniPanelAutoHide.shared.attach(panel)
        spaceGuard = SpaceMembershipGuard(window: panel, name: "mini",
                                          hidesInFullScreen: { AppSettings.shared.lyricsWindowMiniHideInFullScreen })
        // 「截屏时隐藏」:订阅时先报一次当前值,建窗即写;之后每次变了直接写、不判等(运行中读回来的 sharingType 不可靠,
        // 同灵动岛 `applyBehaviorSettings`)。关着时回到面板的默认 `.readOnly`。见 07 章决策 209。
        captureHideObserver = AppSettings.shared.$lyricsWindowMiniHideDuringScreenCapture
            .sink { [weak panel] hide in panel?.sharingType = hide ? .none : .readOnly }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { release() } }
        }
        return panel
    }

    /// 直接打开迷你(没有完整那扇窗可以参照):上次的位置,没存过就贴在主屏右上角。已经开着就摆到最前。
    /// 被「暂停时隐藏」「全屏时隐藏」藏着的也摆出来(用户要看);`atLaunch` 是启动重开,规则要藏就只建不上屏(07 章决策 142)。
    static func show(atLaunch: Bool = false) {
        if let panel, panel.isVisible {
            panel.orderFrontRegardless()
            return
        }
        let panel = make(frame: LyricsWindowSession.miniFrameToOpen())
        if atLaunch, LyricsMiniPanelAutoHide.shared.holdAtLaunch() { return }
        LyricsMiniPanelAutoHide.shared.panelShownByUser()
        panel.orderFrontRegardless()
    }

    /// 关掉被规则藏着的面板(要开完整尺寸时),免得规则翻回来又亮出一扇迷你、跟完整那扇同在。
    static func closeHeldPanel() {
        guard let panel, !panel.isVisible, LyricsMiniPanelAutoHide.shared.isHoldingPanel else { return }
        LyricsMiniPanelAutoHide.shared.detach()
        panel.close()
    }

    private static func release() {
        guard let panel, !panel.isVisible else { return }
        LyricsMiniPanelAutoHide.shared.detach()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        captureHideObserver = nil
        spaceGuard?.stop()
        spaceGuard = nil
        panel.contentView = nil
        self.panel = nil
    }
}

/// `debug/lyrics-mini`:不动用户那扇歌词窗口,另开一扇迷你面板验面板自己的行为(上屏、按无边框全屏抬层、「全屏时隐藏」)。
/// 走 `LyricsMiniPanelHost.show` 同一条路;面板挂上来会改写「开着 / 是迷你 / 迷你位置」几个键、换掉歌词窗口登记的那扇和
/// 遥控绑着的控制器,开之前全记下,收掉之后还原。只收这条开的那扇;已经有迷你面板时不开。
@MainActor
enum LyricsMiniPanelDebug {
    private struct Opened {
        weak var panel: NSWindow?
        let defaults: [String: Any]
        weak var sessionWindow: NSWindow?
        weak var remote: AnyObject?
    }

    private static var opened: Opened?
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "deep-link")

    static func set(_ on: Bool) {
        on ? open() : close()
    }

    private static func open() {
        guard LyricsMiniPanelHost.panel == nil else {
            logger.notice("debug lyrics mini skipped, a mini panel already exists")
            return
        }
        let store = UserDefaults.standard
        let saved = LyricsWindowSession.debugMiniPanelKeys.reduce(into: [String: Any]()) { $0[$1] = store.object(forKey: $1) }
        let sessionWindow = LyricsWindowSession.window
        let remote = LyricsWindowRemote.shared.boundController
        LyricsMiniPanelHost.show()
        opened = Opened(panel: LyricsMiniPanelHost.panel, defaults: saved, sessionWindow: sessionWindow, remote: remote)
        logger.notice("debug lyrics mini opened window=\(LyricsMiniPanelHost.panel?.windowNumber ?? 0, privacy: .public)")
    }

    private static func close() {
        guard let opened else { return }
        self.opened = nil
        guard let panel = opened.panel, panel === LyricsMiniPanelHost.panel else {
            logger.notice("debug lyrics mini off: the panel it opened is gone")
            return
        }
        panel.close()
        // 关窗记账(`forgetOpen`)在 willClose 里,面板放掉在下一拍:都过了再还原。
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let store = UserDefaults.standard
                for key in LyricsWindowSession.debugMiniPanelKeys {
                    if let value = opened.defaults[key] { store.set(value, forKey: key) } else { store.removeObject(forKey: key) }
                }
                LyricsWindowSession.window = opened.sessionWindow
                LyricsWindowRemote.shared.rebind(opened.remote)
                logger.notice("debug lyrics mini closed")
            }
        }
    }

    /// `debug/state` 的 `lyricsMiniPanel`:没有面板是 null。`level` 隐身压着时取压下去之前那一层;`heldByRule` 是规则藏着的。
    static var state: Any {
        guard let panel = LyricsMiniPanelHost.panel else { return NSNull() }
        return ["visible": panel.isVisible,
                "level": (WindowActivation.levelBeforeHiding(panel) ?? panel.level).rawValue,
                "invisible": WindowActivation.isHidden(panel),
                "windowNumber": panel.windowNumber,
                "heldByRule": LyricsMiniPanelAutoHide.shared.isHoldingPanel,
                "debugOpened": opened?.panel === panel] as [String: Any]
    }
}
