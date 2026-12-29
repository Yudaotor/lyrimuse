import AppKit
import Combine
import LyrimuseCore
import os
import SwiftUI

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "festival-dock-icon")

/// 节日里把程序坞图标换成那个节日的一张,过了换回原图标,没有用户开关。什么时候换由 Core `FestivalDockIcon` 判。
///
/// 程序坞和 Cmd+Tab 里的那张在这里设(`NSApplication.applicationIconImage`),包里的 `AppIcon.icns` 不动,退出后系统自己换回去。
/// 关于页、软件更新页、更新内容窗口(`LyrimuseFestivalAppIcon`)和灵动岛空闲图标(`NotchOwnAppIcon`)照 `inAppIcon` 画同一张;
/// 别处画的 Lyrimuse 图标都从 icns 读,不跟着变(14 章决策 363)。
///
/// `applicationIconImage` 只许在这里写、任何地方不许读:进程里第一次读要在主线程上等 iconservicesagent(14 章决策 211)。
/// 图在后台读、解码成位图,主线程只设一次:把没解码的大图直接交给它,解码会落在主线程上。见 14 章决策 361。
@MainActor
final class FestivalDockIconController: ObservableObject {
    static let shared = FestivalDockIconController()

    /// 图块是 128pt,2x 屏放大时 512 像素也够清楚。
    private nonisolated static let tileSize = NSSize(width: 128, height: 128)
    /// App 里最大画在关于页(96pt,连探出的部分 118pt),2x 屏上 236 像素;小的几档给 1x 屏和小尺寸用。
    private nonisolated static let inAppPixels = [64, 128, 256]
    private static let loadQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.festival-dock-icon", qos: .userInitiated)

    /// App 里跟着换的那几处此刻画什么。
    enum InAppIcon {
        case original
        case pending
        case festival(FestivalArtwork)
    }

    /// 只在真的换了的时候发布:观察它的界面平时不因为它重画。
    @Published private(set) var inAppIcon: InAppIcon = .original

    private var state = FestivalDockIcon()
    /// 图块上此刻是节日图、进度条,还是都没动过。
    private var layers = DockTileLayers()
    private var progressView: DockProgressTileView?
    /// 正显示的那张:「在程序坞显示」重新打开时要再设一次。
    private var image: NSImage?
    private var bitmap: CGImage?
    private var override: AnyCancellable?
    /// 最近一次设图标占了主线程多少毫秒(`debug/state` 读),没设过是 nil。
    private var lastSetMilliseconds: Double?

