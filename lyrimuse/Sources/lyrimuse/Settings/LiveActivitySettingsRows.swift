import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 实时活动在界面上用的名字和图标,设置分段、面板格子、右键菜单都取这一份。
enum LiveActivitySurface {
    static let symbolName = "capsule.inset.filled"
    static var title: String { L10n.t("实时活动") }
}

/// 有没有哪块屏中间是摄像头孔(系统灵动岛就在那里)。只有「实时活动」那一段露面时才有人看它。
@MainActor
final class IslandScreenObserver: ObservableObject {
    @Published private(set) var hasIslandScreen = IslandScreenObserver.current()
    private var observers: [AnyCancellable] = []

    init() {
        let center = NotificationCenter.default
        observers = [NSApplication.didChangeScreenParametersNotification, NotchLyricsWindowController.debugGeometryChanged].map {
            center.publisher(for: $0).receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }
        }
    }

    private func refresh() {
        let value = Self.current()
        if value != hasIslandScreen { hasIslandScreen = value }
    }

    private static func current() -> Bool {
        NSScreen.screens.contains { NotchLyricsWindowController.geometry(for: $0).island.isIsland }
    }
}

/// 「实时活动」那一段开关下面的提示,同时最多一条;没有要说的时整张卡不出现。
struct LiveActivityNoticeCard: View {
    @StateObject private var islandScreens = IslandScreenObserver()
    @ObservedObject private var controller = LiveActivityController.shared
    @ObservedObject private var settings = AppSettings.shared

    private var notice: LiveActivityDebug.Notice? {
        if let shown = controller.noticeOverride { return shown }
        guard settings.showLiveActivity else { return nil }
        if let shown = controller.notice { return shown }
        return islandScreens.hasIslandScreen && settings.notchOverlayEnabled ? .overlap : nil
    }

    var body: some View {
        if let notice {
            SettingsCard(cornerRadius: 18) {
                switch notice {
                case .systemOff:
                    SettingsRow(icon: "bell.slash", title: L10n.t("系统设置中已关闭 Lyrimuse 的实时活动")) {
                        Button(L10n.t("打开系统设置")) { controller.openSystemSettings() }
                    }
                case .dismissed:
                    SettingsRow(icon: "xmark.circle", title: L10n.t("实时活动已手动关闭")) {
                        Button(L10n.t("重新显示")) { controller.showAgain() }
                    }
                case .needsWindow:
                    SettingsRow(icon: "info.circle", title: L10n.t("打开悬浮歌词或灵动岛后可用")) { EmptyView() }
                case .overlap:
                    SettingsRow(icon: "info.circle", title: L10n.t("内建屏幕上会与灵动岛歌词重叠")) { EmptyView() }
                }
            }
        }
    }
}
