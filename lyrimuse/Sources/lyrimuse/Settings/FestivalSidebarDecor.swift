import LyrimuseCore
import LyrimuseOrnament
import SwiftUI

// 设置侧栏里的节日点缀:「关于」那一行的图标换成节日小图标(`FestivalAboutBadge`),侧栏底部空白处摆一件能点的小摆件
// (`FestivalSidebarFooter`)。节日判据和别的彩蛋共用 Core `SeasonalEasterEgg`,不在节日里两样都没有。
// 全部现画或用 SF Symbol,没有贴图资源。见 14 章决策 296、302、346、364。

// MARK: - 「关于」的节日图标

/// 侧栏「关于」那一行在节日里的图标:同一套圆角色块底加白色符号(`IconBadgeTile`),大小、对齐跟别的行一致。
/// 符号按 `SeasonalEasterEgg.sidebarAboutGlyph`:SF Symbols 里有的直接用,灯笼和蝙蝠现画白色剪影。
struct FestivalAboutBadge: View {
    let festival: SeasonalEasterEgg.Festival
    var size: CGFloat = 20
    var cornerRadius: CGFloat = 5

    /// 色块的下端和上端。圣诞、元旦保持「关于」原来的蓝(雪花、星星配蓝底);春节红、情人节粉、万圣节南瓜橙、愚人节紫、
    /// 中秋夜空深蓝、世界音乐日青绿。
    static func tint(_ festival: SeasonalEasterEgg.Festival) -> (base: Color, top: Color) {
        switch festival {
        case .christmas, .newYear: return (SettingsTab.about.tint, SettingsTab.about.tintTop)
        case .springFestival: return (settingsHex(0xE0332A), settingsHex(0xEE4A3E))
        case .valentine: return (settingsHex(0xEE4A7A), settingsHex(0xFA628F))
        case .halloween: return (settingsHex(0xE8670F), settingsHex(0xF57E26))
        case .aprilFools: return (settingsHex(0x8A55D6), settingsHex(0x9D6CE6))
        case .midAutumn: return (settingsHex(0x263B86), settingsHex(0x3A52A4))
        case .worldMusicDay: return (settingsHex(0x12A39C), settingsHex(0x22BAB2))
        }
    }

    var body: some View {
        let tint = Self.tint(festival)
        switch SeasonalEasterEgg.sidebarAboutGlyph(for: festival) {
        case let .symbol(name)?:
            iconBadge(name, tint: tint.base, top: tint.top, size: size, cornerRadius: cornerRadius)
        case .lantern?:
            drawnGlyph(LanternGlyph(rib: tint.base).frame(width: size * 0.46, height: size * 0.46 * LanternGlyph.aspect),
                       tint: tint)
        case .bat?:
            drawnGlyph(FestivalBatShape().fill(IconBadgeTile.glyphFill)
                .frame(width: size * 0.82, height: size * 0.82 * FestivalBatShape.aspect), tint: tint)
        case nil:
            iconBadge(SettingsTab.about.icon, tint: SettingsTab.about.tint, top: SettingsTab.about.tintTop,
                      size: size, cornerRadius: cornerRadius)
        }
    }

    /// 现画的符号放进同一套色块,阴影同 `IconBadge` 的 SF Symbol。
    private func drawnGlyph(_ glyph: some View, tint: (base: Color, top: Color)) -> some View {
        glyph
            .shadow(color: .black.opacity(0.22), radius: size * 0.02, y: size * 0.02)
            .frame(width: size, height: size)
            .background { IconBadgeTile(tint: tint.base, top: tint.top, size: size, cornerRadius: cornerRadius) }
    }
}

