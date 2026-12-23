import AppKit
import Combine
import LyrimuseCore

/// 菜单栏图标「App 图标」那一款画的图:包里的 `AppIcon.icns`,节日里换成跟程序坞同一张(`FestivalDockIconController.inAppIcon`)。
/// 彩色,不是模板图,不跟菜单栏明暗染色。多大、怎么摆在 Core `MenuBarAppIconLayout`(见 06 章决策 131)。
///
/// 读图、按像素缩小在后台做,跟灵动岛空闲图标同一套(`NotchOwnAppIcon`,这里另开一份:尺寸不同,`debug/state` 也各报各的)。
/// 没画好时给同样大小的空图,占位不变;换图时新的没画好先用旧的。没人要过图就什么都不读。
@MainActor
final class MenuBarAppIcon: ObservableObject {
    static let shared = MenuBarAppIcon()

    /// 图换了(读好了、进出节日)之后在主队列发一次;不观察 `objectWillChange` 的 AppKit 一侧订它,再调 `image(size:)` 取新的。
    let changes = PassthroughSubject<Void, Never>()

    /// 歌词旁那枚里还没放到的那一截的不透明度。比封面那一档高:原图标是浅粉色,再淡在浅色菜单栏上就看不见了。
    static let unplayedOpacity: CGFloat = 0.55

    private static let backings = [1, 2]
    private let bitmaps = NotchOwnAppIcon()
    private var made: [MenuBarIconSize: (parts: [CGImage], image: NSImage)] = [:]
    private var blanks: [MenuBarIconSize: NSImage] = [:]
    private var observers: Set<AnyCancellable> = []

    private init() {
        // 两边都在写入前发布,挪到下一轮主队列再通知,那时读到的才是新值。
        FestivalDockIconController.shared.$inAppIcon.dropFirst().map { _ in () }
            .merge(with: bitmaps.$bitmaps.dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.objectWillChange.send()
                self?.changes.send()
            }
            .store(in: &observers)
    }

    /// 图没换时返回同一个实例:歌词旁那枚按实例判要不要重画。
    func image(size: MenuBarIconSize) -> NSImage {
        let layout = MenuBarAppIconLayout(scale: Double(size.scale))
        let icon = FestivalDockIconController.shared.inAppIcon
        // 每一档都要一遍,别在缺一档时提前停:没要过的不会派后台读。
        let parts = Self.backings.map { bitmaps.bitmap(for: icon, pixelSide: layout.pixelSide(backing: $0)) }.compactMap { $0 }
        guard parts.count == Self.backings.count else { return made[size]?.image ?? blank(size, layout) }
        if let hit = made[size], zip(hit.parts, parts).allSatisfy({ $0 === $1 }) { return hit.image }
        let image = NSImage(size: NSSize(width: layout.width, height: layout.height))
        for (backing, bitmap) in zip(Self.backings, parts) {
            guard let composed = Self.compose(bitmap, layout: layout, backing: backing) else { continue }
            let rep = NSBitmapImageRep(cgImage: composed)
            rep.size = image.size
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        made[size] = (parts, image)
        return image
    }

    private func blank(_ size: MenuBarIconSize, _ layout: MenuBarAppIconLayout) -> NSImage {
        if let hit = blanks[size] { return hit }
        let image = NSImage(size: NSSize(width: layout.width, height: layout.height), flipped: false) { _ in true }
        blanks[size] = image
        return image
    }

    /// 逐像素贴,不缩放;节日图比画布大的那一圈(两侧的投影)裁掉。
    private static func compose(_ bitmap: CGImage, layout: MenuBarAppIconLayout, backing: Int) -> CGImage? {
        let canvas = layout.canvas(backing: backing)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none
        let origin = layout.bitmapOrigin(bitmapSide: bitmap.width, backing: backing)
        ctx.draw(bitmap, in: CGRect(x: origin.x, y: origin.y, width: bitmap.width, height: bitmap.height))
        return ctx.makeImage()
    }
}
