import AppKit
import Combine
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "festival-dock-icon")

/// 节日里把程序坞图标换成那个节日的一张,过了换回原图标,没有用户开关。什么时候换由 Core `FestivalDockIcon` 判。
///
/// 只换程序坞和 Cmd+Tab 里的那张(`NSApplication.applicationIconImage`),包里的 `AppIcon.icns` 不动,别处画的 Lyrimuse 图标
/// 都从 icns 读,不跟着变。退出后系统自己换回包里的图标。
///
/// `applicationIconImage` 只许在这里写、任何地方不许读:进程里第一次读要在主线程上等 iconservicesagent(14 章决策 211)。
/// 图在后台读、解码成位图,主线程只设一次:把没解码的大图直接交给它,解码会落在主线程上。见 14 章决策 361。
@MainActor
final class FestivalDockIconController {
    static let shared = FestivalDockIconController()

    /// 图块是 128pt,2x 屏放大时 512 像素也够清楚。
    private static let tileSize = NSSize(width: 128, height: 128)
    private static let loadQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.festival-dock-icon", qos: .userInitiated)

    private var state = FestivalDockIcon()
    /// 正显示的那张:「在程序坞显示」重新打开时要再设一次。
    private var image: NSImage?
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
            MainActor.assumeIsolated { self?.refresh(override: forced) }
        }
    }

    /// 「在程序坞显示」打开之后调。等这一轮事件走完再设,那时新的图块已经建好。
    func dockTileAppeared() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.perform(self.state.dockTileAppeared()) }
        }
    }

    /// 程序坞图标此刻用的是哪个节日的图,`none` 是原图标。
    var debugFestival: String { state.shown?.rawValue ?? "none" }
    var debugSetMilliseconds: Any { lastSetMilliseconds ?? NSNull() }

    private func refresh() {
        refresh(override: SeasonalEasterEggState.shared.override)
    }

    private func refresh(override forced: SeasonalEasterEgg.Forced?) {
        perform(state.update(to: SeasonalEasterEgg.activeFestival(override: forced, date: Date())))
    }

    private func perform(_ step: FestivalDockIcon.Step) {
        switch step {
        case .none:
            break
        case let .load(festival):
            Self.loadQueue.async {
                let bitmap = Self.decodedBitmap(for: festival)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.finishLoading(festival, bitmap) }
                }
            }
        case let .show(festival):
            set(image)
            logger.notice("dock icon -> \(festival.rawValue, privacy: .public), main thread \(self.lastSetMilliseconds ?? 0, format: .fixed(precision: 1), privacy: .public) ms")
        case .restore:
            image = nil
            set(nil)
            logger.notice("dock icon -> original, main thread \(self.lastSetMilliseconds ?? 0, format: .fixed(precision: 1), privacy: .public) ms")
        }
    }

    private func finishLoading(_ festival: SeasonalEasterEgg.Festival, _ bitmap: CGImage?) {
        if bitmap == nil {
            logger.error("dock icon image missing or unreadable: \(FestivalDockIcon.resourceName(for: festival), privacy: .public), keeping the original icon")
        }
        let step = state.loaded(festival, ok: bitmap != nil)
        if case .show = step, let bitmap { image = NSImage(cgImage: bitmap, size: Self.tileSize) }
        perform(step)
    }

    private func set(_ image: NSImage?) {
        let start = DispatchTime.now().uptimeNanoseconds
        NSApp.applicationIconImage = image
        lastSetMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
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