/// 侧栏图标里的白色灯笼剪影:挂绳、上盖、椭圆灯身(两道竖纹用色块的颜色刻出来)、下盖、流苏。
private struct LanternGlyph: View {
    static let aspect: CGFloat = 1.45
    /// 竖纹的颜色(色块的底色)。
    let rib: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let fill = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.white, Color(white: 0.90)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h))
            ctx.fill(Path(CGRect(x: 0.45 * w, y: 0, width: 0.10 * w, height: 0.12 * h)), with: fill)
            ctx.fill(Path(roundedRect: CGRect(x: 0.26 * w, y: 0.08 * h, width: 0.48 * w, height: 0.10 * h),
                          cornerRadius: 0.03 * h), with: fill)
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0.14 * h, width: w, height: 0.62 * h)), with: fill)
            ctx.fill(Path(roundedRect: CGRect(x: 0.28 * w, y: 0.72 * h, width: 0.44 * w, height: 0.10 * h),
                          cornerRadius: 0.03 * h), with: fill)
            var tassel = Path()
            tassel.move(to: CGPoint(x: 0.42 * w, y: 0.82 * h))
            tassel.addLine(to: CGPoint(x: 0.58 * w, y: 0.82 * h))
            tassel.addLine(to: CGPoint(x: 0.64 * w, y: h))
            tassel.addLine(to: CGPoint(x: 0.36 * w, y: h))
            tassel.closeSubpath()
            ctx.fill(tassel, with: fill)
            let ribRect = CGRect(x: 0.27 * w, y: 0.15 * h, width: 0.46 * w, height: 0.60 * h)
            ctx.stroke(Path(ellipseIn: ribRect), with: .color(rib.opacity(0.4)), lineWidth: max(0.07 * w, 0.6))
        }
    }
}

// MARK: - 侧栏底部的摆件

/// 摆件判放不放得下要的两个位置(窗口坐标,往下为正):最后一行(「实验室」)的下沿、侧栏的下沿。
/// 只有摆件那块视图观察它,设置窗口根视图写它不会跟着重算。
final class FestivalSidebarLayout: ObservableObject {
    @Published private(set) var fit = SeasonalEasterEgg.SidebarOrnamentFit.hidden
    private var lastRowBottom: CGFloat = .infinity
    private var sidebarBottom: CGFloat = 0
    /// `debug/seasonal?ornament=compact|hidden` 强制的一档,只在进程里;nil 是看余高。
    var forced: SeasonalEasterEgg.SidebarOrnamentFit? { didSet { refresh() } }

    func update(lastRowBottom value: CGFloat) {
        lastRowBottom = value
        refresh()
    }

    func update(sidebarBottom value: CGFloat) {
        sidebarBottom = value
        refresh()
    }

    private func refresh() {
        let now = forced ?? SeasonalEasterEgg.SidebarOrnamentFit.pick(space: Double(sidebarBottom - lastRowBottom))
        if now != fit { fit = now }
    }

    var debugState: [String: Any] {
        ["fit": fit.rawValue,
         "fitForced": forced != nil,
         "lastRowBottom": lastRowBottom.isFinite ? Double(lastRowBottom) : NSNull(),
         "sidebarBottom": Double(sidebarBottom)]
    }
}

/// 盖在侧栏列表上、贴底正中的一件节日摆件,悬停浮起、点一下演一小段(`FestivalOrnament`)。列表滚动时它不动(挂在列表外层),
/// 键盘焦点不落上去,读屏跳过。侧栏矮了先换缩小版,再矮就不画,留着零高度的框继续量位置,窗口拉高了再出来。
struct FestivalSidebarFooter: View {
    let festival: SeasonalEasterEgg.Festival
    @ObservedObject var layout: FestivalSidebarLayout
    @Environment(\.previewHostVisible) private var windowVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: layout.fit.height)
            .allowsHitTesting(false)
            .overlay {
                if layout.fit != .hidden {
                    FestivalOrnamentHost(festival: festival, fit: layout.fit, windowVisible: windowVisible, reduceMotion: reduceMotion)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { layout.update(sidebarBottom: $0) }
            .accessibilityHidden(true)
    }
}

private struct FestivalOrnamentHost: NSViewRepresentable {
    let festival: SeasonalEasterEgg.Festival
    let fit: SeasonalEasterEgg.SidebarOrnamentFit
    let windowVisible: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> FestivalOrnamentView {
        let view = FestivalOrnamentView()
        let state = SeasonalEasterEggState.shared
        state.sidebarOrnament = view
        view.onClick = { [weak state] click in
            if click == .played { state?.ornamentPlays += 1 }
            if click == .encored { state?.ornamentEncores += 1 }
        }
        return view
    }

    func updateNSView(_ view: FestivalOrnamentView, context: Context) {
        view.update(festival: festival, fit: fit, windowVisible: windowVisible, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ view: FestivalOrnamentView, coordinator: ()) { view.clear() }
}
