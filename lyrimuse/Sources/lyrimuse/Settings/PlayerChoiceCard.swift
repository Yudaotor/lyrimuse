import AppKit
import LyrimuseCore
import SwiftUI

// 选播放器的图标卡片网格——先在引导页"选择播放器"那一步用上,后来设置页
// "播放器"那张卡也换成同一套(两处排版和谐一致),所以从 OnboardingView.swift
// 挪出来独立成文件,两处共用同一个组件、同一份取图标逻辑,不重复维护。

/// 一张"选它"的图标卡片。图标按三级兜底取:
/// 1. 已安装就用 `AppIconResolver.icon(forBundleID:)` 查到的真实 App 图标(跟"正在播放"
///    面板来源角标同一个理由:"最好认,还不用自带任何商标素材",见
///    `PlaybackCoordinator.resolvedPlayerIcon`);
/// 2. 没装那个 App 就退回 `AppIconResolver.icon(bundledResourceName:)` 查随包打包的静态
///    品牌图(新增,见该函数头注:现象是换一台没装全的机器,图标网格里一半
///    App 的图标"看着都跟坏了一样",根因是原来查不到就直接落到第 3 级占位,而品牌图标
///    本身不该受"这台机器装没装"影响);
/// 3. 两者都拿不到(比如 `PlaybackPlayer.auto`,或者以后新增播放器时暂时还没配打包图)
///    才退回 `PlaybackPlayer.tintColor` + `fallbackSymbolName` 这套纯色块占位,不留空白
///    方块。
///
/// 选中态"只用强调色描边+浅底、**不额外叠对号图标**"这条被推翻了(原注释
/// 原样留在下面 `ChoiceCardChrome` 里)。当初成立是因为这个网格是**单选**:页面上永远只有
/// 一张卡是亮的,靠对比就读得出来。改成多选之后要回答的问题变成"我到底勾了哪几个",纯颜色
/// 差异在色觉障碍/「增强对比度」下会整个失效,而且旁白用户完全无从得知 —— 所以现在选中态
/// 是"描边+浅底+右上角对号"三重表达,外加下面那条 `.isSelected` 无障碍特征。
struct PlayerChoiceCard: View {
    let player: PlaybackPlayer
    let isSelected: Bool
    /// 没勾这一颗,但**勾着「自动识别」**,所以它照样会被识别。`MediaControlClient.fetchSnapshot`
    /// / 引擎 `getState` 第一行都是「集合里含 auto 就走自动识别那条路」,auto 按超集处理,
    /// 具体勾选此时不参与"认哪几个"(见 docs 02)。这里只负责让界面把这件事说出来;卡片照样能勾。
    var isCoveredByAuto: Bool = false
    /// 这台 Mac 上没装这个 App:图标压暗,提示里说出来。只有勾着但没装的、以及「更多播放器」
    /// 弹层里的卡会是 false。
    var isInstalled: Bool = true
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                PlayerIconView(player: player)
                    .opacity(isInstalled ? 1 : 0.45)
                Text(player.displayName)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(isInstalled ? .primary : .secondary)
            }
            .choiceCardChrome(isSelected: isSelected, isCoveredByAuto: isCoveredByAuto)
        }
        .buttonStyle(.plain)
        // 旁白要能读出"选没选中" —— `Button` 自带 `.isButton`,但选中与否此前只存在于
        // 描边颜色里,VoiceOver 读到的永远是"Apple Music,按钮",听不出勾没勾。
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // 虚线框、角标和压暗的图标都是视觉,旁白读不到 —— 读悬停说明那几句补上。
        .accessibilityValue(note ?? "")
        // 悬停说明用自绘的气泡:系统 tooltip 只在 lyrimuse 是前台 App 时才弹(见 `HoverNote`)。别再挂 `.help`,
        // 两种都弹时会出两个。
        .hoverNote(note)
    }

    /// 悬停说明:先说它是什么,再说它现在的状态,都没有时为 nil。旁白读同一份。
    private var note: String? {
        let lines = [Self.about(player), status].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var status: String? {
        if isCoveredByAuto { return L10n.t("已由「自动识别」接管，取消「自动识别」后将仅识别勾选的播放器") }
        if !isInstalled { return L10n.t("这台 Mac 上未安装此播放器") }
        return nil
    }

    /// 悬停时先说一句它是什么,每个具体播放器都有一句;不写 `default`,新加的播放器漏了这句编译不过。
    static func about(_ player: PlaybackPlayer) -> String? {
        switch player {
        case .appleMusic: return L10n.t("macOS 自带的音乐 App")
        case .qqMusic: return L10n.t("腾讯旗下的音乐 App")
        case .netease: return L10n.t("网易旗下的音乐 App")
        case .kugou: return L10n.t("腾讯音乐旗下的音乐 App")
        case .kuwo: return L10n.t("腾讯音乐旗下的音乐 App")
        case .bodian: return L10n.t("酷我旗下的音乐 App")
        case .soda: return L10n.t("字节跳动旗下的音乐 App")
        case .streetVoiceCN: return L10n.t("街声大陆版，独立音乐平台")
        case .kkbox: return L10n.t("台湾、香港常用的流媒体音乐 App")
        case .spotify: return L10n.t("全球用户最多的流媒体音乐 App")
        case .amazonMusic: return L10n.t("亚马逊的流媒体音乐 App")
        case .kaset: return L10n.t("YouTube Music 的第三方 Mac 客户端")
        case .pearDesktop: return L10n.t("开源的 YouTube Music 桌面客户端")
        case .reamp: return L10n.t("仿 Winamp 的本地音乐播放器")
        case .vox: return L10n.t("主打无损和高解析音质的本地音乐播放器")
        case .pinePlayer: return L10n.t("免费、格式支持很全的本地音乐播放器")
        case .foobar2000: return L10n.t("从 Windows 移植来的老牌本地音乐播放器")
        case .swinsian: return L10n.t("为大曲库设计的本地音乐播放器")
        case .audirvana: return L10n.t("面向发烧友的高解析音频播放器")
        case .cog: return L10n.t("轻巧的开源本地音乐播放器")
        case .plexamp: return L10n.t("Plex 的音乐播放器，播放自建服务器上的曲库")
        case .mygoMusic: return L10n.t("开源的多音源音乐播放器")
        case .lxMusic: return L10n.t("开源的音乐播放器，曲库来自国内各大平台")
        case .weread: return L10n.t("腾讯旗下的读书和听书 App")
        case .seratoDJ: return L10n.t("专业 DJ 常用的打碟软件")
        case .iina: return L10n.t("基于 mpv 的开源影音播放器")
        case .anyListen: return L10n.t("开源的私人音乐播放器")
        case .vlc: return L10n.t("VideoLAN 出品的开源全能播放器")
        case .applePodcasts: return L10n.t("macOS 自带的播客 App")
        case .ytmRs: return L10n.t("用 Rust 写的原生 YouTube Music 客户端")
        case .spotube: return L10n.t("开源的音乐客户端，曲库由插件提供")
        case .auto: return nil
        }
    }

    /// 设置页「网页版」平台格悬停时的那一句,按 `BrowserPositionProbe.supportedPlatforms` 的 id 认:说它是哪个网站。
    /// 漏了不会编译报错、只是悬停不弹,新加平台在这里补一句(selftest 守着)。
    static func about(webPlatform platformID: String) -> String? {
        switch platformID {
        case "youtubeMusic": return L10n.t("谷歌旗下的流媒体音乐网站，网址 music.youtube.com")
        case "spotifyWeb": return L10n.t("Spotify 的网页播放器，网址 open.spotify.com")
        default: return nil
        }
    }
}

