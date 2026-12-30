import AppKit
import LyrimuseCore

/// 调试深链 `debug/touchbar-more-layout`:另建一份「更多」页(七项全放,够占满整条的宽时带上时间,不碰展开条上那一份),放进系统排触控栏用的
/// `NSTouchBarViewController`(私有类,系统模态条里排的也是它),按给的宽离屏排一次,报每项系统给没给显示、左缘和宽。
/// 没有触控栏模拟器、虚拟触控栏又不重排换上去的那一页时,验「放不放得下、放不下先藏哪项」靠它(17 章决策 62)。
/// 私有类不在时报 `available: false`。
@MainActor
enum TouchBarMorePageLayoutProbe {
    @MainActor
    private final class Source: NSObject, NSTouchBarDelegate {
        let page = TouchBarMorePageBar()

        func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
            page.makeItem(for: identifier)
        }
    }

    /// `imageDirectory` 非 nil 时每个宽另存一张排好的样子(`touchbar-more-layout-<宽>.png`,黑底,只看排版)。
    static func run(widths: [Double], imageDirectory: URL?) -> [String: Any] {
        guard let controllerClass = NSClassFromString("NSTouchBarViewController") as? NSViewController.Type else {
            return ["available": false]
        }
        return ["available": true, "layouts": widths.map {
            layout(width: $0, controllerClass: controllerClass, imageDirectory: imageDirectory)
        }]
    }

    /// 标识去掉 App 前缀,`debug/state` 和这里的结果都用它。
    static func shortName(_ identifier: NSTouchBarItem.Identifier) -> String {
        let prefix = "me.yudaotor.lyrimuse.touchbar."
        return identifier.rawValue.hasPrefix(prefix) ? String(identifier.rawValue.dropFirst(prefix.count)) : identifier.rawValue
    }

    /// 排好的样子画到黑底上(触控栏的底色;视图本身是透明底)。
    private static func blackBackedPNG(of view: NSView) -> Data? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: out) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let rect = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.black.setFill()
        rect.fill()
        rep.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }

    private static func layout(width: Double, controllerClass: NSViewController.Type, imageDirectory: URL?) -> [String: Any] {
        let source = Source()
        source.page.forcesAllItems = true
        source.page.placement = (fullWidth: width >= TouchBarMorePage.fullPageWidth(escapeKey: false), escapeKey: false)
        source.page.refreshStates()
        let identifiers = source.page.identifiers()
        let bar = NSTouchBar()
        bar.delegate = source
        bar.defaultItemIdentifiers = identifiers
        let controller = controllerClass.init(nibName: nil, bundle: nil)
        controller.setValue([bar], forKey: "touchBars")
        let frame = NSRect(x: 0, y: 0, width: width, height: TouchBarLyricsCell.barHeight)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        controller.view.frame = frame
        window.contentView = controller.view
        controller.view.layoutSubtreeIfNeeded()
        let items = identifiers.map { identifier -> [String: Any] in
            let box = bar.item(forIdentifier: identifier)?.view?.superview
            let rect = box.map { $0.convert($0.bounds, to: nil) } ?? .zero
            let shown = box.map { !$0.isHidden && $0.superview != nil && rect.width > 0 } ?? false
            return ["id": shortName(identifier), "shown": shown, "x": Double(rect.minX), "width": Double(rect.width)]
        }
        var result: [String: Any] = ["width": width, "items": items]
        if let imageDirectory, let png = blackBackedPNG(of: controller.view) {
            let url = imageDirectory.appendingPathComponent("touchbar-more-layout-\(Int(width)).png")
            if FileIO.write(png, to: url) { result["image"] = url.path }
        }
        window.contentView = nil
        withExtendedLifetime(source) {}
        return result
    }
}