    /// 启动时调一次,要排在 `setActivationPolicy` 之后。
    func start() {
        guard override == nil else { return }
        let refresh: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        for name in [.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] as [Notification.Name] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: refresh)
        }
        // 睡着跨过零点时,醒来再算一次。
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh)
        // 订阅时先发一次当前值,启动那次就走这里。@Published 在 willSet 时发布,用参数值,别回头读属性。
        override = SeasonalEasterEggState.shared.$override.sink { [weak self] forced in
            MainActor.assumeIsolated { _ = self?.refresh(override: forced) }
        }
    }

    /// 「在程序坞显示」打开之后调。等这一轮事件走完再设,那时新的图块已经建好。
    func dockTileAppeared() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.apply(self.layers.tileAppeared()) }
        }
    }

    /// 播放进度条那份自绘内容(`DockProgressController`):装上或重画,nil 是撤掉、露出节日图或原图标。
    func setProgressOverlay(_ view: DockProgressTileView?) {
        progressView = view
        let op = layers.update(festival: state.shown, overlay: view != nil)
        apply(op ?? (view != nil ? layers.tileAppeared() : nil))
    }

    /// 图块上此刻是什么:`progress` 有进度条,`festival` 节日图,`original` 没动过或已还原。
    var debugTile: String { layers.overlayShown ? "progress" : layers.icon != nil ? "festival" : "original" }

    /// 程序坞图标此刻用的是哪个节日的图,`none` 是原图标。
    var debugFestival: String { state.shown?.rawValue ?? "none" }
    var debugSetMilliseconds: Any { lastSetMilliseconds ?? NSNull() }
    /// 关于页、软件更新页、更新内容窗口此刻画的是哪个节日的图,`none` 是原图标,`pending` 是第一张还没读好。
    var debugInAppIcon: String {
        switch inAppIcon {
        case .original: return "none"
        case .pending: return "pending"
        case let .festival(artwork): return artwork.festival.rawValue
        }
    }

    /// 系统通知(跨天、唤醒、改时区或时间)来的。节日真变了就让设置窗口也重读一遍,关于页的祝福跟图标一起换。
    private func refresh() {
        if refresh(override: SeasonalEasterEggState.shared.override) { SeasonalEasterEggState.shared.objectWillChange.send() }
    }

    /// 返回要不要换图。
    @discardableResult
    private func refresh(override forced: SeasonalEasterEgg.Forced?) -> Bool {
        let step = state.update(to: SeasonalEasterEgg.activeFestival(override: forced, date: Date()))
        perform(step)
        syncInAppIcon(artwork: nil)
        return step != .none
    }

    /// 照 `state` 更新 `inAppIcon`,没变不发布。`artwork` 是刚读好的那张。
    private func syncInAppIcon(artwork: FestivalArtwork?) {
        switch (state.inAppIcon, inAppIcon) {
        case (.original, .original), (.pending, .pending): break
        case (.original, _): inAppIcon = .original
        case (.pending, _): inAppIcon = .pending
        case let (.festival(festival), _):
            if let artwork, artwork.festival == festival { inAppIcon = .festival(artwork) }
        }
    }

    private func perform(_ step: FestivalDockIcon.Step) {
        switch step {
        case .none:
            break
        case let .load(festival):
            Self.loadQueue.async {
                let artwork = Self.loadArtwork(for: festival)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.finishLoading(festival, artwork) }
                }
            }
        case let .show(festival):
            apply(layers.update(festival: festival, overlay: progressView != nil))
            logger.notice("dock icon -> \(festival.rawValue, privacy: .public), main thread \(self.lastSetMilliseconds ?? 0, format: .fixed(precision: 1), privacy: .public) ms")
        case .restore:
            image = nil
            apply(layers.update(festival: nil, overlay: progressView != nil))
            logger.notice("dock icon -> original, main thread \(self.lastSetMilliseconds ?? 0, format: .fixed(precision: 1), privacy: .public) ms")
        }
    }

    private func finishLoading(_ festival: SeasonalEasterEgg.Festival, _ artwork: FestivalArtwork?) {
        if artwork == nil {
            logger.error("dock icon image missing or unreadable: \(FestivalDockIcon.resourceName(for: festival), privacy: .public), keeping the original icon")
        }
        let step = state.loaded(festival, ok: artwork != nil)
        if case .show = step, let artwork {
            bitmap = artwork.bitmap
            image = NSImage(cgImage: artwork.bitmap, size: Self.tileSize)
        }
        perform(step)
        syncInAppIcon(artwork: artwork)
    }

    private func apply(_ op: DockTileLayers.Op?) {
        switch op {
        case nil: break
        case let .setIcon(festival): set(festival == nil ? nil : image)
        case let .showOverlay(base):
            guard let progressView else { return }
            progressView.festivalIcon = base == nil ? nil : bitmap
            progressView.needsDisplay = true
            if NSApp.dockTile.contentView !== progressView { NSApp.dockTile.contentView = progressView }
            NSApp.dockTile.display()
        case .removeOverlay:
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.display()
        }
    }

    private func set(_ image: NSImage?) {
        let start = DispatchTime.now().uptimeNanoseconds
        NSApp.applicationIconImage = image
        lastSetMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    /// 读图、解码、缩好 App 里用的几档(后台线程上调)。读不到或解码失败返回 nil。
    private nonisolated static func loadArtwork(for festival: SeasonalEasterEgg.Festival) -> FestivalArtwork? {
        guard let bitmap = decodedBitmap(for: festival) else { return nil }
        let image = AppIconResolver.prerendered(size: tileSize, pixels: inAppPixels) {
            NSGraphicsContext.current?.cgContext.draw(bitmap, in: $0)
        }
        return FestivalArtwork(festival: festival, bitmap: bitmap, image: image)
    }

    /// 读包里那张图并画成位图(后台线程上调)。读不到或解码失败返回 nil。
    private nonisolated static func decodedBitmap(for festival: SeasonalEasterEgg.Festival) -> CGImage? {
        guard let url = Bundle.main.url(forResource: FestivalDockIcon.resourceName(for: festival), withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let encoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: encoded.width, height: encoded.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(encoded, in: CGRect(x: 0, y: 0, width: encoded.width, height: encoded.height))
        return context.makeImage()
    }
}

/// 后台读好的一张节日图。建好之后不再改,哪条线程上读都行。
struct FestivalArtwork: @unchecked Sendable {
    let festival: SeasonalEasterEgg.Festival
    /// 512 像素的整张。
    let bitmap: CGImage
    /// App 里画的那份:缩好的几档,显示时按实际像素挑最接近的。
    let image: NSImage
}

/// 节日里换成跟程序坞同一张节日图的 Lyrimuse 图标,平时是原图标。只给关于页、软件更新页和更新内容窗口用;
/// 引导、分享图、Discord 和通知预览用 `LyrimuseAppIconImage`,节日里也是原图标(14 章决策 363)。
///
/// 只占 `side` 见方:圆角方块跟原图标一样大,帽子这类配件和图自带的投影伸到外面,外层别裁。
struct LyrimuseFestivalAppIcon: View {
    let side: CGFloat
    /// 给原图标加的软阴影。节日图自带投影,不再叠一层。
    var originalShadow = false
    @ObservedObject private var controller = FestivalDockIconController.shared

    var body: some View {
        Group {
            switch controller.inAppIcon {
            case .original:
                LyrimuseAppIconImage()
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(originalShadow ? 0.14 : 0), radius: 12, y: 6)
            case .pending:
                Color.clear
            case let .festival(artwork):
                let canvas = CGFloat(FestivalDockIcon.inAppCanvasSide(forIconSide: Double(side)))
                Image(nsImage: artwork.image)
                    .resizable()
                    .frame(width: canvas, height: canvas)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}