/// 一个播放器的图标,**不带卡片外壳**——三级兜底的取图逻辑本体在这里,`PlayerChoiceCard`
/// 只是把它套进选项卡里。
///
/// 从 `PlayerChoiceCard` 里抽出来:引导页收尾那一页要在正文里排一串小图标
/// (「你选的这几个播放器」),那里既没有选中态也不能点,套不进 `PlayerChoiceCard`;而这
/// 三级兜底(已装的真图标 → 随包品牌图 → 纯色块占位)是这个仓库反复调过的东西,照抄一份
/// 就等于开第二个漂移点——表现过"换一台没装全的机器,图标网格里一半 App
/// 的图标看着都跟坏了一样",根因正是当时少了中间那一级。
struct PlayerIconView: View {
    let player: PlaybackPlayer
    var size: CGFloat = 26
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared

    var body: some View {
        Group {
            if let resolvedIcon {
                Image(nsImage: resolvedIcon)
                    .resizable()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: player.fallbackSymbolName)
                    // 占位符号跟着尺寸缩放,不写死 15 —— 引导页收尾那页用的是 24pt。
                    .font(.system(size: size * 0.58, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(player.tintColor,
                                in: RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            }
        }
    }

    /// .auto 没有对应的 App,两级都不用查,直接落到纯色占位。装没装还在后台查时是占位图(那一格先空着),
    /// 不先画随包的图。
    private var resolvedIcon: NSImage? {
        guard player != .auto else { return nil }
        return AppIconResolver.icon(forBundleID: player.bundleIdentifier)
            ?? player.bundledIconResourceName.flatMap { AppIconResolver.icon(bundledResourceName: $0) }
    }
}

/// 「可勾选的图标块」共用的一套配色 —— 播放器卡、网页平台卡、「播放器联动」那排芯片全走这里。
///
/// 选中态**不拿强调色铺底**。这些网格都是多选,而设置页默认就是"全勾"的形状:强调色底 +
/// 强调色描边 + 强调色对号三层同色一叠,六张卡一起亮起来整页就糊成一块蓝(实机采样过,卡片底
/// #DBE2ED、比周围底色暗 17 阶,整片网格读起来是一块色块而不是六个选项)。
///
/// 口径改成**用明度表达选中、用强调色点缀**:选中的块比周围**亮**(像抬起来的一张纸),
/// 强调色只留在 1pt 描边和右上角那枚角标这两处小面积上。这样"勾了哪几个"比原来更好读——
/// 亮/暗的对比不依赖色相,「增强对比度」和色觉障碍下都还在(这正是这个网格当初补对号要解决的
/// 同一件事,见 `PlayerChoiceCard` 头注)。
///
/// 深浅外观两档分开,不要合并成一个 opacity:深色外观下"提亮"要靠白色叠加,浅色外观下同一个
/// 数值会直接烧成纯白。
enum ChoiceHighlight {
    static func fill(isSelected: Bool, isHovering: Bool = false, scheme: ColorScheme) -> Color {
        if isSelected { return Color.white.opacity(scheme == .dark ? 0.13 : 0.9) }
        let base: Double = scheme == .dark ? 0.07 : 0.04
        return Color.primary.opacity(isHovering ? base + 0.04 : base)
    }

    /// 没选中的块也有一条极淡的描边 —— 它背后那张玻璃卡跟它的明度差只有几格(见
    /// `settingsCardBackground` 里量出来的 1~5/255),不描边的话浅色外观下这些"格子"的边界
    /// 基本看不见,网格读起来是一团浮着的图标而不是一排可勾选的卡。
    static func stroke(isSelected: Bool, scheme: ColorScheme) -> Color {
        if isSelected { return Color.accentColor.opacity(scheme == .dark ? 0.75 : 0.6) }
        return Color.primary.opacity(scheme == .dark ? 0.12 : 0.08)
    }

    static func lineWidth(isSelected: Bool) -> CGFloat { isSelected ? 1 : 0.5 }

    /// 选中块底下那层很轻的投影,"抬起来"这件事的另一半。
    ///
    /// 深色外观返回 `.clear`:深色底上的黑色投影只会把卡片周围糊脏一圈,提亮本身已经把层次
    /// 表达完了。
    static func selectedShadow(isSelected: Bool, scheme: ColorScheme) -> Color {
        guard isSelected, scheme != .dark else { return .clear }
        return Color.black.opacity(0.07)
    }

    /// 摆在引导页整窗玻璃上的格子(`choiceCardsOnGlass`):没选中是一层很淡的白,选中亮一档。不分深浅外观:
    /// 底是透出桌面的玻璃,明暗跟着桌面走。选中靠强调色描边和对号表达,不加投影。见 14 章决策 91。
    static func glassFill(isSelected: Bool, isHovering: Bool) -> Color {
        if isSelected { return Color.white.opacity(0.32) }
        return Color.white.opacity(isHovering ? 0.14 : 0.08)
    }

    static func glassStroke(isSelected: Bool) -> Color {
        isSelected ? Color.accentColor : Color.white.opacity(0.35)
    }

    static func glassLineWidth(isSelected: Bool) -> CGFloat { isSelected ? 1.5 : 0.5 }
}

private struct ChoiceCardsOnGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 选项格子摆在引导页的整窗玻璃上,换成 `ChoiceHighlight.glassFill` 那一套。设置页不设。只在 macOS 26 起生效:
    /// 更早的系统引导页底是磨砂材质(`onboardingWindowBackground`),浅色下那层淡白和白描边看不出格子边界,照设置页那套画。
    var choiceCardsOnGlass: Bool {
        get { self[ChoiceCardsOnGlassKey.self] }
        set { self[ChoiceCardsOnGlassKey.self] = newValue }
    }
}

/// 选项卡片的外壳(圆角底 + 选中态的强调色描边/浅底)。从 `PlayerChoiceCard`
/// 的 body 里提出来 —— 引导页那张「YouTube Music」网页平台卡要跟播放器卡**逐像素同款**
/// (它们并排在同一个网格里),两处各写一遍圆角/透明度就是下次调样式漏一处。
private struct ChoiceCardChrome: ViewModifier {
    let isSelected: Bool
    /// 见 `PlayerChoiceCard.isCoveredByAuto`。只有播放器卡会传 true —— 网页平台卡
    /// (YouTube Music)走的是"配对哪个浏览器"那套状态,跟 `features.players` 无关。
    var isCoveredByAuto: Bool = false
    /// 整张卡是不是一个可点的按钮。设置页「网页播放器」那张卡不是(卡面上只有头像和「+」
    /// 各自可点),给它加悬停高亮等于骗用户"整块都能点"。
    var highlightsOnHover: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.choiceCardsOnGlass) private var onGlassRequested
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    /// 勾上 / 取消时整张卡先压到 0.94 再弹回来,手感上「按到了」。
    @State private var pressScale: CGFloat = 1

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 11, style: .continuous) }

    private var onGlass: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return onGlassRequested
    }

    private var fill: Color {
        onGlass ? ChoiceHighlight.glassFill(isSelected: isSelected, isHovering: isHovering)
                : ChoiceHighlight.fill(isSelected: isSelected, isHovering: isHovering, scheme: colorScheme)
    }

    private var stroke: Color {
        onGlass ? ChoiceHighlight.glassStroke(isSelected: isSelected)
                : ChoiceHighlight.stroke(isSelected: isSelected, scheme: colorScheme)
    }

    private var lineWidth: CGFloat {
        onGlass ? ChoiceHighlight.glassLineWidth(isSelected: isSelected) : ChoiceHighlight.lineWidth(isSelected: isSelected)
    }

    private var shadow: Color {
        onGlass ? .clear : ChoiceHighlight.selectedShadow(isSelected: isSelected, scheme: colorScheme)
    }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(shape.fill(fill).shadow(color: shadow, radius: 2, y: 1))
            .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
            // 「由自动识别接管」= **虚线**强调色描边:虚线读作"不是一个你勾上的选项",
            // 加上强调色正好表达"它在生效,但不是你勾的"。
            //
            // 刻意**不做成"浅一点的实心对号"**:那和真选中态只差一个透明度,在「增强
            // 对比度」/色觉障碍下两者会糊成同一个东西,而这张网格才因为
            // "纯颜色差异表达不了勾了哪几个"补上对号(见 PlayerChoiceCard 头注)——再拿
            // 透明度去区分两种状态等于把那次的教训原地推翻。
            .overlay {
                if isCoveredByAuto, !isSelected {
                    shape.strokeBorder(Color.accentColor.opacity(colorScheme == .dark ? 0.5 : 0.4),
                                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            // 右上角的对号 —— 见 `PlayerChoiceCard` 头注那条的推翻说明:多选之后
            // 光靠颜色表达不了"勾了哪几个"。`.overlay` 不参与布局,卡片高度/网格行数不变。
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        // 垫一层窗口底色,免得对号压在卡片描边上糊成一团。
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .padding(5)
                        // 勾上时从小弹出来(14 章决策 109)。
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                } else if isCoveredByAuto {
                    // 对号的位置换成"自动"那味儿的角标。用 `sparkles` 而不是「自动识别」卡
                    // 自己那个 `wand.and.stars`:后者的字形明显扁,`Circle()` 背景会按短边
                    // 内切成一个小圆躲在魔杖中间,看着像画坏了;`sparkles` 近似正方,跟上面
                    // 那枚对号共用同一套尺寸/垫底/内边距,两种角标位对位。
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor.opacity(0.65))
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .padding(5)
                }
            }
            // 悬停只改底色不改描边:描边是"选没选中"的载体,让它跟着鼠标变会把两件事混在一起。
            .onHover { hovering in
                guard highlightsOnHover else { return }
                isHovering = hovering
            }
            .scaleEffect(pressScale)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.55), value: isSelected)
            .onChange(of: isSelected) { _, _ in
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 0.08)) { pressScale = 0.94 } completion: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { pressScale = 1 }
                }
            }
    }
}

