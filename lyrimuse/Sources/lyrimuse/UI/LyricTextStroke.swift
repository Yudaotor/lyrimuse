import Accelerate
import AppKit
import LyrimuseCore
import SwiftUI

// 悬浮窗背景透明、文字直接叠在桌面内容上,描一圈边字才认得出来。
//
// 描边只取决于字的形状:剪影高斯模糊往外胀一圈,再把透明度拉成实心、外沿留一像素过渡
// (`LyricsTextStrokeMetrics.alphaRamp`)。图层行(`OverlayRowRaster`)和这里的 SwiftUI 文字用同一段
// `LyricStrokeMask.expand`,都在 CPU 上算好一张图再贴。别用 SwiftUI 的 Canvas 加 `.blur` 现算:那条路走系统的
// GPU 渲染器,换一句进程内存冲高几十 MB(见 04 章决策 150)。

/// 给内容描边。字色由这一层给(`ink`),内容自己不写颜色:显示的那份用 `ink`,剪影用实色、`ink` 的透明度乘进模糊结果。
/// 所以换颜色不重画剪影;离屏画半透明的混排文字时,换了字体的那几个字透明度会乘两次,实色剪影也绕开了它。
/// `ink` 为 nil:内容自己带颜色,剪影原样用它。
private struct LyricTextStroke<Content: View, Silhouette: View>: View {
    let content: Content
    let silhouette: Silhouette
    let width: CGFloat
    let color: Color
    let ink: Color?
    @Environment(\.self) private var environment

    var body: some View {
        content
            // 描边往外胀,四周留出对应的空间,不然胀出去的部分被裁掉。剪影那份要有一模一样的一道(见 `LyricStrokeRaster`)。
            .padding(width * 2)
            .background {
                LyricStrokeImage(silhouette: silhouette, width: width, color: color,
                                 opacity: ink.map { Double($0.resolve(in: environment).opacity) } ?? 1)
            }
    }
}

/// 垫在字下面的那张描边图。只在剪影、粗细、尺寸、屏幕比例或排版环境变了时重画;描边颜色贴图时才上,换色不重画。
private struct LyricStrokeImage<Silhouette: View>: View {
    let silhouette: Silhouette
    let width: CGFloat
    let color: Color
    let opacity: Double
    @Environment(\.displayScale) private var scale
    @Environment(\.multilineTextAlignment) private var alignment
    @Environment(\.layoutDirection) private var direction
    @Environment(\.locale) private var locale
    @State private var store = LyricStrokeStore()

    var body: some View {
        LyricStrokeRaster(silhouette: silhouette, width: width, opacity: opacity, scale: scale,
                          alignment: alignment, direction: direction, locale: locale, store: store)
            .foregroundStyle(color)
    }
}

/// 上一次画好的图。`version` 是画它时的那次内容。
@MainActor private final class LyricStrokeStore {
    var version: AnyObject?
    var size = CGSize.zero
    var image: CGImage?
}

private struct LyricStrokeRaster<Silhouette: View>: View {
    let silhouette: Silhouette
    let width: CGFloat
    let opacity: Double
    let scale: CGFloat
    let alignment: TextAlignment
    let direction: LayoutDirection
    let locale: Locale
    let store: LyricStrokeStore

    private final class Version {}

