import AppKit
import LyrimuseCore

// 菜单栏歌词旁边那枚**带播放进度**的图标。"帮我菜单栏歌词仿照
// 这个加一个功能配置项,就是可以选择是否在最左侧或者是最右侧展示软件图标,图标上会逐渐
// 染色代表当前歌曲进度条"(附酷狗菜单栏歌词的截图)。
//
// ---- 这个文件只管两样东西 ----
//
// **几何**(占多宽、间距多少)和**位图**(把模板图染成一张 CGImage)。另外两半各在各的
// 地方,别在这里长出第三份:
//   * 进度怎么走 = 纯数学,`MenuBarMarquee.progressFillLength` / `progressFillRamp`
//     (在 LyrimuseCore 里,selftest 逐点覆盖 —— 这也正是它没写在这里的原因:这个文件
//     依赖 AppKit,selftest 那个 target 只连 LyrimuseCore);
//   * 图层怎么摆、动画怎么装 = `MenuBarScrollingLabel`(跟逐字染色共用互补裁剪那套手法)。
//
// ---- 画的是 MenuBarIconStyle 里选中的那一款 ----
//
// 它本来就是这个软件在菜单栏上的脸,单色款又是**模板图** —— 单色字形,染成任意颜色都干净,能直接复用歌词那套
// 「基础色/强调色两张同字形图做互补裁剪」的管线,还天然跟旁边的歌词共用同两个颜色设置
// (未唱到的颜色 / 已唱到的颜色)、跟着浅深色菜单栏和菜单反白一起走。
// 专辑封面和「App 图标」是彩色的,不染色:没放到的那截压淡,放过的原样。
@MainActor
enum MenuBarProgressIcon {
    /// 图标和歌词之间留多少。
    ///
    /// 5pt 是照真菜单栏上的观感取的:比 AppKit 给 `.imageLeading` 的默认间距(~2pt)宽一点,
    /// 免得图标看着像黏在第一个字上;又明显比两个**状态栏项**之间的空隙(~8pt)窄 ——
    /// 这样一眼看得出"图标和歌词是同一项",而不是旁边多冒出来一个别的 App 的图标。
    static let gap: CGFloat = 5

    /// 开着这个功能时,这一项要在歌词之外**额外**占多宽(图标宽 + 间距)。关着是 0。
    ///
    /// 槽宽公式的**唯一**一份:菜单栏本体的三条路径(fixed / adaptive / 几何推迟期的
    /// 过渡渲染)和设置页预览都从这里取。macOS 26 起菜单栏项的宽度必须在**出生那一刻**
    /// 就是对的(事后改宽邻居不让位,见 `MenuBarStatusItem.present` 头注),各写一遍
    /// 算漏一处的后果不是"差几个点",是歌词压到邻居图标头上、而且不自愈。
    static func reservedWidth(for icon: MenuBarScrollingLabel.IconBadge?) -> CGFloat {
        guard let icon else { return 0 }
        return size(of: icon).width + gap
    }

    /// 这枚图标占多大(点)。各款不一样(「经典」20.5 × 14,SF Symbol 那几款按 15pt
    /// 字号出图,再乘「图标大小」),所以宽度不能写死一个常量;「封面当图标」开着时按 `MenuBarIconArtwork.footprint`。
    static func size(of icon: MenuBarScrollingLabel.IconBadge) -> CGSize {
        MenuBarIconArtwork.footprint(style: icon.style, showsArtwork: icon.showsArtwork, size: icon.size)
    }

    /// 染好色的一枚图标。
    struct Prepared {
        /// 把图标画进图层的上下文(`MenuBarDrawnLayer.painter`),理由见那个类型。
        let paint: MenuBarPainting
        /// 像素/点比例,图层的 `contentsScale` 要用它,不能猜。
        let scale: CGFloat
        let size: CGSize
        /// 上下各有多高是空的(「App 图标」给节日图留的),进度只在中间那段里涨。
        var progressInset: CGFloat = 0
    }

    /// 把这一款图标染成指定颜色。
    ///
    /// `MenuBarIconStyle` 出的是**模板图**(`isTemplate = true`)—— 那是给 NSButton /
    /// NSImageView 用的,系统会按明暗/悬停/反白自动上色;而这里要把它塞进裸 CALayer 的
    /// contents,那一层享受不到模板着色(跟 `MenuBarLiveIconView.tintedContents` 同一个
    /// 处境),所以自己染。染法也照抄那边:先原样画一遍拿到字形的 alpha,再用
    /// `.sourceIn` 整个换成要的颜色 —— 只在字形覆盖到的地方有色,边缘的半透明照旧,
    /// 不会长出一圈硬边。别用 `.sourceAtop`:labelColor 本身半透明,黑色的原图会从底下透出来(06 章决策 148)。
    ///
    /// 调用方负责在正确的 appearance 下解析动态颜色(labelColor / controlAccentColor
    /// 都是动态色,深色菜单栏上解析错就是画出一枚几乎看不见的图标)。做法见
    /// `MenuBarScrollingLabel.rebuildImage` 外面那层 `performAsCurrentDrawingAppearance`。
    /// - Parameter scale: 栅格化比例,调用方传图层所在窗口的 `menuBarBitmapScale`(不在这里猜屏)。
    ///
    /// 画封面时不染色:强调色那一张(`played`)是原样的封面,基础色那一张压淡到
    /// `MenuBarIconArtwork.unplayedOpacity`,进度就是封面从下往上亮起来。
    static func tinted(icon: MenuBarScrollingLabel.IconBadge, color: NSColor, played: Bool,
                       scale: CGFloat) -> Prepared? {
        let size = size(of: icon)
        guard Int((size.width * scale).rounded()) > 0, Int((size.height * scale).rounded()) > 0 else { return nil }
        if let source = icon.artwork, let thumbnail = MenuBarIconArtwork.thumbnail(of: source) {
            let alpha = played ? 1 : MenuBarIconArtwork.unplayedOpacity
            let paint = MenuBarPainting { ctx in
                MenuBarIconArtwork.draw(thumbnail, in: ctx, rect: MenuBarIconArtwork.tileRect(in: size, size: icon.size),
                                        alpha: alpha)
            }
            return Prepared(paint: paint, scale: scale, size: size)
        }
        let image = icon.appIcon ?? MenuBarIconStyle.cachedImage(for: icon.style, size: icon.size)
        // 「封面当图标」开着时格子可能比字形大一圈,字形在格子里居中。
        let glyphRect = NSRect(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2,
                               width: image.size.width, height: image.size.height)
        if icon.appIcon != nil {
            let alpha = played ? 1 : MenuBarAppIcon.unplayedOpacity
            let paint = MenuBarPainting { ctx in
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                image.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: alpha)
                NSGraphicsContext.restoreGraphicsState()
            }
            return Prepared(paint: paint, scale: scale, size: size, progressInset: MenuBarAppIconLayout.overhang)
        }
        // 动态色在这里解析成定值,理由同 `MenuBarMarqueeRenderer.prepare`。
        let resolved = NSColor(cgColor: color.cgColor) ?? color
        let paint = MenuBarPainting { ctx in
            // 图层的上下文里还有别的内容时 .sourceIn 会连它一起换掉;先开一层透明层,只染这枚图标。
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: glyphRect)
            resolved.set()
            NSRect(origin: .zero, size: size).fill(using: .sourceIn)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endTransparencyLayer()
        }
        return Prepared(paint: paint, scale: scale, size: size)
    }
}