extension View {
    /// 凡是摆进"选播放器"这类图标网格的卡片都走这里,别在调用点另写一份圆角/底色/描边 ——
    /// 设置页「网页播放器」卡和这边的播放器卡并排在同一页,样式各写一份下次调色就会漏一处
    /// (它们曾经就是两份)。
    func choiceCardChrome(isSelected: Bool,
                          isCoveredByAuto: Bool = false,
                          highlightsOnHover: Bool = true) -> some View {
        modifier(ChoiceCardChrome(isSelected: isSelected,
                                  isCoveredByAuto: isCoveredByAuto,
                                  highlightsOnHover: highlightsOnHover))
    }
}

/// 「网页播放器平台」的选项卡 —— 目前只有引导页「选择播放器」那一步用,摆在六张
/// `PlayerChoiceCard` 之后("这里也给我加上 youtube music 的选项")。
///
/// 为什么不能直接用 `PlayerChoiceCard`:YouTube Music **不是** `PlaybackPlayer` 的一个
/// case,它是浏览器里的网页播放器(`BrowserPositionProbe.supportedPlatforms`),对应的不是
/// 一个本地 App、也不写进 `features.players`,而是"配对哪个浏览器"这套完全不同的状态
/// (见 `BrowserPairing`)。硬塞成一个 `PlaybackPlayer` case 会让 bundleIdentifier /
/// 引擎侧的 playerXxx 常量 / `soleExplicitPlayer` 那一串全都要为它开特例。
///
/// 卡片外壳走 `choiceCardChrome`,跟播放器卡同一份 —— 它们在同一个网格里并排,长得
/// 不一样就会被当成两种不同的控件。
struct WebPlatformChoiceCard: View {
    let icon: NSImage?
    let title: String
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 26, height: 26)
                } else {
                    // 没走 build.sh 打包时(直接 swift build 跑)取不到随包图标,退回
                    // SF Symbol,别让图标位裸奔成空白 —— 同 PlayerChoiceCard 的第三级兜底。
                    Image(systemName: "globe")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color.secondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(.primary)
            }
            .choiceCardChrome(isSelected: isSelected)
        }
        .buttonStyle(.plain)
        // 同 `PlayerChoiceCard`:它俩并排在同一个网格里,无障碍表现也不该有差别。
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