    var body: some View {
        // body 只在上面哪个字段变了时才跑,每跑一次就是新内容;只是挪了位置时 GeometryReader 自己重排,版本不变、不重画。
        let version = Version()
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            if let image = image(version, size: proxy.size, origin: origin) {
                Image(decorative: image, scale: scale)
                    .renderingMode(.template)
                    .offset(x: Self.snap(origin.x, scale), y: Self.snap(origin.y, scale))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 图摆到整像素上,不重采样。
    private static func snap(_ v: CGFloat, _ scale: CGFloat) -> CGFloat { (v * scale).rounded() / scale - v }

    private func image(_ version: Version, size: CGSize, origin: CGPoint) -> CGImage? {
        if store.version !== version || store.size != size {
            store.version = version
            store.size = size
            store.image = render(size: size, origin: origin)
        }
        return store.image
    }

    private func render(size: CGSize, origin: CGPoint) -> CGImage? {
        guard scale > 0, size.width.isFinite, size.height.isFinite else { return nil }
        // 取整可能把右、下边各推出去一像素。
        let w = Int((size.width * scale).rounded(.up)) + 1, h = Int((size.height * scale).rounded(.up)) + 1
        guard w > 1, h > 1, w < 16384, h < 16384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = ctx.data else { return nil }
        let x = LyricStrokeMask.placement(origin.x, scale: scale), y = LyricStrokeMask.placement(origin.y, scale: scale)
        let canvas = CGSize(width: (x.pixel + CGFloat(w)) / scale, height: (y.pixel + CGFloat(h)) / scale)
        // 剪影必须跟正文同一道 `.padding`、同一个宽度:撑满提议宽度的内容(折行的逐词行)靠边排时,差一圈留白描边就甩到一侧。
        let renderer = ImageRenderer(content: silhouette
            .foregroundStyle(.black)
            .padding(width * 2)
            .frame(width: size.width, height: size.height)
            .padding(.leading, x.origin)
            .padding(.top, y.origin)
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            .environment(\.multilineTextAlignment, alignment)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, direction))
        renderer.proposedSize = ProposedViewSize(canvas)
        renderer.scale = scale
        // 用 `render` 画进自己的位图:取 `cgImage` 会走 GPU 渲染器。
        renderer.render(rasterizationScale: scale) { _, draw in
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -x.pixel / scale, y: 0)
            draw(ctx)
        }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        var mask = LyricStrokeMask.expand(px, width: w, height: h, sigma: width, scale: scale, opacity: opacity)
        var full: Float = 255
        vDSP_vsmul(mask, 1, &full, &mask, 1, vDSP_Length(w * h))
        vDSP_vfixru8(mask, 1, px, 1, vDSP_Length(w * h))
        return ctx.makeImage()
    }
}

/// 歌词文字的描边,外加彩虹:开着彩虹时内容只当蒙版(`rainbowFill`),描边的剪影另拿一份内容本身画
/// (剪影画不出彩虹底下那块 AppKit 视图)。没开彩虹时就是 `lyricsTextStroke`。
struct LyricStrokeRainbow<Content: View>: View {
    let rainbow: Bool
    let flowing: Bool
    let strokeEnabled: Bool
    let strokeWidth: OverlayTextStrokeWidth
    let strokeColor: Color
    let ink: Color
    let content: Content

    var body: some View {
        if rainbow {
            content
                .foregroundStyle(ink)
                .rainbowFill(true, flowing: flowing)
                .lyricsTextStroke(strokeEnabled, width: strokeWidth, color: strokeColor, silhouetteInk: ink) { content }
        } else {
            content.lyricsTextStroke(strokeEnabled, width: strokeWidth, color: strokeColor, ink: ink)
        }
    }
}

// 设置页预览、悬浮歌词编辑台、主题卡和真窗口共用这一份。
extension View {
    /// `ink` 是字色,内容自己别再写 `foregroundStyle`(见 `LyricTextStroke`)。
    @ViewBuilder
    func lyricsTextStroke(_ enabled: Bool, width: OverlayTextStrokeWidth, color: Color, ink: Color) -> some View {
        if enabled {
            LyricTextStroke(content: foregroundStyle(ink), silhouette: self, width: width.points, color: color, ink: ink)
        } else {
            foregroundStyle(ink)
        }
    }

    /// 剪影另给一份:内容里有离屏画不出的东西(彩虹)时用。`silhouetteInk` 是剪影那份字的颜色,nil = 剪影自己带颜色。
    @ViewBuilder
    func lyricsTextStroke<S: View>(_ enabled: Bool, width: OverlayTextStrokeWidth, color: Color, silhouetteInk: Color? = nil,
                                   @ViewBuilder silhouette: () -> S) -> some View {
        if enabled {
            LyricTextStroke(content: self, silhouette: silhouette(), width: width.points, color: color, ink: silhouetteInk)
        } else {
            self
        }
    }
}
