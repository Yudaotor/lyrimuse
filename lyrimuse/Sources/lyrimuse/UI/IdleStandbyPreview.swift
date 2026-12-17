import AppKit
import LyrimuseCore
import OSLog
import SwiftUI

/// `debug/idle-preview`:单开一扇窗,画宽窗停播页(`IdleStandbyView` 叠在它的背景上),不用真停播、不动歌词窗口。
/// 尺寸、外观、右列摆法、「你的常听」有没有数据、唱片卡放哪首歌都由链接给,外观只设在这扇窗上,摆法不写偏好;按钮点了什么都不做。
/// 带 `invisible=1` 时上屏前压到墙纸后面(场景名 `idle-preview`,窗口 identifier 同名)。
@MainActor
enum IdlePreviewDebug {
    static let scene = "idle-preview"

    private static var window: NSWindow?
    private static var current: LyrimuseDeepLink.IdlePreview?
    private static var closeObserver: NSObjectProtocol?
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "deep-link")

    static func set(_ preview: LyrimuseDeepLink.IdlePreview?) {
        guard let preview else {
            close()
            return
        }
        let size = NSSize(width: preview.width ?? 1288, height: preview.height ?? 740)
        let target = window ?? makeWindow(size: size)
        target.appearance = preview.appearance.map { NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua) } ?? nil
        let track = preview.title.map {
            IdleLastTrack(title: $0, artist: preview.artist ?? "", album: preview.album ?? "",
                          playedAt: preview.playedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
        let override = IdlePreviewOverride(recentStyle: preview.recent.flatMap(RecentListStyle.init(rawValue:)),
                                           hidesWeekArtists: !preview.artists, track: track)
        target.contentView = NSHostingView(rootView: IdlePreviewContent(override: override))
        target.setContentSize(size)
        target.center()
        WindowActivation.hideBeforeShowing(target, scene: scene)
        target.orderFront(nil)
        current = preview
        logger.notice("debug idle preview opened window=\(target.windowNumber, privacy: .public) size=\(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public)")
    }

    private static func makeWindow(size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.identifier = NSUserInterfaceItemIdentifier(scene)
        w.title = "Idle preview"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
                closeObserver = nil
                window = nil
                current = nil
            }
        }
        window = w
        return w
    }

    private static func close() {
        guard let window else { return }
        window.close()
        logger.notice("debug idle preview closed")
    }

    /// `debug/state` 的 `idlePreview`:没开是 null。
    static var state: Any {
        guard let window, let current else { return NSNull() }
        let size = window.contentView?.bounds.size ?? .zero
        return ["windowNumber": window.windowNumber,
                "invisible": WindowActivation.isHidden(window),
                "width": Int(size.width), "height": Int(size.height),
                "appearance": current.appearance ?? "system",
                "recent": current.recent ?? "preference",
                "artists": current.artists,
                "title": current.title ?? NSNull()] as [String: Any]
    }
}

private struct IdlePreviewContent: View {
    let override: IdlePreviewOverride

    var body: some View {
        IdleStandbyView(player: IdlePlaybackActions.player, onResume: {}, onOpenPlayer: {},
                        onOpenAlbum: { _, _, _ in }, onOpenTrack: { _, _ in },
                        onOpenArtist: { LyricsMoreMenuModel.openCatalogPage(title: "", artist: $0, target: .artist) })
            .environment(\.idlePreviewOverride, override)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IdleStandbyBackground(wide: true).ignoresSafeArea())
    }
}