// MARK: - 紧凑小格(设置页)

/// 设置页用的方块格外壳(图标在上、名字在下,居中)。选中是浅色实底 + 发丝描边(`accent` 时换成强调色描边 +
/// 一层很淡的强调色底,「音乐 App」手动勾选用),没选中只剩一圈细线,`flat`(由自动识别接管的未选卡片)
/// 是一层中性浅底、不描边。指针压在上面叠一层淡底。
/// 选中别用 `settingsCardBackground` 的玻璃:玻璃自带阴影,一卡十几格叠在一起显得重。
/// 别改成图标和名字横排的长条:作者要的是方块。右上角的勾 / 「…」由各格自己用 `compactTileCorner` 叠。
/// 引导页那套大卡(`choiceCardChrome`)不走这里。整格不可点(只有格子里的小按钮可点)时关掉悬停底。
private struct CompactTileChrome: ViewModifier {
    let isSelected: Bool
    var highlightsOnHover = true
    var flat = false
    var accent = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 74)
            .background {
                ZStack {
                    if flat {
                        shape.fill(Color.primary.opacity(0.04))
                    } else if isSelected && accent {
                        shape.fill(Color.accentColor.opacity(0.09))
                        shape.strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5)
                    } else if isSelected {
                        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.09 : 0.62))
                        shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    } else {
                        shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    }
                    shape.fill(Color.primary.opacity(hovering && highlightsOnHover ? 0.05 : 0))
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func compactTileChrome(isSelected: Bool, highlightsOnHover: Bool = true, flat: Bool = false,
                           accent: Bool = false) -> some View {
        modifier(CompactTileChrome(isSelected: isSelected, highlightsOnHover: highlightsOnHover, flat: flat, accent: accent))
    }

    /// `EqualColumnsRow` 里这一格占几列。
    func columnSpan(_ columns: Int) -> some View { layoutValue(key: ColumnSpanKey.self, value: columns) }

    /// 方块格右上角叠一个小标记(勾选圆、「…」)。
    func compactTileCorner<Corner: View>(@ViewBuilder _ corner: () -> Corner) -> some View {
        overlay(alignment: .topTrailing) { corner().padding(7) }
    }
}

