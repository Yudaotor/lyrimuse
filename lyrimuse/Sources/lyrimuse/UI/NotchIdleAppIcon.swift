import AppKit
import LyrimuseCore
import SwiftUI

/// 灵动岛没有曲目时左耳那枚 App 图标的**位图缓存**(现象是「左边那个图标很有锯齿感」)。
///
/// 别直接 `Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()` 缩到 26pt:
/// `.icns` 里最大那张 1024px 位图被 SwiftUI 一步缩到 ~52px,走的是普通线性采样 —— 二十倍的
/// 缩放没有面积平均,圆角与音符边缘就是一圈台阶。这里改成**按目标像素尺寸预先光栅化一次**:
/// 在 px×px 的 CoreGraphics 位图上用 `.high` 插值把源图画进去(AppKit 会按目标像素挑最合适的
/// 那档位图再缩,Lanczos 级别的重采样把边缘摊平),视图层拿 `Image(decorative:scale:)` 逐像素
/// 贴上去、不再有任何运行期缩放。同一个像素边长只算一次;图标在进程生命周期内不会变,缓存
/// 不需要失效。key 用像素边长而不是 pt:2x / 3x 屏各自一份,外接 1x 屏也对。
///
/// 同一套光栅化也给「发现新播放器」提示用:被动提示挂着时左耳换成**那个播放器**的图标
/// (`NotchIdleEarIconHost`),同样的 26pt、同样的锯齿问题,所以走同一个函数,只是源图换成
/// `AppIconResolver.icon(forBundleID:)`、缓存 key 多一段 bundle id。Lyrimuse 自己那枚走 `NotchOwnAppIcon`。
@MainActor
enum NotchIdleAppIcon {
    private static var cache: [String: (source: NSImage, bitmap: CGImage)] = [:]

    /// 任意一张 App 图标按目标像素边长预先光栅化一次。`cacheKey` 按 bundle id 分开,像素边长再叠进 key:2x / 3x 屏各自一份。
    /// 命中还要源图是同一个对象:App 换了图标,`AppIconCache` 重读后给的是新图,这里跟着重画(14 章决策 324)。
    static func bitmap(of source: NSImage, cacheKey: String, pixelSide: Int) -> CGImage? {
        // 占位图不进缓存:按 bundle id 缓存下来,读好之后也一直是空的。
        guard pixelSide > 0, source !== AppIconCache.pendingPlaceholder else { return nil }
        let key = "\(cacheKey)@\(pixelSide)"
        if let hit = cache[key], hit.source === source { return hit.bitmap }
        guard let image = rasterize(source, pixelSide: pixelSide) else { return nil }
        cache[key] = (source, image)
        return image
    }