/// 方块格的内容:图标在上、名字在下。名字一行,放不下先缩一点字号再截断。`faint` 比 `dimmed` 再淡一档。
/// `reservesSubline` 在名字下面空出一行小字的位置(`CompactTileSubline`),同一张网格里的格子要么都空、要么都不空,
/// 否则同一行格子高矮不一、图标对不齐。
struct CompactTileLabel<Icon: View>: View {
    let title: String
    var dimmed = false
    var faint = false
    var reservesSubline = false
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        VStack(spacing: 6) {
            icon()
            VStack(spacing: CompactTileSubline.spacing) {
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                    // 窗口最窄时一格只剩 71pt 给名字,「YouTube Music」「Apple Podcasts」缩了字也放不下:名字同版本行一样可伸进内边距。
                    .padding(.horizontal, -CompactTileSubline.overhang)
                    .foregroundStyle(faint ? AnyShapeStyle(.tertiary) : AnyShapeStyle(dimmed ? Color.secondary : Color.primary))
                if reservesSubline {
                    Text(verbatim: " ")
                        .font(CompactTileSubline.font)
                        .padding(.vertical, CompactTileSubline.verticalPadding)
                        .frame(maxWidth: .infinity)
                        .hidden()
                        .anchorPreference(key: CompactTileSubline.AnchorKey.self, value: .bounds) { $0 }
                }
            }
        }
    }
}

/// 方块格名字下面那行小字的尺寸和位置。占位画在格子按钮里面,真正的内容由外面按 `AnchorKey` 报上来的位置叠上去
/// (`overlayPreferenceValue`):那一行自己能点,不能塞进格子那颗按钮里。
enum CompactTileSubline {
    static let font = Font.system(size: 9.5)
    static let spacing: CGFloat = 1
    static let verticalPadding: CGFloat = 1
    /// 这一行左右各可伸进格子内边距多少(`CompactTileChrome` 横向内边距 8pt,留 3pt 不碰描边):
    /// 「Mac · iPad · 概念版」要这点宽度才放得下。两处数字一起改。
    static let overhang: CGFloat = 5

    struct AnchorKey: PreferenceKey {
        static let defaultValue: Anchor<CGRect>? = nil
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }
}

/// 等宽列的一行:按 `columns` 把宽度均分,每格按 `columnSpan` 占若干列,整行高度取最高的那格、各格撑满。
/// 设置页「网页版」那张卡用它让平台格跟别的卡的方块格同宽,跳广告面板占掉剩下的列。各格列数之和不能超过 `columns`。
struct EqualColumnsRow: Layout {
    var columns: Int
    var spacing: CGFloat

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    private func width(of subview: LayoutSubview, column: CGFloat) -> CGFloat {
        let span = CGFloat(max(1, subview[ColumnSpanKey.self]))
        return column * span + spacing * (span - 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? CGFloat(columns) * 100
        let column = columnWidth(total)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width(of: $0, column: column), height: nil)).height }
            .max() ?? 0
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = columnWidth(bounds.width)
        var x = bounds.minX
        for subview in subviews {
            let w = width(of: subview, column: column)
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

private struct ColumnSpanKey: LayoutValueKey {
    static let defaultValue = 1
}

/// `PlayerChoiceCard` 的设置页版:方块格,图标 + 名字。悬停说明、无障碍特征同大卡。
/// 手动勾选时,选中是强调色描边 + 淡强调色底,没选中图标去色压淡、名字最淡一档 —— 靠整格颜色区分,不画勾。
/// 由自动识别接管的未选卡片用 `flat` 底，仍可勾选。关掉自动识别后才按手动勾选的范围识别。
struct PlayerCompactTile: View {
    let player: PlaybackPlayer
    let isSelected: Bool
    var isCoveredByAuto: Bool = false
    var isInstalled: Bool = true
    var reservesSubline = false
    /// 版本落后标记正被悬停:压住格子自己的悬停说明,免得弹两个气泡。
    var suppressNote = false
    let onSelect: () -> Void

    /// 手动勾选下没勾上:图标去色、名字最淡一档。
    var faded: Bool { !isCoveredByAuto && !isSelected }

    var body: some View {
        Button(action: onSelect) {
            CompactTileLabel(title: player.displayName, dimmed: !isInstalled, faint: faded,
                             reservesSubline: reservesSubline) {
                PlayerIconView(player: player, size: 26)
                    .saturation(faded ? 0 : 1)
                    .opacity(faded || !isInstalled ? 0.45 : 1)
            }
            .compactTileChrome(isSelected: isSelected, flat: isCoveredByAuto, accent: true)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(note ?? "")
        .hoverNote(note)
    }

    private var note: String? {
        guard !suppressNote else { return nil }
        let status: String? = isCoveredByAuto
            ? L10n.t("已由「自动识别」接管，取消「自动识别」后将仅识别勾选的播放器")
            : (isInstalled ? nil : L10n.t("这台 Mac 上未安装此播放器"))
        let lines = [PlayerChoiceCard.about(player), status].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