    /// 把节日图画成 `pixelSide` 见方的一格用的位图(画布比那一格大一圈,见 `FestivalDockIcon.rasterLayout`)。哪条线程上调都行。
    nonisolated static func rasterize(_ artwork: FestivalArtwork, pixelSide: Int) -> CGImage? {
        guard pixelSide > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let layout = FestivalDockIcon.rasterLayout(pixelSide: pixelSide, festival: artwork.festival)
        guard let ctx = CGContext(data: nil, width: layout.canvas, height: layout.canvas, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        // 画布原点在左下,往下挪是减。
        ctx.draw(artwork.bitmap, in: CGRect(x: layout.origin, y: layout.origin - Double(layout.drop), width: layout.side, height: layout.side))
        return ctx.makeImage()
    }

    /// 把 `source` 画进 px×px 的位图。只碰传进来的图和自己建的画布,哪条线程上调都行。
    nonisolated static func rasterize(_ source: NSImage, pixelSide: Int) -> CGImage? {
        guard pixelSide > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        gc.imageInterpolation = .high
        source.draw(in: CGRect(x: 0, y: 0, width: pixelSide, height: pixelSide),
                    from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

/// Lyrimuse 自己的图标(没有曲目时左耳那枚):包里的 `AppIcon.icns` 在后台读、按像素边长光栅化,好了回主线程放进
/// `bitmaps`,观察它的视图跟着重画;还没好时 `bitmap(for:pixelSide:)` 返回 nil,那一格先空着。
/// 节日里换成跟程序坞同一张节日图(`FestivalDockIconController.inAppIcon`,14 章决策 363),新的没画好时照旧给手上那张。
///
/// 别在主线程上读 `NSApplication.applicationIconImage`:进程里第一次读要同步等 iconservicesagent 回话,
/// 刚登录、系统还忙的机器上能卡住十几秒(05 章决策 154)。
@MainActor
final class NotchOwnAppIcon: ObservableObject {
    static let shared = NotchOwnAppIcon()

    /// 一份位图:哪个节日的(nil 是原图标)、按多大的一格画。
    struct Key: Hashable {
        let festival: SeasonalEasterEgg.Festival?
        let pixelSide: Int
    }

    @Published private(set) var bitmaps: [Key: CGImage] = [:]
    /// 每份位图只派一次后台读;读不出来(包里没有图标)就一直空着,不反复派。
    private var reads: [Key: SingleFlightBackgroundRead<CGImage?>] = [:]
    /// 每个像素边长此刻要的是哪一份。
    private var wanted: [Int: Key] = [:]
    /// 最近一次交给视图的是哪一份(`debug/state` 读),没画过是 nil。
    private var lastDrawn: Key?

    /// 没有曲目时左耳最近画的是哪个节日的图,`none` 是原图标,没画过是 null。
    var debugFestival: Any { lastDrawn.map { $0.festival?.rawValue ?? "none" } ?? NSNull() }

    /// `icon` 该画的那张。有就返回;没有就派一次后台读,这次先返回同一尺寸手上还有的那张,一张都没有时返回 nil。
    /// 节日图比 `pixelSide` 大一圈(`FestivalDockIcon.rasterLayout`),要居中贴。
    func bitmap(for icon: FestivalDockIconController.InAppIcon, pixelSide: Int) -> CGImage? {
        let artwork: FestivalArtwork?
        switch icon {
        case .pending: return nil
        case .original: artwork = nil
        case let .festival(festival): artwork = festival
        }
        let key = Key(festival: artwork?.festival, pixelSide: pixelSide)
        wanted[pixelSide] = key
        if let hit = bitmaps[key] {
            lastDrawn = key
            return hit
        }
        load(key, artwork: artwork)
        return bitmaps.first { $0.key.pixelSide == pixelSide }?.value
    }

    private func load(_ key: Key, artwork: FestivalArtwork?) {
        guard key.pixelSide > 0, reads[key] == nil else { return }
        let read = SingleFlightBackgroundRead<CGImage?>()
        reads[key] = read
        read.start(priority: .userInitiated, read: {
            if let artwork { return NotchIdleAppIcon.rasterize(artwork, pixelSide: key.pixelSide) }
            return AppIconResolver.bundledOwnIcon().flatMap { NotchIdleAppIcon.rasterize($0, pixelSide: key.pixelSide) }
        }) { [weak self] image in
            self?.finish(key, image)
        }
    }

    /// 画的期间节日又变了的,这份不用。换上之后同一尺寸的旧图扔掉,再要时重读。
    private func finish(_ key: Key, _ image: CGImage?) {
        guard let image else { return }
        guard wanted[key.pixelSide] == key else {
            reads[key] = nil
            return
        }
        var next = bitmaps
        for old in next.keys where old.pixelSide == key.pixelSide {
            next[old] = nil
            reads[old] = nil
        }
        next[key] = image
        bitmaps = next
    }
}

/// `NotchOwnAppIcon` 的那一格:位图到了才画,之前空着(外面的 frame 照旧占位,布局不跳)。
struct NotchOwnAppIconImage: View {
    @ObservedObject private var icon = NotchOwnAppIcon.shared
    @ObservedObject private var festival = FestivalDockIconController.shared
    let pixelSide: Int
    let scale: CGFloat

    var body: some View {
        if let bitmap = icon.bitmap(for: festival.inAppIcon, pixelSide: pixelSide) {
            Image(decorative: bitmap, scale: scale)
        }
    }
}
