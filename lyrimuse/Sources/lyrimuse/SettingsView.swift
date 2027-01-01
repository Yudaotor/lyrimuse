import SwiftUI
import AppKit
import Combine
import LyrimuseCore
import LyrimuseOrnament
import KeyboardShortcuts

// 整个设置窗口是一层真正的 NavigationSplitView:左边一份侧边栏 List,右边显示当前
// 选中项的详情。"账号连接"没有做成侧边栏里单独可选中的大分类,而是拆成普通账号行,
// 跟播放/歌词/歌词显示/通用平级放进同一个 List 里。
//
// 不要嵌套第二层"看起来像侧边栏"的容器(内层再套一个 NavigationSplitView,或手搭
// HStack+List 模拟侧边栏):macOS 的窗口级 chrome/圆角遮罩只按"一个真正侧边栏列"设计,
// 嵌套会让外层侧边栏不渲染、或者窗口露出黑色阴影。全窗口只留一层真正的侧边栏。
//
// 每个分类各自是独立的 View,直接访问对应的单例(AppSettings.shared/
// FeatureSettingsStore.shared/ConfigStore.shared 等),不需要从 SettingsView 往下传
// 参数——唯一的例外是某个开关因为对应账号没连好被禁用时,旁边会有个跳转按钮,直接跳到
// 侧边栏里对应的那一个账号行,这就需要 SettingsView 把跳转能力下传给它。
/// 原始值(= case 名)会落盘(`settings:lastTab`,见 lastTabStorageKey)——改 case 名会让
/// 老值解码失败、退回「歌词」,不算坏事,但别无意识地改。
enum SettingsTab: String, Hashable, CaseIterable, Identifiable {
    // 「播放器」与「通用」分开:前者围绕"选哪个播放器、能不能正常读到它的播放状态",
    // 后者只留语言/开机启动/配置备份。播放器那一页见 PlayerSettingsTab。
    case lyrics, player, appearance, shortcuts, general, about

    var id: Self { self }

    /// 「上次停留的顶层分类」的 UserDefaults 键。二级分段早就在记
    /// (`settings:lyricsSection` / `settings:appearanceSection`),顶层一直没记,表现是反复开关设置窗
    /// 调灵动岛样式时每次都得先从「歌词」点到「歌词显示」。用 `settings:` 前缀而不是 `np:`:
    /// ConfigPortability 只导出 `np:` / `KeyboardShortcuts_`,界面停留位置是机器状态、不该随备份走,
    /// 这个前缀正好自然排除(selftest contracts 组有守卫钉着两头)。
    static let lastTabStorageKey = "settings:lastTab"

    /// 设置窗口新建时该停在哪个顶层分类:上次停留的那个,解码失败(没存过 / case 改过名)退回「歌词」
    /// ——绝不能落成 nil,否则 detail 会显示「选择左侧的设置分类」。只认 `.tab`,账号页不在这里(理由见
    /// SettingsView 写回处的注释)。信箱 / subject(AppActions.requestSettings)在 .onAppear 里覆盖它,
    /// 优先级更高。
    static func restoredLastTab(defaults: UserDefaults = .standard) -> SettingsTab {
        defaults.string(forKey: lastTabStorageKey).flatMap(SettingsTab.init(rawValue:)) ?? .lyrics
    }

    var title: String {
        switch self {
        case .lyrics: return L10n.t("歌词")
        case .player: return L10n.t("播放器")
        // 叫「歌词显示」不叫「外观」:这一页第一层结构是按**展示方式**分的四个分段
        // (悬浮歌词/灵动岛/菜单栏/其它),讲的是"歌词显示在哪儿";它**不含** App 真正的
        // 外观项(菜单栏图标、Dock 图标都在「通用」),却**含**一堆不是外观的东西(每种形态
        // 的开关、显示在哪块屏幕、截屏时隐藏、暂停时隐藏、锁定位置)。
        case .appearance: return L10n.t("歌词显示")
        case .shortcuts: return L10n.t("快捷键")
        case .general: return L10n.t("通用")
        case .about: return L10n.t("关于")
        }
    }

    /// 白色实心、笔画粗细相近的一组:20pt 方块里要一眼认得出,细节碎的符号(一段排版、整块键盘、几个小方块拼的
    /// 窗口)在这个尺寸会糊成一团。「播放器」讲的是选哪个音乐 App,不用播放三角形。见 14 章决策 107。
    var icon: String {
        switch self {
        case .lyrics: return "quote.opening"
        case .player: return "music.note"
        // 大窗口上叠一个小窗口:歌词浮在屏幕上。
        case .appearance: return "pip.fill"
        case .shortcuts: return "command"
        // 带辐条的齿轮,同系统设置「通用」。
        case .general: return "gear"
        case .about: return "info"
        }
    }

    /// 色块渐变的下端(`tint`)和上端(`tintTop`)。照系统设置的图标:系统色、几乎是平的(上端只亮一点点),
    /// 灰色那几格是中灰。七格(含「实验室」,`labsIconBadge`)相邻两格不同色系;明黄配白色符号压不住,用橙。
    /// 不再避开歌词来源色点和账号色:侧栏 20pt 的色块跟页面里几 pt 的色点、账号品牌图大小差得多,同屏不会认错。
    /// 见 14 章决策 107。
    var tint: Color {
        switch self {
        case .lyrics: return settingsHex(0x5856E0)
        case .player: return settingsHex(0xF52A52)
        case .appearance: return settingsHex(0xFF9100)
        case .shortcuts: return settingsHex(0x86868B)
        case .general: return settingsHex(0x86868B)
        case .about: return settingsHex(0x0A7CF5)
        }
    }

    var tintTop: Color {
        switch self {
        case .lyrics: return settingsHex(0x6D6BEE)
        case .player: return settingsHex(0xFF4268)
        case .appearance: return settingsHex(0xFFA21F)
        case .shortcuts: return settingsHex(0x96969B)
        case .general: return settingsHex(0x96969B)
        case .about: return settingsHex(0x1A8CFF)
        }
    }
}

/// 0xRRGGBB → sRGB 颜色。
func settingsHex(_ value: UInt32) -> Color {
    Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
          blue: Double(value & 0xFF) / 255)
}

// 图标徽标——彩色圆角方块背景 + 白色 SF Symbol,侧边栏行(20pt/圆角5)、账号页页头(36～56pt)、建议页(28pt)
// 共用同一份渲染逻辑,不各自重复手写一遍。照系统设置的图标画:符号大(占方块六成多)、白到浅灰的渐变加一道细阴影,
// 色块几乎是平的(上端只亮一点点)。`top` 不给时从 `tint` 往白色掺一点点得到。深浅外观同一套颜色,深色下不压暗
// (系统设置的图标也不压)。见 14 章决策 107。
//
// 真身是 View 类型而不是自由函数,对外仍是同名自由函数,调用点不用改。
func iconBadge(_ systemName: String, tint: Color, top: Color? = nil, size: CGFloat = 20, cornerRadius: CGFloat = 5) -> some View {
    IconBadge(systemName: systemName, tint: tint, top: top, size: size, cornerRadius: cornerRadius)
}

/// 「关于」页头的品牌圆按钮(Discord、Telegram):标签是铺满整颗圆的品牌图,高度跟旁边的玻璃胶囊一致。
/// 悬停略提亮、按下略缩,外加一层软阴影,跟玻璃按钮一样从底色上抬起来。
private struct AboutBrandCircleButtonStyle: ButtonStyle {
    static let diameter: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        AboutBrandCircleButtonBody(configuration: configuration)
    }
}

private struct AboutBrandCircleButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.06 : hovering ? 0.06 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct IconBadge: View {
    let systemName: String
    let tint: Color
    let top: Color?
    let size: CGFloat
    let cornerRadius: CGFloat

    /// 符号字号占方块边长的比例(20pt 方块 ≈ 12.8pt)。
    private static let glyphRatio: CGFloat = 0.64
    /// 按字号排之后个别符号视觉上偏大 / 偏小,逐个微调。没列的按 1。
    private static let opticalScale: [String: CGFloat] = [
        "gear": 1.08, "quote.opening": 0.95, "flask.fill": 0.95, "pip.fill": 0.9, "command": 0.9,
        "dot.radiowaves.left.and.right": 0.75,
    ]
    /// 按字号排之后笔画外框没落在方块正中的符号,往回挪(占边长的比例,右、下为正)。量法:按上面的参数画大图,
    /// 量笔画外框中心离方块中心多远。「下面重」的符号(音符、烧瓶、i 的底座)外框本来就居中,看着偏下是形状本身,
    /// 系统设置的图标也这么摆,不挪。
    private static let opticalOffset: [String: CGSize] = [
        "pip.fill": CGSize(width: 0.02, height: 0.02), "info": CGSize(width: -0.01, height: 0),
    ]

    var body: some View {
        // 按字号排,SF Symbol 自己按光学大小对齐、线重统一。别改回 resizable + scaledToFit 按外接框塞进同一个
        // 内框:三角形会被撑满整格,细长的「i」被拉得又高又细,宽符号被压扁,同一排大小、粗细各不相同。
        Image(systemName: systemName)
            .font(.system(size: size * Self.glyphRatio * (Self.opticalScale[systemName] ?? 1), weight: .medium))
            // 侧栏 List 会给行首图标放大一档 imageScale,按字号排的符号会被它再放大、顶满方块,钉回 medium。
            .imageScale(.medium)
            .foregroundStyle(IconBadgeTile.glyphFill)
            .shadow(color: .black.opacity(0.22), radius: size * 0.02, y: size * 0.02)
            .offset(x: size * (Self.opticalOffset[systemName]?.width ?? 0),
                    y: size * (Self.opticalOffset[systemName]?.height ?? 0))
            .frame(width: size, height: size)
            .background { IconBadgeTile(tint: tint, top: top, size: size, cornerRadius: cornerRadius) }
            .accessibilityHidden(true)
    }
}

/// 徽标的圆角色块底和白色符号的渐变。`IconBadge` 和侧栏「关于」的节日图标(`FestivalAboutBadge`,现画的符号)共用。
struct IconBadgeTile: View {
    /// 白色符号的填充:白到浅灰。
    static let glyphFill = LinearGradient(colors: [.white, Color(white: 0.90)], startPoint: .top, endPoint: .bottom)

    let tint: Color
    let top: Color?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(LinearGradient(colors: [top ?? SettingsIconTint.lightened(tint), tint],
                                  startPoint: .top, endPoint: .bottom))
            .overlay(shape.fill(LinearGradient(
                colors: [.white.opacity(0.06), .clear, .black.opacity(0.04)],
                startPoint: .top, endPoint: .bottom)))
            // 半透明白描边 = 系统图标那圈细高光。
            .overlay(shape.strokeBorder(.white.opacity(0.10), lineWidth: max(0.5, size / 40)))
    }
}

/// 徽标色块渐变的上端。
enum SettingsIconTint {
    /// 往白色掺一点点(sRGB 里按比例混):系统设置的图标色块几乎是平的,上端只亮一点。
    static func lightened(_ tint: Color, by amount: Double = 0.10) -> Color {
        guard let base = NSColor(tint).usingColorSpace(.sRGB) else { return tint }
        func mix(_ c: CGFloat) -> CGFloat { c + (1 - c) * CGFloat(amount) }
        return Color(nsColor: NSColor(srgbRed: mix(base.redComponent), green: mix(base.greenComponent),
                                      blue: mix(base.blueComponent), alpha: base.alphaComponent))
    }
}

enum SettingsSidebarItem: Hashable {
    case tab(SettingsTab)
    case account(AccountDestination)
    /// 「软件更新」页(仿系统设置那页)。不是 SettingsTab:不进六分类、不记上次停留;侧栏只在
    /// 有新版本时有一行(「有软件更新可用」)指向它,平时从「关于 › 更新 › 软件更新」进,
    /// 任何「检查更新」动作也会把窗口翻到这一页。
    case softwareUpdate
    /// 「Last.fm 账号建议」页(仿系统设置「Apple 账户建议」)。侧栏只在有待处理的建议时有一行指向它。
    case lastfmSuggestions
    /// 「实验室」总览页(LabsPage)。住在实验室的几页(`AccountDestination.livesInLabs`)没有自己的侧栏行,
    /// 停在它们上面时侧栏亮的是「实验室」这一行(见 `sidebarSelection`)。
    case labs
    /// 「实验室 › 自定义歌词来源」列表页(LyricPluginsPage),从实验室页那张卡点进来;侧栏同样亮「实验室」。
    case lyricPlugins
}

extension SettingsSidebarItem {
    /// `lyrimuse://settings/<路径>` → 侧栏目的地。路径表在 Core `SettingsDeepLink`。
    init?(deepLink: SettingsDeepLink) {
        switch deepLink {
        case .tab(let name):
            guard let tab = SettingsTab(rawValue: name) else { return nil }
            self = .tab(tab)
        case .account(let account):
            switch account {
            case .listenbrainz: self = .account(.listenBrainz)
            case .lastfm: self = .account(.lastfm)
            case .relay: self = .account(.stateRelay)
            case .bark: self = .account(.bark)
            case .discord: self = .account(.discord)
            }
        case .softwareUpdate: self = .softwareUpdate
        case .lastfmSuggestions: self = .lastfmSuggestions
        // 「关联平台」没有自己的页面:进上次停留的那个平台页,同点侧栏那一行(14 章决策 318)。
        case .linkedPlatforms:
            self = .account(.linkedPlatformTarget(current: nil,
                                                  remembered: UserDefaults.standard.string(forKey: LinkedPlatforms.lastPlatformKey)))
        case .labs: self = .labs
        case .lyricPlugins: self = .lyricPlugins
        }
    }

    /// 侧栏目的地 → `lyrimuse://settings/<路径>` 的路径,跟 `init(deepLink:)` 互逆。卡顿概况按它报设置页(`TelemetryHang.settingsPage`)。
    var deepLinkPath: String {
        switch self {
        case .tab(let tab): return tab.rawValue
        case .account(.listenBrainz): return "account/" + SettingsDeepLink.Account.listenbrainz.rawValue
        case .account(.lastfm): return "account/" + SettingsDeepLink.Account.lastfm.rawValue
        case .account(.stateRelay): return "account/" + SettingsDeepLink.Account.relay.rawValue
        case .account(.bark): return "account/" + SettingsDeepLink.Account.bark.rawValue
        case .account(.discord): return "account/" + SettingsDeepLink.Account.discord.rawValue
        case .softwareUpdate: return "software-update"
        case .lastfmSuggestions: return "lastfm-suggestions"
        case .labs: return "labs"
        case .lyricPlugins: return SettingsDeepLink.lyricPluginsPath
        }
    }
}

/// 设置窗里的"一个位置" = 顶层面板 + 这一页当前停在哪个二级分段(没有分段的页是 nil)。
///
/// 前进 / 后退按这个粒度记账。**页内那几个分段在用户眼里跟换页是同一件事**(「歌词」的
/// 获取/译文/效果/管理、「歌词显示」的悬浮歌词/灵动岛/菜单栏、Last.fm 账号页的统计/榜单/
/// 足迹/设置),只记到面板这一层的话,后退键会把用户在页内走过的那几步整个跳过。
///
/// `section` 存的是分段的 **rawValue 字符串**,不是某个枚举:三个分段枚举各自私有在自己
/// 那一页里、类型互不相通,而它们本来就有一份对外契约 —— 各自那个 @AppStorage 键里的字符串
/// (`SettingsSearchCatalog.lyricsSectionKey` / `LyricsSurface.appearanceSectionStorageKey` /
/// `SettingsSearchCatalog.lastfmSectionKey`),设置搜索跳转、菜单栏快捷入口走的也是这份契约。
struct SettingsLocation: Hashable {
    let panel: SettingsSidebarItem
    /// 没有二级分段的面板(播放器 / 快捷键 / 通用 / 关于 / 软件更新 / 其余账号页)是 nil。
    let section: String?
}

struct SettingsView: View {
    // 只用来在语言手动切换时让侧边栏/详情页的整棵子树重新渲染(sidebarLabel/
    // selectedCategoryTitle 这些顶层 chrome 文字不属于任何一个具体 tab,需要这一处
    // @ObservedObject 才会响应 AppSettings.appLanguage 的变化)——本身不在 body
    // 里读它的其它字段。
    @ObservedObject private var languageSettings = AppSettings.shared
    // 初值直接读盘(静态函数,属性初始化器里能调),不在 .onAppear 里再改一次——那样会先画一帧「歌词」
    // 再跳到上次的分类。见 SettingsTab.restoredLastTab。
    @State private var selection: SettingsSidebarItem? = .tab(SettingsTab.restoredLastTab())
    @AppStorage(SettingsTab.lastTabStorageKey) private var lastTabRaw = SettingsTab.lyrics.rawValue
    /// 上次停在「关联平台」里哪个平台页(`AccountDestination.linkedPlatformKey`),点那一行圆标以外的地方回到它。
    @AppStorage(LinkedPlatforms.lastPlatformKey) private var lastLinkedPlatform = ""
    /// 侧栏「播放器」项的警告徽标数据源,随设置窗口出现/消失启停。
    @StateObject private var playerHealth = PlayerHealthMonitor()
    /// 这扇窗口看不看得见。「歌词显示」页的几块预览靠它在被遮住 / 最小化时停表,
    /// 见 PreviewHostVisibility.swift。
    @StateObject private var windowSurface = SettingsWindowSurface(timeKind: .settings)
    /// 窗口关着时详情页换成占位,放下那一页的整棵视图树(见 ClosedWindowContent)。停在哪一页、前进后退记录在根视图上,留着。
    @StateObject private var closedContent = ClosedWindowContent()
    /// 此刻是哪个节日的彩蛋(日期或调试深链),见 Settings/FestivalEasterEgg.swift。
    @ObservedObject private var seasonal = SeasonalEasterEggState.shared
    /// 「有软件更新可用」那一行出不出现。只订阅这一位,不订阅整个 SparkleUpdaterManager(见 SoftwareUpdateBadge)。
    @ObservedObject private var updateBadge = SoftwareUpdateBadge.shared
    /// 「Last.fm 账号建议」那一行出不出现、计数几条。只订阅这一份列表(见 LastfmSuggestionsStore)。
    @ObservedObject private var suggestions = LastfmSuggestionsStore.shared
    /// 侧栏顶部搜索框的文字。非空时侧栏 List 换成结果列表;不持久化。
    @State private var settingsSearchText = ""
    /// 搜索框的焦点。放在这里而不是搜索框自己身上,因为让出焦点的时机在这一层:选了侧栏别的分类、
    /// 打开了一条结果,光标就不该继续在搜索框里闪。
    @FocusState private var settingsSearchFocused: Bool
    /// 搜索命中后的"高亮哪几行 / 展开哪个抽屉"信号,经 Environment 下发给行组件与三个「全部设置」
    /// 抽屉(Settings/SettingsSearch.swift)。
    @ObservedObject private var searchRouter = SettingsSearchRouter.shared

    // MARK: - 前进 / 后退

    /// 各页内二级分段的当前值:「歌词」(获取/译文/调整/管理)、「播放器」(播放器/联动/权限与服务)、
    /// 「歌词显示」(悬浮歌词/灵动岛/菜单栏…)、Last.fm 与 Discord 账号页。
    ///
    /// 这里是同一批 UserDefaults 键的**第二个**观察者 —— 真正画分段选择器的是各自那一页,
    /// 顶层读它们只为把「当前停在哪一段」并进前进 / 后退的位置里。
    ///
    /// 默认值必须跟那一页自己的 @AppStorage 一字不差:对不上的话,「一次都没换过分段」这个
    /// 位置会被记成另一段,后退回去就换错段。三个默认值都取共用常量,selftest 拿各页枚举的
    /// 首个 case 钉着。
    @AppStorage(SettingsSearchCatalog.lyricsSectionKey)
    private var lyricsSectionRaw = SettingsSearchCatalog.lyricsSectionDefault
    @AppStorage(LyricsSurface.appearanceSectionStorageKey)
    private var appearanceSectionRaw = LyricsSurface.overlay.appearanceSectionRawValue
    @AppStorage(SettingsSearchCatalog.lastfmSectionKey)
    private var lastfmSectionRaw = SettingsSearchCatalog.lastfmSectionDefault
    @AppStorage(SettingsSearchCatalog.discordSectionKey)
    private var discordSectionRaw = SettingsSearchCatalog.discordSectionDefault
    @AppStorage(SettingsSearchCatalog.listenBrainzSectionKey)
    private var listenBrainzSectionRaw = SettingsSearchCatalog.listenBrainzSectionDefault
    @AppStorage(SettingsSearchCatalog.playerSectionKey)
    private var playerSectionRaw = SettingsSearchCatalog.playerSectionDefault

    /// 走过的位置序列 + 当前停在第几个。语义跟系统「系统设置」逐条对齐:
    ///   · 后退回到上一个位置、前进再走回来;
    ///   · **从历史中间跳去一个新位置时,前面那一截被截断**(同浏览器);
    ///   · 重复进入当前这一个位置不产生新记录(点侧栏里已经亮着的那一行、点已经选中的那一段);
    ///   · 两颗键常驻、不可用时置灰 —— 不做"没历史就隐藏",位置忽有忽无比置灰更难用,
    ///     系统设置也是常驻置灰。
    ///
    /// 记账粒度是 `SettingsLocation`(顶层面板 + 页内二级分段),理由见那个类型的头注。
    /// 序列与游标那套逻辑整块在 Core(`NavigationHistory`,纯值语义、selftest 覆盖):
    /// 截断、去重、封顶、起点这几件都有边界,写在 View 里就只能靠肉眼守。
    @State private var history = NavigationHistory<SettingsLocation>()

    /// 前进 / 后退自己造成的那次位置变化不该再写回历史 —— 否则后退一步立刻被记成一次新跳转、
    /// 前进那半截当场被截断,两颗键就只剩后退能用。
    ///
    /// 存的是**目标位置**,不是一个"正在导航"的布尔开关:一次跳转要同时改 `selection` 和分段键
    /// 两处状态,SwiftUI 不保证它们并成同一帧。布尔开关会被中间那一帧(新面板 + 它原来停的分段)
    /// 吃掉,那一帧随即被当成一次真跳转记下来;比对目标位置是"到了才放行",中间几帧都不怕。
    /// 这个字段留在 View 这边(而不是塞进 Core):它描述的是 SwiftUI 那条单向数据流的性质,
    /// 跟历史本身无关。
    @State private var historyNavigationTarget: SettingsLocation?

    /// 这一页当前停在哪个二级分段;没有分段的面板是 nil。
    ///
    /// 新加一处页内分段时,这里和 `applySection` 要一起接上 —— 漏了不会编译报错,表现是
    /// 后退键把那几步整个跳过。设置搜索目录里也要有对应的 `sectionKey`(selftest 按两边的
    /// 键数量对账)。
    private func section(of panel: SettingsSidebarItem) -> String? {
        switch panel {
        case .tab(.lyrics): return lyricsSectionRaw
        case .tab(.player): return playerSectionRaw
        case .tab(.appearance): return appearanceSectionRaw
        case .account(.lastfm): return lastfmSectionRaw
        case .account(.discord): return discordSectionRaw
        case .account(.listenBrainz): return listenBrainzSectionRaw
        default: return nil
        }
    }

    /// 当前位置 = 选中的面板 + 那一页此刻停的分段。`selection` 为 nil(什么都没选中)时没有位置。
    private var currentLocation: SettingsLocation? {
        selection.map { SettingsLocation(panel: $0, section: section(of: $0)) }
    }

    /// 卡顿概况里的设置页(`TelemetryHang.settingsPages` 里的取值);窗口关着(内容已换成占位)时为 nil。
    private var telemetryPage: String? {
        guard !closedContent.released, let location = currentLocation else { return nil }
        return TelemetryHang.settingsPage(path: location.panel.deepLinkPath, section: location.section)
    }

    /// 把位置里的分段写回那一页的键。没有分段的位置什么都不做。
    private func applySection(_ location: SettingsLocation) {
        guard let section = location.section else { return }
        switch location.panel {
        case .tab(.lyrics): lyricsSectionRaw = section
        case .tab(.player): playerSectionRaw = section
        case .tab(.appearance): appearanceSectionRaw = section
        case .account(.lastfm): lastfmSectionRaw = section
        case .account(.discord): discordSectionRaw = section
        case .account(.listenBrainz): listenBrainzSectionRaw = section
        default: break
        }
    }

    /// 窗口刚出现时种下起点。此刻这个位置是"打开就在这儿",不是一次跳转,所以它只当历史的
    /// 第 0 项 —— 不这么种的话,刚打开设置窗就有一颗能点的后退键,退回一个从没露过面的页面。
    private func seedHistory() { history.seed(currentLocation) }

    /// 跳到历史里的某个位置。**先写分段、再换面板**:反过来会先画一帧"新面板 + 它上次停的分段",
    /// 再跳到目标分段,肉眼看得见闪一下。
    private func navigate(to target: SettingsLocation) {
        historyNavigationTarget = target
        applySection(target)
        selection = target.panel
    }

    private func goBack() {
        guard let target = history.goBack() else { return }
        navigate(to: target)
    }

    private func goForward() {
        guard let target = history.goForward() else { return }
        navigate(to: target)
    }

    /// 记一次跳转。改位置的入口有五路(侧栏点选、搜索命中、账号页内跳转、AppActions 的信箱与
    /// subject、三处页内分段选择器 —— 最后这路还包括悬浮歌词 / 灵动岛 / 菜单栏那几个"去设置里改"
    /// 的快捷入口,它们是直接写分段键的),全部经 `.onChange(of: currentLocation)` 汇到这里 ——
    /// 让各入口自己记迟早漏一个,而漏掉的那条在界面上表现为"后退键跳过了一页"。
    private func recordHistory(_ location: SettingsLocation?) {
        // nil 是"什么都没选中"(比如「有软件更新可用」那一行消失时 List 清掉选中),不是一个能
        // 回去的位置。抑制也一并解除:目标位置若永远等不到,两颗键会从此不再记账。
        guard let location else {
            historyNavigationTarget = nil
            return
        }
        if let target = historyNavigationTarget {
            // 到达目标才解除抑制;在那之前的中间帧同样不记。
            if location == target { historyNavigationTarget = nil }
            return
        }
        history.record(location)
    }

    /// 后退键。跟前进键分开两个 `ToolbarItem` 摆在同一个 placement 里 —— macOS 26 会把
    /// 相邻的工具栏项自动拼成一枚胶囊(中间一道分隔线),正是系统设置那对键的样子。
    ///
    /// **不要包 `ControlGroup`**:那样工具栏里只渲染得出第一颗键、前进那颗整个消失,
    /// 而且整组被挤到标题下面居中(实测截图)。`ControlGroup` 是给内容区用的,放进
    /// `ToolbarItem` 会跟工具栏自己的分组逻辑打架。
    @ViewBuilder private var historyBackButton: some View {
        Button(action: goBack) {
            Label(L10n.t("后退"), systemImage: "chevron.backward")
        }
        .disabled(!history.canGoBack)
        .help(L10n.t("后退"))
        // ⌘[ / ⌘] 跟 Safari、访达、系统设置同一套;本仓没有别处占这两个组合。
        .keyboardShortcut("[", modifiers: .command)
    }

    @ViewBuilder private var historyForwardButton: some View {
        Button(action: goForward) {
            Label(L10n.t("前进"), systemImage: "chevron.forward")
        }
        .disabled(!history.canGoForward)
        .help(L10n.t("前进"))
        .keyboardShortcut("]", modifiers: .command)
    }

    private var isSearchingSettings: Bool {
        !settingsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var settingsSearchHits: [SettingsSearchHit] {
        SettingsSearchIndex.shared.search(settingsSearchText)
    }

    /// 搜索时侧栏 List 的内容:结果行(那一页的图标、标题、面包屑),或一句"没找到"。
    @ViewBuilder private var settingsSearchResultsSection: some View {
        let hits = settingsSearchHits
        if hits.isEmpty {
            Text(L10n.t("未找到匹配的设置"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
        } else {
            Section {
                ForEach(hits) { hit in
                    SettingsSearchResultRow(hit: hit) { openSettingsSearchHit(hit) }
                }
            }
        }
    }

    private func openFirstSettingsSearchResult() {
        if let first = settingsSearchHits.first { openSettingsSearchHit(first) }
    }

    /// 命中一条:翻分类 → 切分段(写那一页的 @AppStorage 键,那边立刻跟着翻)→ 发高亮 / 展抽屉信号 →
    /// 清空搜索框。目录条目怎么写见 Core `SettingsSearchCatalog` 头注。
    private func openSettingsSearchHit(_ hit: SettingsSearchHit, highlightFor duration: TimeInterval = SettingsSearchRouter.highlightDuration) {
        let entry = hit.entry
        // 先写分段、再换面板(同 navigate(to:)):反过来"新面板 + 它上次停的分段"会自成一个位置,
        // 既闪一下,也会在前进 / 后退的历史里多出一条用户从没停过的记录。
        if let key = entry.sectionKey, let value = entry.sectionValue {
            UserDefaults.standard.set(value, forKey: key)
        }
        // 「歌词窗口」那一段只在一种尺寸的预览下才有的行:预览先切到那个尺寸,行才在页面上(14 章决策 56)。
        if let mini = entry.lyricsWindowMini {
            UserDefaults.standard.set(mini, forKey: LyricsWindowPreviewStage.showsMiniStorageKey)
        }
        switch entry.destination {
        case .tab(let raw):
            if let tab = SettingsTab(rawValue: raw) { selection = .tab(tab) }
        case .softwareUpdate:
            selection = .softwareUpdate
        case .labs:
            selection = .labs
        case .lyricPlugins:
            selection = .lyricPlugins
        case .account(let name):
            if let destination = AccountDestination.allCases.first(where: { String(describing: $0) == name }) {
                selection = .account(destination)
            }
        }
        searchRouter.reveal(hit, for: duration)
        settingsSearchText = ""
        settingsSearchFocused = false
    }

    /// 平时(不在搜索)的侧栏内容,按系统「设置」的侧栏排布(对照表见
    /// Settings/SettingsSidebarChrome.swift 头注):
    ///   ① 身份区(Last.fm 头像 + 用户名,其下「关联平台」一行:ListenBrainz、Discord)+ 有待处理建议时的「Last.fm 账号建议」行 + 有新版本时的「有软件更新可用」行;
    ///   ② 六个分类和「推送提醒」(排在「通用」前面,行尾带推送状态),分组之间只留空白、不加小标题 —— 系统设置的侧栏没有这种标题;
    ///   ③ 「实验室」单独一组、一行普通分类,点进去是总览页(LabsPage)。别改回可折叠的 Section:折叠标题是一行淡灰小字,
    ///      看不出能点,而且每次开窗都是收起的,里面的功能不翻就不知道有。见 14 章决策 106。
    @ViewBuilder private var sidebarSections: some View {
        Section {
            Button { selection = .account(.lastfm) } label: {
                LastfmIdentityRow()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tag(SettingsSidebarItem.account(.lastfm))
            // 「关联平台」固定排在 Last.fm 下面、两行提示前面:提示行有事才出现,排在它们后面它就会跟着上下跳。ListenBrainz、Discord
            // 都在这一行里,没有自己的页面:点哪个圆标进哪个平台页,点别处、键盘选中进上次停留的那个。tag 就是那一页,停在
            // 平台页时这一行算选中。见 14 章决策 317、318。
            LinkedPlatformsRow(current: currentLinkedPlatform, rowTarget: linkedPlatformTarget) { selection = .account($0) }
                .tag(SettingsSidebarItem.account(linkedPlatformTarget))
            if !suggestions.items.isEmpty {
                // 仿系统设置身份区下面的「Apple 账户建议 ①」:有待处理的建议才有这一行,点了进建议页、这一行亮起来。
                LastfmSuggestionsSidebarRow(count: suggestions.items.count)
                    .tag(SettingsSidebarItem.lastfmSuggestions)
            }
            if updateBadge.isVisible {
                // 点了就是选中「软件更新」页(tag),跟系统设置一样这一行会亮起来。
                SoftwareUpdateSidebarRow()
                    .tag(SettingsSidebarItem.softwareUpdate)
            }
        }

        Section {
            sidebarLabel(.lyrics)
            sidebarLabel(.player)
            sidebarLabel(.appearance)
            sidebarLabel(.shortcuts)
            AccountSidebarRow(destination: .bark)
                .tag(SettingsSidebarItem.account(.bark))
            sidebarLabel(.general)
            Button { selection = .tab(.about) } label: {
                sidebarLabel(.about)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tag(SettingsSidebarItem.tab(.about))
        }

        Section {
            // 停在实验室的某一页时这一行已经算选中,List 不会再写一次选中:点它回总览靠这颗按钮(同系统设置点上一级回到它的首页)。
            // 侧栏 List 的行上 `onTapGesture` / `simultaneousGesture` 都收不到点击(实测),行里的按钮收得到。
            Button { selection = .labs } label: {
                LabsSidebarRow()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 最后一行的下沿:侧栏底部的节日摆件拿它判放不放得下(FestivalSidebarFooter)。只写进那份布局对象,根视图不重算。
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                seasonal.sidebarLayout.update(lastRowBottom: $0)
            }
            .tag(SettingsSidebarItem.labs)
        }
    }

    /// 正停在「关联平台」里的哪个平台页;停在别的页时 nil。
    private var currentLinkedPlatform: AccountDestination? {
        if case .account(let destination)? = selection, destination.livesInLinkedPlatforms { return destination }
        return nil
    }

    /// 「关联平台」那一行圆标以外的地方点了、键盘选中了进哪个平台页,也是这一行的 tag。
    private var linkedPlatformTarget: AccountDestination {
        .linkedPlatformTarget(current: currentLinkedPlatform, remembered: lastLinkedPlatform)
    }

    /// 交给侧栏 List 的选中:停在某一页而侧栏没有它自己那一行时,亮它的上一级(同系统设置进到子页面时侧栏亮着上一级):
    /// 实验室的几页亮「实验室」;「软件更新」页在「有软件更新可用」那一行不在时亮「关于」;「Last.fm 账号建议」页在建议处理完、
    /// 那一行消失后亮 Last.fm 身份行。其余原样(ListenBrainz、Discord 两页不用换:「关联平台」那一行的 tag 跟着当前平台页走)。
    /// 写回时原样写进 `selection`。亮着上一级时 List 不会再写一次选中,所以「实验室」「关于」、身份行这几行都包在按钮里,点了直接写 `selection`。
    private var sidebarSelection: Binding<SettingsSidebarItem?> {
        Binding(
            get: {
                switch selection {
                case .account(let destination)? where destination.livesInLabs: return .labs
                case .lyricPlugins?: return .labs
                case .softwareUpdate? where !updateBadge.isVisible: return .tab(.about)
                case .lastfmSuggestions? where suggestions.items.isEmpty: return .account(.lastfm)
                default: return selection
                }
            },
            set: { selection = $0 }
        )
    }

    var body: some View {
        // 在根视图求值时写,新一页的详情排版之前就已记下:卡在新一页排版里的卡顿报的是这一页。别挪进 onChange(见 14 章决策 241)。
        let _ = SettingsPageSnapshot.shared.set(telemetryPage)
        NavigationSplitView {
            List(selection: sidebarSelection) {
                // 搜索框里有字时整张侧栏换成结果列表(系统设置就是这么做的);清空就回来。
                // 分类内容本体在 sidebarSections。
                if isSearchingSettings {
                    settingsSearchResultsSection
                } else {
                    sidebarSections
                }
            }
            .listStyle(.sidebar)
            // 节日里侧栏底部一件能点的摆件:盖在列表上、贴底,不随列表滚,只有摆件本身接点击;放不下(侧栏太矮)、在搜索、
            // 窗口关着时不画。
            .overlay(alignment: .bottom) {
                if !isSearchingSettings, !closedContent.released, let festival = seasonal.festival {
                    FestivalSidebarFooter(festival: festival, layout: seasonal.sidebarLayout)
                }
            }
            // 搜索框钉在侧栏顶部、不随列表滚。
            .safeAreaInset(edge: .top, spacing: 0) {
                SettingsSearchField(text: $settingsSearchText, focused: $settingsSearchFocused,
                                    onSubmit: openFirstSettingsSearchResult)
            }
            // 去掉 NavigationSplitView 自动塞进工具栏的那颗"隐藏边栏"按钮:这个窗口的
            // 侧边栏就是它唯一的导航方式,收起来之后整扇窗口只剩内容、没有任何切换分类的
            // 入口,是个只会把人卡住的开关。拖分隔线也收不起来,见 SettingsSidebarCollapseGuard。
            .toolbar(removing: .sidebarToggle)
            // 宽度放得下当前语言里最长的那一行(sidebarWidth)。这个修饰符必须是这一列最外层的那个:排在
            // .toolbar(removing:) 前面会整个失效,侧栏退回 AppKit 默认的最窄 140、不限宽,首次打开只有约 144pt。见 14 章决策 58。
            .navigationSplitViewColumnWidth(min: sidebarWidth, ideal: sidebarWidth,
                                            max: SettingsSidebarWidth.maxWidth(sidebarWidth))
        } detail: {
            Group {
                switch selection {
                case .tab(.lyrics): LyricsSettingsTab()
                case .tab(.player): PlayerSettingsTab()
                case .tab(.appearance): AppearanceSettingsTab()
                case .tab(.shortcuts): ShortcutsSettingsTab()
                case .tab(.general): GeneralSettingsTab()
                case .tab(.about): AboutSettingsTab()
                case .softwareUpdate: SoftwareUpdatePage()
                case .lastfmSuggestions: LastfmSuggestionsPage()
                case .labs: LabsPage(openLyricPlugins: { selection = .lyricPlugins }) { selection = .account($0) }
                case .lyricPlugins: LyricPluginsPage()
                case .account(let destination):
                    AccountLinkingTab(destination: destination, onJumpToAccount: { target in
                        selection = .account(target)
                    })
                case nil: ContentUnavailableView(L10n.t("选择左侧的设置分类"), systemImage: "gearshape")
                }
            }
            .releasedWhenWindowClosed(closedContent)
            // 配置文件损坏告示:平时零高度;config.json / features.json 任一启动时
            // 判定为损坏就钉在 detail 列顶部,不挑分页 —— 那时所有保存都被拒,用户在哪一页拨开关都会撞上。
            .safeAreaInset(edge: .top, spacing: 0) { ConfigFileDamageBanner() }
            // 应用到后台服务的状态条:重启进行中 / 失败 + 重试 / 服务停用提示。浮在 detail 列
            // 底部(overlay 不是 inset:它随每次拨开关出现又消失,inset 会让整页内容跳),一处覆盖 20 多个保存调用点。
            .overlay(alignment: .bottom) { EngineApplyStatusBar() }
            // 窗口**标题**钉死成「设置」,当前分类用副标题。别改回"标题=当前面板名"那套(系统
            // 「系统设置」的做法):那套设计假设这扇窗口有自己独占的 Dock 图标,而这个 App 的
            // Dock/Window 菜单是"设置"/"歌词管理"/"歌词窗口"四扇窗共用的**同一个**图标,右键菜单里
            // 蹦出一条"通用"或"外观",完全看不出它是设置窗口。副标题只出现在标题栏、不会进 Window
            // 菜单/Dock 右键列表,分类上下文照样留得住,只是不再顶替窗口的身份。
            .navigationTitle(L10n.t("设置"))
            .navigationSubtitle(selectedCategoryTitle)
        }
        // 前进 / 后退挂在 NavigationSplitView 整体上,不挂 detail 那一侧:detail 每换一页,挂在它上面的工具栏项
        // 都会被 SwiftUI 摘掉再插回,AppKit 跟着把整条玻璃工具栏重排一遍(每次切页约 20ms,挂在这里约 2ms,
        // 14 章决策 112)。挂在这里 `.navigation` 照样落在侧栏右边那段工具栏的最左端(装机截图核过),
        // 侧栏那边用 `.toolbar(removing: .sidebarToggle)` 腾空了这一格。
        .toolbar {
            ToolbarItem(placement: .navigation) { historyBackButton }
            ToolbarItem(placement: .navigation) { historyForwardButton }
            // 这里**不需要**尾部弹性间隔。曾经加过一个 `ToolbarSpacer`,以为是
            // macOS 26 把 `.navigation` 这一组居中了 —— 装机截图证明加了没有任何变化,
            // 真正的原因是窗口的 `toolbarStyle`(见 SettingsWindowConfigurator)。
        }
        // 宽度:NavigationSplitView 比原来的 TabView 多一列侧边栏,整体相应加宽;同样不设
        // maxWidth/固定高度,各分类继续按内容自动撑高。
        // 高度这一档是跟着「歌词显示」页定的 —— 六页里它最高,它放得下别的页就都放得下。
        // 那一页带页内大标题(68pt,见 AppearanceSettingsTab 里 SettingsPage 那处注释):标题栏
        // 吃掉 32pt,「桌面悬浮歌词」总开关卡的底边落在 605pt、「全部设置」抽屉头的底边在 658pt,
        // 再加 28pt 下留白 = 686pt —— 690 是"悬浮歌词这一段整段不用滚"的下限,720 再多留一点余量。
        //
        // **minHeight 是这两个数里唯一真的能改到已有窗口的那一档。** 这扇窗是 SwiftUI 的
        // `Settings` 场景,尺寸由 macOS 自动存档,idealHeight 只在没有存档时(首次打开 / 重置)
        // 说了算 —— 已经存在的窗口只会被 minHeight 顶上来。所以这一档不能按"别比头部还矮"那种
        // 下限来定,要顶到那张总开关卡整张露出来之上才算数。
        //
        // 侧栏比设计宽度(205)宽出来多少(英文),窗口的默认宽度就加多少,右边内容区的宽度不跟着变窄。最窄宽度是侧栏
        // 拉到最宽再加 540(SettingsSidebarWidth.windowMinWidth):灵动岛编辑台的舞台在窗口最窄时还要有 499;西语、法语这类
        // 文字长的语言加到 640,整页按正常尺寸排,不靠收窄控件塞进去。
        // 高度按屏幕可用高度封顶(`SettingsWindowHeight`):最小高度比屏幕还高时,按内容定尺寸的设置窗口跟系统来回拉扯。
        .frame(minWidth: windowMinWidth, idealWidth: max(860 + sidebarExtraWidth, windowMinWidth),
               minHeight: SettingsWindowHeight.minimum(visibleHeight: NSScreen.main?.visibleFrame.height),
               idealHeight: SettingsWindowHeight.ideal(visibleHeight: NSScreen.main?.visibleFrame.height))
        // 设置搜索的两路信号只在这扇窗口的子树里有值;别处复用行组件拿到的是默认值,不受影响。
        .environment(\.settingsSearchHighlightedTitles, searchRouter.highlightedTitles)
        .environment(\.settingsSearchPendingDrawer, searchRouter.pendingDrawer)
        // 本机验证用的 `debug/settings-search?q=`:同在搜索框里搜这个词、点第一条结果(DebugDeepLinks)。
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.settingsSearchNotification)) { note in
            guard let query = note.object as? String, let hit = SettingsSearchIndex.shared.search(query).first else { return }
            openSettingsSearchHit(hit, highlightFor: (note.userInfo?["hold"] as? Int).map(TimeInterval.init) ?? SettingsSearchRouter.highlightDuration)
        }
        .environment(\.previewHostVisible, windowSurface.isVisible)
        .environment(\.settingsFestival, seasonal.festival)
        .environment(\.settingsSegmentsFollowWindow, true)
        // 播放器页那张引擎状态卡直接用它发布的状态,不再自己每 2 秒起一次 launchctl。
        .environmentObject(playerHealth)
        .background(SettingsWindowConfigurator(surface: windowSurface, sidebarDefaultWidth: sidebarWidth))
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.settingsVisibilityNotification)) {
            windowSurface.debugOverride = ($0.object as? NSNumber)?.boolValue
        }
        // 见 AppActions.pendingSettingsSelection 注释——Onboarding 的 Last.fm 步骤
        // 借这个信箱指定"这次打开设置窗口要直接停在哪个分类",这里读一次就清空,不影响
        // 之后用户正常打开设置窗口(默认回到上次停留的顶层分类,见 SettingsTab.restoredLastTab)。
        .onAppear {
            if let pending = AppActions.shared.pendingSettingsSelection {
                selection = pending
                AppActions.shared.pendingSettingsSelection = nil
            }
            // 必须排在信箱之后:那一句才决定了用户真正看到的第一页,种早了会把一个
            // 没露过面的页面留在后退键底下。见 seedHistory。
            seedHistory()
        }
        // 窗口**已经开着**时走这条:上面那个 .onAppear 只在窗口新建那一次跑,不会再有第二次
        // (见 AppActions.requestSettings)。两条都要,因为反过来也成立 —— 窗口还没建时
        // subject 发出去没人接,那次得靠信箱。
        .onReceive(AppActions.shared.selectionRequests) { item in
            selection = item
            // 同一次请求在信箱里的那份一并清掉,免得下次新建窗口时又被它顶一次。
            AppActions.shared.pendingSettingsSelection = nil
        }
        // 记住顶层分类(见 SettingsTab.lastTabStorageKey)。只记 .tab:账号页、实验室的落点由引导页的信箱和深链管。
        // 六个顶层分类都记,包括「关于」——上次停在低频页下次也落在那里,行为可预测。
        // 「关联平台」里的平台页另记一份(`lastLinkedPlatform`),只管点那一行进哪个平台,不管开窗落在哪。
        .onChange(of: selection) { previous, item in
            if case .tab(let tab)? = item { lastTabRaw = tab.rawValue }
            if case .account(let destination)? = item, destination.livesInLinkedPlatforms {
                lastLinkedPlatform = destination.linkedPlatformKey
            }
            // 选中的那一行从侧栏里消失时,List 会把选中清成 nil:「有软件更新可用」随更新装完 / 跳过而消失、
            // 输入搜索词后侧栏整个换成结果列表都是。页面本身还在,别退成
            // 「选择左侧的设置分类」(清空搜索后也回不来),把选中放回去(此时侧栏没有行亮着)。
            // 用户在侧栏里点不出「什么都不选」,所以凡是变成 nil 都是这种情形。
            if item == nil, let previous {
                selection = previous
                return
            }
            // 选到别的分类了,搜索框的光标就别再闪。
            settingsSearchFocused = false
        }
        // 前进 / 后退的唯一记账口。盯的是**位置**(面板 + 页内分段)而不是 `selection`:页内换个
        // 分段跟换页是同一件事,只盯 selection 会让后退键跳过那一步。见 recordHistory 头注。
        .onChange(of: currentLocation) { _, location in
            recordHistory(location)
        }
        // 见 AuxiliaryWindowActivation 注释——只记账,不碰 Dock 图标,
        // "在 Dock 中显示"这个永久偏好是唯一的决定者。
        // 点空白处让输入框失焦,见 EndEditingOnOutsideClick。
        .background(EndEditingOnOutsideClick())
        .onAppear {
            guard closedContent.windowAppeared() else { return }
            AuxiliaryWindowActivation.windowDidAppear("settings")
            playerHealth.start()
            SettingsSearchIndex.shared.prefetch()
            // 侧栏身份区的头像:行内 .task 在侧栏 List 的行上不触发,从这里拉一次,
            // 之后由 LastfmAvatarStore 盯着配置变化。
            LastfmAvatarStore.shared.refreshFromConfig()
        }
        // 窗口被挡住 / 最小化时停掉侧栏那条健康检查(每拍一次 tccd 查询 + 一个 launchctl 子进程),
        // 重新看得见时 start 会先补查一次。
        .onChange(of: windowSurface.isVisible) { _, visible in
            if visible { playerHealth.start() } else { playerHealth.stop() }
        }
        .onDisappear {
            guard closedContent.windowDisappeared() else { return }
            SettingsPageSnapshot.shared.set(nil)
            AuxiliaryWindowActivation.windowDidDisappear("settings")
            playerHealth.stop()
            // 「软件更新」页攥着的 Sparkle 回复(找到了 / 下完待装)随窗口一起放掉,见那边注释。
            SparkleUpdaterManager.shared.settingsWindowClosed()
            closedContent.release(windowSurface.window)
        }
    }

    // 保持单行(图标+标题),不加状态小字——账号行有状态是因为账号真的有"连没连上"
    // 这个概念,这几个纯设置分类没有对应的状态,硬凑一行小字是本末倒置。
    //
    // 唯一的例外是「播放器」:它有真实的健康状态(自动化权限被拒 / 后台采集服务没在跑会让歌词直接停摆,
    // 完全磁盘访问被拒 / 缺辅助功能会让用到它们的那几家少本机歌词、进度没法校准),所以标题尾部带一枚红色计数徽标(SidebarCountBadge,数字 = 警告
    // 条数),跟「有软件更新可用 ①」同一套视觉,悬停看原因。判定规则见 Core `PlayerHealth`,
    // 平时不亮。
    private func sidebarLabel(_ tab: SettingsTab) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(tab.title)
                if tab == .player, let warning = playerHealth.warningText {
                    Spacer(minLength: 4)
                    SidebarCountBadge(count: max(1, playerHealth.warnings.count))
                        .help(warning)
                        .accessibilityLabel(warning)
                }
            }
        } icon: {
            // 节日里只换侧栏这一处「关于」的图标;`SettingsTab.icon` 不动,设置搜索和功能清单里的「关于」照旧。
            if tab == .about, let festival = seasonal.festival {
                FestivalAboutBadge(festival: festival)
            } else {
                iconBadge(tab.icon, tint: tab.tint, top: tab.tintTop)
            }
        }
        .tag(SettingsSidebarItem.tab(tab))
    }

    /// 侧栏宽度:放得下当前语言里每一行的文字,不低于 205(SettingsSidebarWidth)。行的文字跟各行视图用的是同一处;
    /// 身份区的用户名是用户自己的数据,不算在内。「播放器」按带警告徽标算、身份区已连接的副标题按挂着异常提示算,冒出来时宽度不跳。
    private var sidebarWidth: CGFloat {
        var rows: [SettingsSidebarWidth.Row] = SettingsTab.allCases.map {
            $0 == .player ? .labelWithBadge($0.title) : .label($0.title)
        }
        rows.append(.linkedPlatforms(LinkedPlatformsRow.title, count: AccountDestination.linkedPlatforms.count))
        rows.append(.account(LabsSidebarRow.title))
        rows.append(.account(AccountDestination.bark.title))
        rows += [.badge(SoftwareUpdateSidebarRow.title), .badge(LastfmSuggestionsSidebarRow.title),
                 .identityTitle(LastfmIdentityRow.connectTitle),
                 .identitySubtitle(LastfmIdentityRow.connectSubtitle), .identitySubtitleWithAlert(LastfmIdentityRow.connectedSubtitle)]
        let sizeMode = UserDefaults.standard.integer(forKey: SettingsSidebarWidth.sizeModeDefaultsKey)
        if let memo = Self.sidebarWidthMemo, memo.rows == rows, memo.sizeMode == sizeMode { return memo.width }
        let width = SettingsSidebarWidth.fitting(rows, sizeMode: sizeMode)
        Self.sidebarWidthMemo = (rows, sizeMode, width)
        return width
    }

    /// 上一次量出的侧栏宽度和它的输入。切页时 body 重估、这个属性一趟要读四次,文字和档位没变就不再逐行量字
    /// (每次切页约 5ms,见 14 章决策 112);换界面语言、换系统「侧栏图标大小」时输入变了,照常重量。
    private static var sidebarWidthMemo: (rows: [SettingsSidebarWidth.Row], sizeMode: Int, width: CGFloat)?

    /// 侧栏比设计宽度宽出来的部分。
    private var sidebarExtraWidth: CGFloat { sidebarWidth - SettingsSidebarWidth.designWidth }
    private var windowMinWidth: CGFloat { SettingsSidebarWidth.windowMinWidth(sidebarWidth, language: L10n.current) }

    /// 标题栏「设置」后面那一段。侧栏没有自己那一行的子页带上一级:「关联平台 › ListenBrainz」「实验室 › 网页推送」。
    private var selectedCategoryTitle: String {
        switch selection {
        case .tab(let tab): return tab.title
        case .account(let destination) where destination.livesInLinkedPlatforms:
            return LinkedPlatformsRow.title + " › " + destination.title
        case .account(let destination) where destination.livesInLabs:
            return L10n.t("实验室") + " › " + destination.title
        case .account(let destination): return destination.title
        case .softwareUpdate: return L10n.t("软件更新")
        case .lastfmSuggestions: return L10n.t("Last.fm 账号建议")
        case .labs: return L10n.t("实验室")
        case .lyricPlugins: return L10n.t("实验室") + " › " + L10n.t("自定义歌词来源")
        case nil: return L10n.t("设置")
        }
    }
}

// 歌词相关设置的统一入口,也扛下原"播放"tab 的"数据源"设置(远程/本地+Relay 地址,
// 现在叫"播放状态来源")。
/// 「同时存为」那一行的「删除副本…」:换格式那一趟没做完时点不了(同下拉框)。
private struct LyricsWordFormatDeleteCopiesButton: View {
    let action: () -> Void
    @ObservedObject private var monitor = LyricsWordFormatSwitchMonitor.shared

    var body: some View {
        Button(L10n.t("删除副本…"), action: action)
            .buttonStyle(.link)
            .disabled(monitor.isBusy)
    }
}

/// 设置 › 歌词 › 管理 › 存储的「逐字歌词格式」:歌词文件夹里逐字歌词写成哪种格式。副标题只说当前选中的那种;换格式时换成备份 /
/// 改存的进度,做完说一声「已改存」(`LyricsWordFormatSwitchMonitor`),这期间下拉框锁住。
private struct LyricsWordFormatRow: View {
    let primary: LyricsWordFormat
    let onPick: (LyricsWordFormat) -> Void
    @ObservedObject private var monitor = LyricsWordFormatSwitchMonitor.shared

    var body: some View {
        let display = monitor.display
        SettingsRow(
            icon: "doc.text",
            title: L10n.t("逐字歌词格式"),
            subtitle: display == .idle ? LyricsSettingsTab.lyricsWordFormatDetail(primary) : nil,
            footer: display == .idle ? nil : AnyView(status(display))
        ) {
            HStack(spacing: 8) {
                if monitor.isBusy {
                    ProgressView().controlSize(.small)
                }
                SettingsGlassPopoverMenu(
                    title: LyricsSettingsTab.lyricsWordFormatName(primary),
                    items: LyricsWordFormat.allCases,
                    itemLabel: LyricsSettingsTab.lyricsWordFormatName,
                    isChecked: { $0 == primary },
                    height: 28
                ) { onPick($0) }
                .fixedSize()
                .disabled(monitor.isBusy)
                // 玻璃下拉框的按钮样式不看禁用状态,锁住时自己调淡。
                .opacity(monitor.isBusy ? 0.5 : 1)
            }
        }
    }

    /// 一句状态 + 进度条(总数还没数出来时是不定进度)。
    @ViewBuilder
    private func status(_ display: LyricsWordFormatSwitchMonitor.Display) -> some View {
        let name = LyricsSettingsTab.lyricsWordFormatName(monitor.formats.first ?? primary)
        // 删副本那一趟说「删除」,别说「改存为主格式」:用户点的是「删除副本…」。
        let removed = monitor.removing.isEmpty ? nil : L10n.list(monitor.removing.map(LyricsSettingsTab.lyricsWordFormatName))
        VStack(alignment: .leading, spacing: 5) {
            switch display {
            case .idle:
                EmptyView()
            case .backingUp:
                statusText(L10n.t("删除前先备份歌词…"))
                bar(ProgressView())
            case .phase(.waiting):
                statusText(removed.map { String(format: L10n.t("正在删除 %@ 副本…"), $0) }
                           ?? String(format: L10n.t("正在改存为 %@…"), name))
                bar(ProgressView())
            case let .phase(.converting(done, total)):
                statusText(removed.map {
                    String(format: L10n.t("正在删除 %1$@ 副本… %2$@ / %3$@ 首"), $0,
                           done.formatted(), total.formatted())
                } ?? String(format: L10n.t("正在改存为 %1$@… %2$@ / %3$@ 首"), name,
                            done.formatted(), total.formatted()))
                bar(ProgressView(value: Double(done), total: Double(total)))
            case let .phase(.finished(total)):
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                    statusText(removed.map { String(format: L10n.t("已删除 %@ 副本"), $0) }
                               ?? (total > 0 ? String(format: L10n.t("已改存为 %1$@，共 %2$@ 首"), name, total.formatted())
                                             : String(format: L10n.t("已改存为 %@"), name)))
                }
            case .phase(.queued):
                statusText(removed == nil ? L10n.t("歌词引擎下次启动时改存") : L10n.t("歌词引擎下次启动时删除"))
            }
        }
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// 进度条跟副标题同一列,宽度封顶:行很宽时一条拉满的细线看着像分隔线。
    private func bar(_ view: ProgressView<EmptyView, EmptyView>) -> some View {
        view
            .progressViewStyle(.linear)
            .controlSize(.small)
            .frame(maxWidth: 260)
    }
}

private struct LyricsSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared
    // local 在这个页面里只当"写目标"用(切换开关时顺手同步给它),这个 View 的 body
    // 从来不读它的 @Published 数据渲染任何东西——声明成 @ObservedObject 会让这个页面
    // 在本地播放每次轮询(~2秒一次)更新歌曲信息时跟着白白重渲染一次。用普通引用
    // (class 本身是引用类型,let 一样能改它的属性),不订阅。
    private let local = LocalPlaybackSource.shared
    // 这一个反过来要订阅:下面「时间轴偏移」那行得实时显示当前值。它只在用户真的
    // 改这个值时才发通知,不像 local 那样每轮播放轮询都推,所以订阅它不会带来上面那段
    // 注释里说的白白重渲染。
    @ObservedObject private var offsets = LyricsOffsetStore.shared
    /// 「顺序优先」列表正在进行的把手拖拽(nil = 没在拖)。纯视图态,不进 store;松手一次 move + save。
    @State private var sourceDrag: SourceDragState?
    /// 各可见行在卡片坐标空间里的静止 frame(PrioritySourceFramesKey 收集)。只在拖拽**开始**那一刻读一次做快照。
    @State private var priorityRowFrames: [LyricsPriorityEntry: CGRect] = [:]
    /// 顺序列表里自定义歌词来源那几行读它:哪几个该有一行、名字、开着却没参加匹配时的原因。
    @ObservedObject private var lyricPluginStore = LyricPluginStore.shared

    @ObservedObject private var features = FeatureSettingsStore.shared
    /// Apple Music 源要用户先连一次账号才有输出(见 AppleMusicConnection 的头注),
    /// 「歌词来源」卡底下那一行连接状态读的就是它。
    @ObservedObject private var appleMusic = AppleMusicConnection.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 这一页的四个分段,一段回答一个问题:歌词从哪来(来源)、读成什么语言(语言:译文、繁简、读音)、
    /// 什么时候出现和怎么断(时间与断句)、存了些什么(歌词库)。
    ///
    /// rawValue 是存进 `settings:lyricsSection` 和深链分段名的值,显示名改了也别动它们。
    /// 别叫「显示」——侧边栏另有一个「歌词显示」分类(管各展示面的开关和样式)。见 14 章决策 139。
    private enum Section: String, CaseIterable, Identifiable {
        case fetch, translation, display, manage
        var id: Self { self }
        var title: String {
            switch self {
            case .fetch: return L10n.t("来源")
            case .translation: return L10n.t("语言")
            case .display: return L10n.t("时间与断句")
            case .manage: return L10n.t("歌词库")
            }
        }
    }

    // 记住上次看的是哪一段 —— 每次重开设置都跳回第一段的话,连着调同一段的两项就要多点
    // 一次。存 rawValue 而不是枚举:@AppStorage 只吃基础类型。
    /// 「手动选定歌词后锁定」开关翻面后追溯处理了多少首 —— 这个开关是整页唯一一个
    /// **会去改歌词缓存**的开关(其余全是纯显示偏好),不给回执的话它看起来跟没生效一样。
    @State private var manualPickLockNotice: String?
    /// 回执的世代号,只为了让旧的自动收回计时器别抹掉新回执(见 showManualPickLockNotice)。
    @State private var manualPickLockNoticeToken = 0
    /// 扫描/落盘/重启引擎期间为真 —— 这一段是秒级的(要读整份缓存再写回),
    /// 没有进行中状态的话开关翻完到回执出现之间就是一段"点了没反应"的空窗。
    @State private var manualPickLockBusy = false
    /// 关掉开关时,可以一并解开的歌数(确认框要显示它)。
    @State private var pendingManualUnlockCount = 0
    @State private var showManualPickUnlockConfirm = false
    /// 鼠标悬在哪个来源上(只为悬停底色,不影响任何配置)。
    @State private var hoveredSource: String?
    /// 鼠标悬在哪个来源**整行**上,跟 hoveredSource 是两件独立的事 —— hoveredSource 只覆盖
    /// sourceCheckbox 自己紧贴内容的那一小块(圆点+文字),跟测试小图标(sourceTestAccessory)
    /// 之间隔着一段 Spacer 空白,指针走在那段空白里时两个悬停信号同时是 false。这个状态覆盖
    /// 复选框+空白+测试图标整行,专门只用来决定"这一行的测试图标要不要露出来";复选框的
    /// 高底色/`.help` 提示仍由 hoveredSource 驱动,两者不合并。
    @State private var hoveredRow: LyricsSource?
    // 引擎发布的「哪几家的客户端缓存被系统挡住了」(`fullDiskAccess.state`,后台读)。 只认它的结论,别在 App 里
    // 自己探一遍 —— 授权在每个进程里各自生效,理由见 LocalCacheAccess 头注。
    @ObservedObject private var fullDiskAccess = FullDiskAccessPermission.shared
    /// 哪一格的「客户端缓存读不到」说明正开着(`LocalCacheAccessHelp`)。同时最多一个。
    @State private var localCacheHelpSource: LyricsSource?

    // MARK: - 歌词来源可用性测试

    /// 每个来源的测试状态,只在这次设置窗口的会话里有效——不持久化,重开设置就回到
    /// 「还没测过」,这本来就是一次性诊断动作,不是需要记住的偏好。
    private enum LyricSourceTestState: Equatable {
        case testing
        case result(status: LyricSourceTestService.Status, detail: String)
    }
    @State private var sourceTestStates: [LyricsSource: LyricSourceTestState] = [:]
    /// 「全部测试」和任意一个单独的「测试」按钮共用同一个引擎子进程槽位
    /// (LyricSourceTestService 是单例,新一轮会 `cancelRunning()` 杀掉上一轮)。
    ///
    /// 标题行的「测试」(全部)**不能**被单个来源的测试锁住 —— 不管有没有单个测试在跑,
    /// 右上角那颗按钮永远可以点、永远会正常触发"测全部",所以 `testAllSources()` **不**守卫
    /// `isTestingLyricSources`,随时可以取代正在跑的任何一轮。只有单个来源的测试按钮之间互相
    /// 排队(靠 isTestingLyricSources 置灰),避免连点几个不同来源时几轮互相杀来杀去、满屏"失败"。
    ///
    /// `lyricSourceTestGeneration` 是为了正确处理"取代"这件事:testAllSources 取代一个
    /// 正在跑的单个测试时,被取代那一轮的引擎子进程会被杀掉、它的 `await` 会抛错,
    /// 它自己的收尾逻辑(把 isTestingLyricSources 置回 false)如果无条件执行,会踩在
    /// **新**这一轮刚设成 true 的状态上——每次发起测试先把这个代数加一,只有自己仍是
    /// "当前最新一轮"时,收尾才会真的改 isTestingLyricSources/写入"失败"结果;被取代的
    /// 那一轮的收尾发现代数已经变了,直接放弃,不覆盖新一轮的状态。
    @State private var isTestingLyricSources = false
    @State private var lyricSourceTestGeneration = 0

    // MARK: - 时间轴偏移那一行的「作用于哪个播放器」

    /// 「时间轴偏移」卡里这次在「为其他播放器单独设置」菜单里刚加的播放器。只是界面状态:加进来时不落盘,
    /// 调过一次(`LyricsOffsetStore.setPlayerOffset`)才真的存下来。
    @State private var addedOffsetPlayers: [String] = []
    /// 标「正在播放」用。**必须拿播放态兜一道**:LocalPlaybackSource 从不清 lastSnapshot,
    /// 停播之后 lastResolvedBundleID 是"陈旧但非 nil"的,直接用会一直指着最后那个播放器说
    /// 它正在放。存的是那一行的 id(`LyricsOffsetStore.playerSettingKey`):Safari 在放时是 Safari,不是它的媒体进程。
    @State private var nowPlayingBundleID: String?

    private func refreshNowPlayingPlayer() {
        let coordinator = PlaybackCoordinator.shared
        nowPlayingBundleID = coordinator.isPlayingSmoothed
            ? coordinator.resolvedPlayerBundleID.map(offsets.playerSettingKey(for:)) : nil
    }

    /// 能单独设偏移的播放器,四组并集(顺序即展示顺序):
    ///  1. 内置播放器,按 `PlaybackPlayer.displayOrder`(按语言排,跟"选择播放器"图标
    ///     网格同一套顺序)—— **不含「自动识别」**:它的 bundleIdentifier 是空串,存进去会被
    ///     `setPlayerOffset` 静默丢掉;"自动"这层语义本来就由「全部播放器」承担。
    ///  2. 用户信任的未知播放器(浏览器就在这一组 —— 这个功能的动机)。
    ///  3. **已经配过偏移的** —— 哪怕它已经不在信任名单里(取消信任了、App 卸了)也必须列出来,
    ///     否则那个单独设置会变成看不见、改不动的隐形值(见 LyricsOffsetStore.playerOffsets 注释)。
    ///  4. 此刻正在放的那个 —— 可能是还没加进信任名单的 App,用户往往正是为它才来调这个。
    /// 并集 / 去重 / 排序的规则在 LyrimuseCore.LyricsOffsetScope 里(纯函数,selftest 覆盖);displayOrder 在
    /// App target 里,所以从这里传进去。
    private var offsetPlayerCandidates: [String] {
        LyricsOffsetScope.options(
            builtInOrder: PlaybackPlayer.displayOrder,
            trusted: features.trustedPlayers,
            configured: Set(offsets.playerOffsets.keys),
            nowPlaying: nowPlayingBundleID
        )
    }

    /// 卡里逐行列出来的播放器:单独配过的、此刻正在放的、刚在菜单里加的。配过的一个不漏,
    /// 看得见才改得动。刚加的那个不在候选里时(候选跟着 2 秒一次的轮询变)照样留着,不然调到一半那一行没了。
    private var offsetPlayerRows: [String] {
        let configured = Set(offsets.playerOffsets.keys)
        let shown = offsetPlayerCandidates.filter {
            configured.contains($0) || $0 == nowPlayingBundleID || addedOffsetPlayers.contains($0)
        }
        return shown + addedOffsetPlayers.filter { !shown.contains($0) }
    }

    /// bundle id → 人看得懂的名字。内置的用枚举自带的显示名,信任项用当初存下来的那份(空串时
    /// 现查一次 NSWorkspace),都查不到就退回 bundle id 本身 —— 退回也比显示空白好。
    private func playerDisplayName(_ bundleID: String) -> String {
        if let builtin = PlaybackPlayer.allCases.first(where: { $0 != .auto && $0.bundleIdentifier == bundleID }) {
            return builtin.displayName
        }
        if let trusted = features.trustedPlayers[bundleID], !trusted.isEmpty { return trusted }
        return FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID
    }

    /// 某一档自己存的值,空串是「全部播放器」。两档各读各的存储:别把一档的数带到另一档去改,
    /// 那等于往两层各写一份、相加成双倍校正。
    private func storedOffsetMs(_ scope: String) -> Int {
        scope.isEmpty ? offsets.globalOffsetMs : offsets.playerOffset(forBundleID: scope)
    }

    /// 这个播放器没有单独配过:生效的是「全部播放器」那档(二选一,见 LyricsOffsetStore.baseOffsetMs)。
    private func offsetFollowsGlobal(_ scope: String) -> Bool {
        !scope.isEmpty && !offsets.hasPlayerOffset(forBundleID: scope)
    }

    private func setOffset(_ ms: Int, scope: String) {
        if scope.isEmpty {
            PlaybackCoordinator.shared.setGlobalLyricsOffset(ms)
        } else {
            PlaybackCoordinator.shared.setPlayerLyricsOffset(ms, forBundleID: scope)
        }
    }

    /// × 走这里:删掉这个播放器单独那档,改回跟随「全部播放器」。步进器调到 0 是单独设成 0,不算撤掉。
    private func clearPlayerOffset(_ bundleID: String) {
        PlaybackCoordinator.shared.clearPlayerLyricsOffset(forBundleID: bundleID)
    }

    @AppStorage("settings:lyricsSection") private var sectionRaw = Section.fetch.rawValue
    private var section: Section { Section(rawValue: sectionRaw) ?? .fetch }

    var body: some View {
        // 这一页没有预览条,也就不需要固定头部;分段选择器跟「歌词显示」页一样留在滚动区
        // (理由见那一页 header 上的注释)。
        SettingsPage(
            title: L10n.t("歌词")
        ) {
            sectionPicker
            // 切段用纯淡入淡出,不用卡片那套 .settingsCard(带从顶边缩放):那个是"这一行
            // 下面长出一张卡"的语义,整页换内容时会像整块东西塌下去。时长也短一截 ——
            // 分段切换在用户心里等同于换标签页,该是即时的。
            currentSection
                .id(section)
                .transition(.opacity)
        }
        .id(L10n.current)
        // Apple Music 连上 / 断开:上一轮的测试结果作废。未连接时「全部测试」照样测它(结果只是被藏起来),
        // 不清的话连上账号后那颗过期的失败图标又冒出来。
        .onChange(of: appleMusic.isConnected) { _, _ in sourceTestStates[.applemusic] = nil }
    }

    private var sectionPicker: some View {
        // 不铺满整列:居中的固定宽度跟上面居中的标题/说明是同一根轴,铺满会让它看起来像
        // 一条工具栏,而不是页头的一部分。
        SettingsPageTabPicker(
            selection: Binding(
                get: { section },
                set: { next in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        sectionRaw = next.rawValue
                    }
                }),
            options: Section.allCases,
            label: \.title
        )
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var currentSection: some View {
        switch section {
        case .fetch:
            // 三张卡:「歌词来源」先说怎么用(匹配算法)再列来源,顺序优先时来源本身排成有序列表;
            // 「选定之后」是歌词定下来以后后台还换不换的三项;最后一张「高级」放一般不用动的两项(14 章决策 293)。
            //
            // 间距跟 SettingsPage 的卡间距(14)一致:包一层只为挂同一片背景光。
            VStack(spacing: 14) {
                sourcesCard
                afterPickCard
                advancedCard
            }
            // 玻璃要背后有东西才看得出来,跟 Last.fm 各段同一份淡色光(12 章决策 63)。
            .background { LastfmGlassGlow() }
        case .translation:
            languageSection
        case .display:
            timingSection
        case .manage:
            managementCard
        }
    }

    // 每个来源前面那个彩色圆点用 iconTint 上色——这里的图标不是"行首的视觉锚点",它本身
    // 就是这个来源的身份色(跟"歌词管理"窗口里来源列的色点是同一套 source.color)。身份色只落在勾上:
    // 格子本身是中性的玻璃,别给格子铺来源色,12 种颜色铺满一张卡就花了。
    private var sourcesCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("歌词来源")) {
                HStack(spacing: 10) {
                    // 内置来源加装着的自定义歌词来源,跟格子里的勾一一对得上:被自动停用的勾是空的,不算开着(14 章决策 304)。
                    Text(String(format: L10n.t("已开启 %@ / %@"),
                                "\(LyricsSource.settingsDisplayOrder.filter { features.lyricsSources.contains($0) }.count + lyricPluginStore.enabledCount)",
                                "\(LyricsSource.settingsDisplayOrder.count + lyricPluginStore.installed.count)"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    testAllSourcesButton
                }
            }
            // 先说怎么用这些来源(匹配算法),再列来源。顺序优先时来源本身排成有序列表(可拖动、上下移),
            // 没开的收在下面,不再另起一份顺序列表把同一批来源画第二遍。
            matchingModeRow
            CardDivider()
            if features.lyricsSourceMode == .priority {
                let visible = orderedEnabledSources
                ForEach(Array(visible.enumerated()), id: \.element) { index, source in
                    if index > 0 { CardDivider() }
                    priorityRow(index: index, source: source, visible: visible)
                }
                let disabled = LyricsSource.settingsDisplayOrder.filter { !features.lyricsSources.contains($0) }
                let disabledPlugins = lyricPluginStore.offPlugins
                CardDivider()
                if disabled.isEmpty && disabledPlugins.isEmpty {
                    SettingsRawRow {
                        sourceGrid([], plugins: [])
                            .padding(.bottom, 4)
                    }
                } else {
                    SettingsRawRow {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("未启用的来源"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            sourceGrid(disabled, plugins: disabledPlugins)
                        }
                        .padding(.bottom, 4)
                    }
                }
            } else {
                SettingsRawRow {
                    sourceGrid(LyricsSource.settingsDisplayOrder, plugins: lyricPluginStore.installed)
                        .padding(.bottom, 4)
                }
            }
        }
        // 顺序列表拖拽排序的几何基础(见 priorityRow / priorityDragGesture):行中线与指针位移都在这个命名坐标
        // 空间里量;行数或匹配模式一变就丢掉进行中的拖拽,避免 offset 残留在一份已经不同的列表上。
        .coordinateSpace(name: Self.priorityListSpace)
        .onPreferenceChange(PrioritySourceFramesKey.self) { priorityRowFrames = $0 }
        .onChange(of: orderedEnabledSources.count) { _, _ in sourceDrag = nil }
        .onChange(of: features.lyricsSourceMode) { _, _ in sourceDrag = nil }
        .onAppear { appleMusic.refresh() }
        // 这个状态只在用户改授权时才变,5 秒一次绰绰有余;状态文件在后台读,读完 `fullDiskAccess.state` 才变。
        // 视图消失即取消,没有常驻计时器。
        .settingsPolling(every: 5, runsOnAppear: true) {
            fullDiskAccess.refresh()
        }
    }

    /// 来源格子:固定 4 列,不用 WrapLayout 按可用宽度贪心折行 —— 那样折行位置完全由译文长度
    /// 决定("网易云音乐"5 个字、英文界面下 "NetEase Cloud Music" 20 个字符,同一张卡在两种
    /// 语言下从两行变三行)。固定列数下行数只取决于「来源数 ÷ 4」,跟语言、译文长短无关。
    /// 单格文字太长先缩一点、再被 sourceCheckbox 内部的 .lineLimit(1) 截断。
    ///
    /// 内置来源后面是装着的自定义歌词来源(`LyricPluginSourceTile`,勾选就是它的开关),最后一格固定是加号
    /// (`LyricPluginsAddTile`),两种匹配算法下都在;顺序优先而来源全开时网格里只剩它这一格。见 14 章决策 268、304。
    private func sourceGrid(_ sources: [LyricsSource], plugins: [InstalledLyricPlugin]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
            alignment: .leading, spacing: 6
        ) {
            ForEach(sources) { source in
                sourceTile(source)
            }
            ForEach(plugins) { plugin in
                LyricPluginSourceTile(plugin: plugin)
            }
            LyricPluginsAddTile()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 一个来源:勾选 + 尾部的状态(客户端缓存、Apple Music 连接、测试)。网格和顺序列表共用。
    ///
    /// **别把尾部那几颗 `.overlay` 叠回 sourceCheckbox 上面**:两个 Button 叠在一起会抢同一次 mouseDown,
    /// 这层竞争发生在 AppKit 的 hit-test 阶段,SwiftUI 手势优先级(`.highPriorityGesture`)管不到。两个控件在布局上
    /// 不重叠、做平级兄弟节点(HStack + Spacer):sourceCheckbox 不自己占满整格,这里的 HStack 补上占满的职责。
    private func sourceTile(_ source: LyricsSource) -> some View {
        sourceTileContent(source)
            .padding(.leading, 2)
            .padding(.trailing, 5)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background { sourceTileBackground(source) }
    }

    private func sourceTileContent(_ source: LyricsSource) -> some View {
        HStack(spacing: 0) {
            sourceCheckbox(source)
            Spacer(minLength: 0)
            // 名字右边自带 2pt 内边距、小图标在自己那 16pt 里居中,两者之间不再另加间距:窗口最窄时「Apple Music」要这点宽度才不截断。
            HStack(spacing: 4) {
                localCacheAccessory(source)
                appleMusicConnectionAccessory(source)
                // Apple Music 没连账号时没有测试入口,位置也不留。
                if source != .applemusic || appleMusic.isConnected { sourceTestAccessory(source) }
            }
        }
        // 在整行(复选框+空白+图标)上补一层独立的悬停追踪,专门喂给 hoveredRow:sourceCheckbox 自己的悬停范围
        // 紧贴内容,跟测试小图标之间隔着 Spacer 撑出来的一段空白,指针走在那段空白里时两边的悬停信号都不成立。
        // 这一层只决定测试图标要不要露出来,跟驱动高亮底色 / 悬停说明的 hoveredSource 是两件事,不合并。
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredRow = hovering ? source : (hoveredRow == source ? nil : hoveredRow)
        }
    }

    /// 那一格右侧的「客户端缓存读不到」提示。
    ///
    /// 酷狗 / QQ 音乐 / 网易云的歌词缓存住在各自的 `~/Library/Containers/…/Data` 里,读它要
    /// 「完全磁盘访问」。没授权时这三条本地快速路径整条哑掉,而它们全程 fail-soft —— 界面上
    /// 不说一句的话,表现与"这个源本来就慢"完全一样。点这个图标弹出说明(`LocalCacheAccessHelp`)。
    ///
    /// 命中区(18×18 的 `contentShape`)比图标(12pt)大一圈,而且说明走 popover 不走 tooltip:
    /// 原先两者都只有图标那么大,指针要压准才出得来提示 —— 这颗锁是唯一能解释"这个源为什么没在用
    /// 本地缓存"的地方,它不该难点。
    ///
    /// **只在引擎报了被拒时出现**:能读是常态,常态不该占版面(同旁边那个测试图标
    /// "没测过就悬停才出现"的取向)。而且状态只认引擎的 —— App 自己探一遍得到的是
    /// 另一个进程的授权结果,摆给用户就是个与事实无关的结论,理由见 `LocalCacheAccess` 头注。
    ///
    /// 别按来源名硬编码"哪三家需要授权":需不需要由**缓存路径在不在 `~/Library/Containers/`
    /// 下**决定(汽水在 `Application Support/`、Apple Music 在 `Caches/`,都不需要),那个判断
    /// 在引擎侧,这里只负责显示它报上来的名单。
    @ViewBuilder
    private func localCacheAccessory(_ source: LyricsSource) -> some View {
        if LocalCacheAccess.isDenied(source.rawValue, state: fullDiskAccess.state) {
            Button {
                localCacheHelpSource = source
            } label: {
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.glassIcon())
            .iconButtonName(String(format: L10n.t("无法读取 %@ 的歌词缓存，点按查看处理方法"), source.displayName))
            .popover(
                isPresented: Binding(
                    get: { localCacheHelpSource == source },
                    set: { if !$0, localCacheHelpSource == source { localCacheHelpSource = nil } }
                ),
                arrowEdge: .bottom
            ) {
                LocalCacheAccessHelp(source: source) {
                    // 只有引擎真的重新发布了状态(这个源不在名单里了)才会走到这里,
                    // 所以这一下关闭是"事情办成了",不是"指令发出去了"。界面不自己改
                    // fullDiskAccess.state —— 那等于替另一个进程宣布结果。
                    localCacheHelpSource = nil
                }
            }
        }
    }

    /// Apple Music 那一格右侧的连接入口。
    ///
    /// 挂在格子上,不在卡片底部单独占一行:连接状态是**这一个源自己的属性**,跟它同格才
    /// 说得通;单独一行会让这张卡凭空多出一条只服务于十一分之一内容的横栏,视觉上还像是
    /// 整卡的设置项。
    ///
    /// 显隐规则跟旁边那个测试图标(sourceTestAccessory)刻意不同:那个"没测过"时要悬停才
    /// 出现,因为不测也不影响用;而**没连接**是这一路"勾了也没有输出"的唯一原因,必须常显
    /// —— 所以未连接 / 快到期时常亮橙色,只有一切正常时才退回悬停可见。
    @ViewBuilder
    private func appleMusicConnectionAccessory(_ source: LyricsSource) -> some View {
        if source == .applemusic {
            let needsAttention = !appleMusic.isConnected || appleMusic.needsRenewal
            let isVisible = needsAttention || hoveredRow == source || showAppleMusicConnection
            // 藏着时不占位置:整格的悬停由外层那一行接(`hoveredRow`),指针一进来它就出现。
            if isVisible {
                Button { showAppleMusicConnection = true } label: {
                    Image(systemName: needsAttention ? "exclamationmark.circle.fill" : "person.crop.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(needsAttention ? Color.orange : Color.secondary)
                }
                .buttonStyle(.glassIcon())
                .iconButtonName(L10n.t("Apple Music 账号连接"))
                .frame(width: 16, height: 16)
                .popover(isPresented: $showAppleMusicConnection, arrowEdge: .bottom) {
                    appleMusicConnectionPopover
                }
            }
        }
    }

    /// 连接管理弹窗:状态一句话 + 一到两个动作。
    ///
    /// 三种形态:未连接(说明它能带来什么 + 「连接账号」)、已连接(区域 + 到期日 + 「断开」)、
    /// 快到期 / 已过期 / 被 Apple 拒过(橙色提醒 + 「重新连接」)。到期日优先用登录时 cookie 自带的过期时刻,
    /// 没有才按 Apple 的 6 个月硬上限推算(令牌不是 JWT,读不出 exp)。
    private var appleMusicConnectionPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(appleMusic.isConnected ? (appleMusic.needsRenewal ? Color.orange : Color.green) : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(verbatim: "Apple Music")
                    .font(.system(size: 12, weight: .semibold))
            }
            // `.frame(width:)` 钉死宽度 + `.fixedSize(horizontal: false, vertical: true)`
            // 才会真的按这个宽度换行,单用 maxWidth 会被按理想单行宽度撑开——同 sourceTestAccessory
            // 那个 tooltip 踩过的坑。
            Text(appleMusicConnectionSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(appleMusic.isConnected && appleMusic.needsRenewal ? Color.orange : Color.secondary)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .frame(width: 240, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if appleMusic.isConnected {
                    if appleMusic.needsRenewal {
                        Button(L10n.t("重新连接")) {
                            showAppleMusicConnection = false
                            appleMusic.connect()
                        }
                        .disabled(appleMusic.isConnecting)
                    }
                    Button(L10n.t("断开")) { appleMusic.disconnect() }
                } else {
                    Button(appleMusic.isConnecting ? L10n.t("登录中…") : L10n.t("连接账号")) {
                        // 先收起弹窗再开登录窗:登录窗是独立 NSWindow,会盖在设置窗前面,
                        // 留着这个 popover 只会在它背后半悬着。
                        showAppleMusicConnection = false
                        appleMusic.connect()
                    }
                    .disabled(appleMusic.isConnecting)
                }
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(12)
    }

    @State private var showAppleMusicConnection = false

    private var appleMusicConnectionSubtitle: String {
        guard case let .connected(_, storefront) = appleMusic.state, let expiresAt = appleMusic.expiresAt else {
            return L10n.t("连接后可获取 Apple Music 官方歌词，需要 Apple Music 订阅")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        // 按界面语言排日期(同 SettingsDateText),不跟系统语言。
        formatter.locale = L10n.locale
        let date = formatter.string(from: expiresAt)
        if appleMusic.isRejected {
            return L10n.t("Apple Music 登录已失效（已过期或被撤销），请重新连接")
        }
        if expiresAt.timeIntervalSinceNow <= 0 {
            return L10n.t("登录已过期，请重新连接")
        }
        // storefront 可能还是空的(登录时没等到 itua cookie),引擎首次取词时会问
        // Apple 补上。这里显示成「—」而不是猜一个区,免得用户看到一个错的区域码。
        let region = storefront.isEmpty ? "—" : storefront.uppercased()
        if appleMusic.needsRenewal {
            return String(format: L10n.t("%@ · 登录将在 %@ 过期，建议重新连接"), region, date)
        }
        return String(format: L10n.t("已连接 · %@ · 登录有效期至 %@"), region, date)
    }

    /// 「匹配算法」这一行的副标题:只说**当前选中**那一档是怎么取的,换档就换一句。
    ///
    /// 不用「?」气泡把两档合写在一起:常显的一句比藏在悬停里的两句更容易被读到,而且每句都
    /// 可以省掉那个"这是在说哪一档"的前缀 —— 右边 radio 已经标明了。
    private var matchingModeSubtitle: String {
        switch features.lyricsSourceMode {
        // 「推荐」写在智能那一档的说明开头:分段控件每一格只放档名,别往格子上叠星标之类的装饰。
        case .smart: return L10n.t("推荐。为每个歌词源评分，选用最高分的结果")
        case .priority: return L10n.t("按下方顺序采用第一个合适的结果，不比较是否有逐字歌词")
        }
    }

    /// 「匹配算法」:二选一用玻璃分段(同 Last.fm「Scrobble 规则」卡的匹配模式),副标题随选中项变
    /// (matchingModeSubtitle),不另给「?」气泡。在「歌词来源」卡里排在来源前面。
    private var matchingModeRow: some View {
        SettingsRow(
            icon: "slider.horizontal.3",
            title: L10n.t("匹配算法"),
            subtitle: matchingModeSubtitle
        ) {
            SettingsGlassTabPicker(
                selection: Binding(
                    get: { features.lyricsSourceMode },
                    set: { features.lyricsSourceMode = $0; Task { await features.save() } }
                ),
                options: LyricsSourceMode.allCases,
                label: \.displayName,
                compact: true
            )
        }
    }

    /// 「优先用歌曲文件自带的歌词」:放本机文件时先用同名 .lrc 和文件里内嵌的歌词,两种匹配算法通用。按「这首是不是本机文件」
    /// 判,不分播放器。闸门在引擎 features.go PreferLocalFileLyrics,见 09 章决策 346。不建议用户打开,只放在页尾「高级」卡里,
    /// 别挪回「歌词来源」卡。
    private var preferLocalFileRow: some View {
        SettingsRow(
            icon: "doc.text",
            title: L10n.t("优先用歌曲文件自带的歌词"),
            subtitle: L10n.t("播放本机文件时，先用同名 .lrc 或文件里内嵌的歌词")
        ) {
            SettingsSwitch(isOn: Binding(
                get: { features.effectivePreferLocalFileLyrics },
                set: { features.preferLocalFileLyrics = $0; Task { await features.save() } }
            ))
        }
    }

    /// 「选定之后」:歌词定下来以后,后台还换不换。三项的说明都常显一句,不用「?」悬停。
    private var afterPickCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("选定之后"), subtitle: L10n.t("歌词确定后，后台是否还会更换"))
            // 只管"换掉已经选定的那份":首次填充、封面 / 译文回填、用户自己点「重新自动匹配」都不受它影响。
            // 闸门在引擎的 needsLyricsRescore / needsLyricsRetry(features.go LyricsAutoUpgrade),副标题照那两处的行为写。
            SettingsRow(
                icon: "arrow.triangle.2.circlepath",
                title: L10n.t("算法更新后重新选择"),
                subtitle: L10n.t("在后台重新评估，可能换用更合适的版本")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { features.lyricsAutoUpgrade },
                    set: { features.lyricsAutoUpgrade = $0; Task { await features.save() } }
                ))
            }
            CardDivider()
            // 歌曲实体的歌词同步(features.json 的 song_entity_share_lyrics,18 章决策 56)。关掉时引擎按留底把
            // 同步过的条目恢复、后来又改过的留着。
            SettingsRow(
                icon: "rectangle.on.rectangle",
                title: L10n.t("同曲条目共用歌词"),
                subtitle: L10n.t("同一录音在不同播放器和专辑版本下共用一份，手动修改一并同步")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { features.songEntityShareLyrics },
                    set: { features.songEntityShareLyrics = $0; Task { await features.save() } }
                ))
            }
            CardDivider()
            // 「采纳候选要不要顺带锁定这首歌」—— 见 LyricsQuickSearchWindow「采纳候选」调用点的 markManual 参数注释。
            // 纯本地 UI 偏好,存进 AppSettings 而不是 FeatureSettingsStore。这是整个设置页唯一一个**会去改歌词缓存**
            // 的开关:翻面时要追溯处理存量(下面 Toggle 的 setter)。追溯逻辑留在这里而不是 AppSettings 的 didSet ——
            // 它要弹确认框、要给回执;didSet 还会被配置导入那条路径顺带触发,那时整份歌词缓存本来就跟着一起换。
            SettingsRow(
                icon: "lock.circle",
                title: L10n.t("锁定手选歌词"),
                subtitle: L10n.t("手动选定的歌词不会被自动匹配替换")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { settings.manualPickLocksLyrics },
                    set: { on in
                        // 开关**先**落地(以后新采纳的立刻按新规矩走),再去追溯处理存量 ——
                        // 反过来的话,用户在下面那个确认框上犹豫的这几秒里,新采纳的歌会
                        // 按旧规矩落盘。
                        settings.manualPickLocksLyrics = on
                        runManualPickLockSweep(locking: on)
                    }
                ))
                // 追溯处理(读缓存 + 引擎批量写,秒级)期间不让再拨:连点会并发跑两轮,关掉那一轮可能在
                // 上锁之前就算完目标集,最后开关是关的、歌却被锁了。
                .disabled(manualPickLockBusy)
            }
            // 回执常驻一小会儿。 位置在卡片最末、开关行的正下方 —— 别挪到别处:这条话
            // 说的就是刚才那一下开关的后果,离开关越远越像一条无主的系统提示。
            if manualPickLockBusy || manualPickLockNotice != nil {
                CardDivider()
                SettingsNote {
                    HStack(spacing: 6) {
                        if manualPickLockBusy {
                            ProgressView().controlSize(.small)
                        }
                        Text(manualPickLockNotice ?? L10n.t("正在检查已手动选定的歌曲…"))
                    }
                }
            }
        }
        // 这一条出现/消失会把卡片撑高再收回,不加动画就是一次生硬的跳变(而且它自己
        // 8 秒后还会自动收回去,跳两次)。
        .animation(.easeInOut(duration: 0.18), value: manualPickLockBusy)
        .animation(.easeInOut(duration: 0.18), value: manualPickLockNotice)
        .alert(L10n.t("要同时解锁之前锁定的歌曲吗？"), isPresented: $showManualPickUnlockConfirm) {
            // 「保持锁定」也要给回执 —— 用户刚被问了一个问题,选完却什么都没变化的话,
            // 分不清"我的选择生效了"还是"这个按钮没反应"。
            Button(L10n.t("保持锁定"), role: .cancel) {
                showManualPickLockNotice(String(
                    format: L10n.plural("%@ 首保持锁定；此后手动选定的歌曲不再自动锁定", count: pendingManualUnlockCount),
                    "\(pendingManualUnlockCount)"))
            }
            Button(L10n.t("一并解锁")) {
                Task {
                    manualPickLockBusy = true
                    let result = await EnrichCacheStore.shared.applyManualPickLock(false)
                    manualPickLockBusy = false
                    guard result.ok else {
                        showManualPickLockNotice(EnrichCacheStore.shared.lastError ?? L10n.t("同步失败"))
                        return
                    }
                    showManualPickLockNotice(String(format: L10n.plural("已解锁 %@ 首", count: result.changed), "\(result.changed)"))
                }
            }
        } message: {
            Text(String(
                format: L10n.plural("有 %@ 首歌曲因此开关而锁定。解锁后将恢复自动搜索和评分更新；手动编辑过歌词的歌曲不受影响，将保持锁定", count: pendingManualUnlockCount),
                "\(pendingManualUnlockCount)"))
        }
    }

    /// 「高级」卡:一般不用动的两项,跟同页其它卡一样卡头 + 行间 `CardDivider`,别在卡里套带组名的 `SettingsRowGroup`(14 章决策 293)。
    /// 「预解析待播曲目」是无感优化。"解析"而非"预取 / 预载":这个开关从不碰音频。
    /// 标题只说"待播"、不说从哪来:读得到播放器队列时是队列里的下几首,读不到退回同一张专辑里的其它曲目
    /// (见 lyrimuse-engine/upcoming.go),走哪条取决于播放器和此刻在播什么,摆进标题会让人以为能选。
    private var advancedCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("高级"))
            SettingsRow(
                icon: "square.stack",
                title: L10n.t("预解析待播曲目"),
                subtitle: L10n.t("提前获取待播歌曲的歌词")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { features.albumPrefetch },
                    set: { features.albumPrefetch = $0; Task { await features.save() } }
                ))
            }
            CardDivider()
            preferLocalFileRow
        }
    }

    /// 翻「手动选定歌词后锁定」这个开关之后的追溯扫描 + 回执。
    ///
    /// **每一条路径都必须说话**,包括"一首都没动"。0 命中时直接 `return` 的话,留痕数本来
    /// 就是 0 的用户(历史上采纳过的歌没有记号)打开开关会什么都不发生、也没有任何解释,
    /// 看起来跟功能坏了一模一样。
    ///
    /// 而且"没动"要分得清是哪一种:从没手动选过 / 选过但内容已被自动换掉 / 已经都锁着了,
    /// 三种的下一步动作完全不同(见 ManualPickLock.PickState)。
    private func runManualPickLockSweep(locking: Bool) {
        manualPickLockNotice = nil
        manualPickLockBusy = true
        Task {
            // 必须先 reload:设置页从没打开过「歌词管理」时 store.raw 是空的,直接算目标集
            // 会得到 0 条然后报"没有可锁定的歌"—— 一句**错误**的解释比不解释更糟。
            let store = EnrichCacheStore.shared
            await store.reload(onlyIfChanged: true)
            let stats = store.manualPickLockStats(locking: locking)

            guard locking else {
                // 关掉:有东西可解锁才问,问完由 alert 那两个按钮各自给回执。几首以引擎数的为准:这边比主歌词靠正文小文件,
                // 小文件读不回的那几首会被当成「已被换掉」漏数,数成 0 就不问了,那几首一直锁着。问不到引擎才用这边数的。
                let count = await store.manualPickLockCount(false) ?? stats.targets
                manualPickLockBusy = false
                guard count > 0 else {
                    showManualPickLockNotice(L10n.t("此后手动选定的歌曲不再自动锁定"))
                    return
                }
                pendingManualUnlockCount = count
                showManualPickUnlockConfirm = true
                return
            }

            // 打开 = "我手动选过的都该是锁着的",直接做,不问。
            let result = await store.applyManualPickLock(true)
            manualPickLockBusy = false
            let changed = result.changed
            if !result.ok {
                // 写失败时 changed 也是 0:不拦的话会落到最后一支,说成「已经都是锁定状态」。
                showManualPickLockNotice(store.lastError ?? L10n.t("同步失败"))
            } else if changed > 0 {
                showManualPickLockNotice(String(
                    format: L10n.plural("已锁定之前手动选定的 %@ 首歌曲；此后选定的歌曲将直接锁定", count: changed),
                    "\(changed)"))
            } else if stats.picked == 0 {
                // 绝大多数人(以及这个功能刚上线时的所有人)会落在这一支。必须说清楚"不是
                // 坏了,是还没有可追溯的对象",并且告诉他从现在起会怎样。
                showManualPickLockNotice(L10n.t("尚未手动选定过歌词；此后选定的歌词将直接锁定"))
            } else if stats.stillOriginal == 0 {
                showManualPickLockNotice(String(
                    format: L10n.plural("之前手动选定的 %@ 首歌曲，歌词已被自动更新，不再是当初选定的版本，因此未锁定", count: stats.picked),
                    "\(stats.picked)"))
            } else {
                showManualPickLockNotice(String(
                    format: L10n.plural("之前手动选定的 %@ 首均已锁定", count: stats.stillOriginal), "\(stats.stillOriginal)"))
            }
        }
    }

    /// 显示一条一次性回执,几秒后自己收回去。
    ///
    /// 用 token 判定而不是直接 `manualPickLockNotice = nil`:连着翻两次开关时,第一条的
    /// 计时器会在第二条正显示着的时候到期,把**新**的那条抹掉。
    private func showManualPickLockNotice(_ text: String) {
        manualPickLockNoticeToken += 1
        let token = manualPickLockNoticeToken
        manualPickLockNotice = text
        Task {
            try? await Task.sleep(for: .seconds(8))
            guard manualPickLockNoticeToken == token else { return }
            manualPickLockNotice = nil
        }
    }

    /// 一个来源 = 一个控件:选中圈填品牌色、里面一个白勾,没选中就是一圈空心灰环 + 文字
    /// 转次要色。勾负责"选没选中"、颜色负责"这是哪个来源",一个控件说两件不重复的事。
    ///
    /// 别拆回"系统复选框 + 品牌色圆点并排":那是同一个状态画了两遍,而且五个亮蓝方块横成
    /// 一排会把它们各自的品牌色全压住,一眼看过去只剩一串蓝。
    ///
    /// 也别加胶囊底色:这一页其余控件全是系统原生件、全是白底卡片 + 行,一排彩色药丸是
    /// 外来物。悬停时才给一层极淡的底,只为了说明"这里能点"。
    private func sourceCheckbox(_ source: LyricsSource) -> some View {
        sourceCheckbox(
            id: source.rawValue, name: source.displayName, note: source.about, color: source.color,
            on: features.lyricsSources.contains(source),
            toggle: { setSource(source, enabled: $0) })
    }

    private func sourceCheckbox(
        id: String, name: String, note: String, color: Color, on: Bool, toggle: @escaping (Bool) -> Void
    ) -> some View {
        Button {
            toggle(!on)
        } label: {
            LyricSourceCheckLabel(name: name, color: color, on: on)
        }
        .buttonStyle(.plain)
        // 悬停说一句它是什么,用自绘的气泡:系统 tooltip 只在 lyrimuse 是前台 App 时才弹(见 `HoverNote`)。别再挂 `.help`,
        // 两种都弹时会出两个。
        .hoverNote(note)
        .onHover { hoveredSource = $0 ? id : (hoveredSource == id ? nil : hoveredSource) }
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint(note)
    }

    /// 来源那一格的底:开着是一块玻璃,关着只剩一圈细线(字和勾已经变灰);指针压在格子上时再叠一层淡底。
    @ViewBuilder
    private func sourceTileBackground(_ source: LyricsSource) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let hovered = hoveredRow == source
        ZStack {
            if features.lyricsSources.contains(source) {
                Color.clear.settingsCardBackground(cornerRadius: 10)
            } else {
                shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
            shape.fill(Color.primary.opacity(hovered ? 0.05 : 0))
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    private func setSource(_ source: LyricsSource, enabled: Bool) {
        // 关掉最后一个来源是不允许的(下面那句 count > 1 的守卫),这时集合没有任何变化 ——
        // 只在真的变了才 save():无条件保存会让一次被拒绝的点击照样写一遍 features.json 并
        // kickstart 一次引擎,后台服务被杀掉重启、期间歌词整片空掉(launchd 对连续
        // kickstart 还有约 10s 的节流),而配置压根没变。
        let before = features.lyricsSources
        if enabled {
            features.lyricsSources.insert(source)
        } else if features.lyricsSources.count > 1 {
            features.lyricsSources.remove(source)
        } else {
            // 至少要留一个来源:拒绝时响一声(系统对「不允许的操作」的标准反馈),不然看上去像这个勾点不动、坏了。
            NSSound.beep()
        }
        guard features.lyricsSources != before else { return }
        Task { await features.save() }
    }

    /// 卡片标题行右侧的「测试」按钮,只测**已启用**的源(跟引擎侧不传 -source 时默认
    /// 测全部已启用源的口径一致)。
    ///
    /// **故意不 `.disabled(isTestingLyricSources)`** —— 任何时候都能点、都会触发全部检测,
    /// 取代机制见 `isTestingLyricSources`/`lyricSourceTestGeneration` 声明处注释。`Text`/图标
    /// 仍然按 `isTestingLyricSources` 换成"测试中…"/转轴,但这个视觉状态**不决定能不能点**:
    /// 哪怕当前是单个测试按钮让它进入"测试中"的显示,这颗按钮依旧可点,点下去会取代那一轮。
    private var testAllSourcesButton: some View {
        Button {
            testAllSources()
        } label: {
            HStack(spacing: 4) {
                if isTestingLyricSources {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
                Text(isTestingLyricSources ? L10n.t("测试中…") : L10n.t("测试全部"))
            }
            .font(.system(size: 11, weight: .medium))
        }
        .controlSize(.small)
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
    }

    /// 每个来源格子尾部的测试按钮/结果状态。跟 `sourceCheckbox` 是平级的 HStack 兄弟节点,
    /// 不叠在它上面(叠加方案在实机上悬停/点击会跟铺满整格的开关 Button 打架)。三种形态:
    /// - 还没测过、也没在悬停:完全不显示(不给静止状态添视觉噪音)。
    /// - 悬停中(还没测过,或者正在测):给一个中性的"测试"小图标按钮,鼠标真压在它自己身上
    ///   时再叠一层圆形底色 —— 单靠一个裸图标看不出"这是能点的东西"。真在测的时候换成小
    ///   转轴,不管有没有悬停都要看得见。
    /// - 已经有结果:一个按状态上色的小图标,不管有没有悬停都常驻显示(结果是持续有效的
    ///   信息,不该只在悬停时才看得见),再点一次等于重新测这一个源。
    ///
    /// **原因文案用 `.popover` 自绘,不用 `.help()`** —— popover 能精确控制多行换行
    /// (`.frame(width:)+.fixedSize`),`.help()` 换行控制没这么直接。
    ///
    /// **"还没测过"这个态不给提示文案**:图标 + 点击行为已经说明白是干什么的。提示只留给
    /// warn/fail 结果 —— 那才是真正有必要读一下的具体原因。
    @ViewBuilder
    private func sourceTestAccessory(_ source: LyricsSource) -> some View {
        let state = sourceTestStates[source]
        // 用整行悬停(hoveredRow),不是 sourceCheckbox 自己那段更窄的悬停(hoveredSource)
        // ——理由见 ForEach 调用点的 .onHover 注释:两者中间隔着一段 Spacer 空白,只用
        // 后者会在鼠标途经空白那一段时让图标提前消失。
        let isRowHovered = hoveredRow == source
        let isAccessoryHovered = accessoryHoverSource == source
        let tooltip = sourceAccessoryTooltip(state)
        // Apple Music 是唯一一个"没配置账号就测不出任何东西"的源(见 AppleMusicConnection),
        // 未连接时整个测试入口**不出现**,不做成灰色禁用图标 —— 禁用态的灰图标(还带 hover
        // 底色)只是一个点不动的干扰物,该做的引导旁边那颗橙色感叹号已经在做了。
        //
        // 连**已有测试结果**那颗图标一起藏:它兼任"重测"按钮,断开账号后若留着,上一轮的
        // 旧结果仍然可点,又绕回那条必然失败的路;而那个结果本身也已经过期了。
        let testBlockedForConnection = source == .applemusic && !appleMusic.isConnected
        Group {
            if testBlockedForConnection {
                EmptyView()
            } else {
            switch state {
            case .testing:
                ProgressView().controlSize(.mini)
            case .result(let status, _):
                Button { testSource(source) } label: {
                    Image(systemName: statusSymbol(status))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(statusColor(status))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(source.displayName), \(L10n.t("测试"))")
                .accessibilityValue(tooltip ?? "")
            case nil:
                if isRowHovered || isAccessoryHovered {
                    Button { testSource(source) } label: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 10))
                            .foregroundStyle(isAccessoryHovered ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(source.displayName), \(L10n.t("测试"))")
                }
            }
            }
        }
        // 固定尺寸的命中区,不随内容是否可见变化——悬停判定(下面的 .onHover)要在图标
        // 还没出现(比如"还没测过、鼠标刚移进这一格"那一帧)时也能立刻生效,不依赖内容
        // 本身有没有渲染出东西来提供可命中的几何。
        .frame(width: 16, height: 16)
        // 鼠标真压在这个控件上时给一圈圆形底色——单靠图标本身的颜色变化不够明显,这一层才是
        // "这是可点的东西"最直接的信号(跟设置页其它按钮 hover 时的反馈同一个语言:有底色变化
        // = 能点)。没连账号时连 hover 底色一起跳过,否则那一格会冒出一个空的灰色圆底。
        .background(Circle().fill(isAccessoryHovered && !testBlockedForConnection ? Color.secondary.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .disabled(isTestingLyricSources || testBlockedForConnection)
        .onHover { hovering in
            guard !testBlockedForConnection else { return }
            accessoryHoverSource = hovering ? source : (accessoryHoverSource == source ? nil : accessoryHoverSource)
        }
        // `debug/hover-note?q=`:原因里含这段文字就当作指针停在这颗图标上,弹出原因;`off=1` 收起。
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
            let query = note.object as? String ?? ""
            if !query.isEmpty, tooltip?.contains(query) == true {
                accessoryHoverSource = source
            } else if accessoryHoverSource == source {
                accessoryHoverSource = nil
            }
        }
        .popover(isPresented: Binding(
            get: { isAccessoryHovered && tooltip != nil },
            set: { shown in if !shown { accessoryHoverSource = nil } }
        ), arrowEdge: .bottom) {
            if let tooltip {
                // `.frame(maxWidth:)` 单独用不住(文案会被截断):popover 的内容尺寸是按 Text
                // 的理想单行宽度算的,`maxWidth` 只是给了一个上限,不会主动把宽度收窄逼着它换行。
                // 要 `.frame(width:)` 钉死宽度 + `.fixedSize(horizontal: false, vertical: true)`
                // (横向不再收缩、纵向随内容长高)才会真的按这个宽度换行。
                Text(tooltip)
                    .font(.system(size: 11))
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .frame(width: 220, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
            }
        }
    }

    /// 悬浮在哪个来源的测试小图标上(只为上面那个自绘 popover,跟 hoveredSource——整格
    /// 悬停底色用的——是两件独立的事:这个格子悬停着,不代表鼠标正压在那个 16×16 的小
    /// 图标上)。
    @State private var accessoryHoverSource: LyricsSource?

    private func sourceAccessoryTooltip(_ state: LyricSourceTestState?) -> String? {
        switch state {
        // 通过(ok)不给提示——"接口有响应"这句话本身不携带任何决策信息,绿色✓已经说完了
        // 整件事,弹一个只会重复视觉状态的气泡纯属打扰。只有 warn/fail 才有值得读的原因。
        case .result(let status, let detail): return status == .ok ? nil : detail
        // 还没测过 / 正在测:都不给提示,理由见函数声明处注释。
        case .testing, nil: return nil
        }
    }

    private func statusSymbol(_ status: LyricSourceTestService.Status) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.circle.fill"
        case .fail: return "wifi.slash"
        }
    }

    private func statusColor(_ status: LyricSourceTestService.Status) -> Color {
        switch status {
        case .ok: return .green
        case .warn: return .orange
        case .fail: return .secondary
        }
    }

    /// 单独测一个源——不管这个源当前是启用还是禁用都能测(想测一个已经关掉的源、
    /// 决定要不要重新打开,同样是合理的用法),跟「全部测试」只测已启用源的口径不同。
    ///
    /// 不再守卫 `isTestingLyricSources`——「全部测试」现在随时可以点、
    /// 随时会取代正在跑的任意一轮(哪怕是这个函数发起的)。这里靠 generation 编号辨认
    /// "我是不是被取代了":被取代那一轮的引擎子进程会被 `cancelRunning()` 杀掉、
    /// `await` 因此抛错,如果这时候 generation 已经变了(说明"全部测试"或另一次单独测试
    /// 抢先了),这次的收尾整段放弃——不写"失败"结果(会误导用户以为这个源真的测试
    /// 失败),也不去动 `isTestingLyricSources`(新那一轮还在跑,不该被这里踩成 false)。
    private func testSource(_ source: LyricsSource) {
        lyricSourceTestGeneration += 1
        let generation = lyricSourceTestGeneration
        isTestingLyricSources = true
        sourceTestStates[source] = .testing
        Task {
            do {
                try await LyricSourceTestService.shared.test(source: source) { result in
                    guard generation == lyricSourceTestGeneration,
                          let matched = LyricsSource(rawValue: result.source) else { return }
                    sourceTestStates[matched] = .result(
                        status: result.status,
                        detail: result.reasonText)
                }
            } catch {
                if generation == lyricSourceTestGeneration {
                    sourceTestStates[source] = .result(
                        status: .fail, detail: ErrorText.describe(error))
                }
            }
            if generation == lyricSourceTestGeneration {
                // 跑完了却没报回这个源(引擎这一轮没测它):别让它一直转圈。
                if sourceTestStates[source] == .testing { sourceTestStates[source] = nil }
                isTestingLyricSources = false
            }
        }
    }

    /// **故意不守卫 `isTestingLyricSources`** —— 这是唯一一个"随时能点、会取代任何正在
    /// 跑的一轮"的入口,跟 `testSource` 的取代/generation 机制完全对称,理由见
    /// `isTestingLyricSources` 声明处注释。
    private func testAllSources() {
        lyricSourceTestGeneration += 1
        let generation = lyricSourceTestGeneration
        isTestingLyricSources = true
        for source in LyricsSource.allCases where features.lyricsSources.contains(source) {
            sourceTestStates[source] = .testing
        }
        Task {
            do {
                try await LyricSourceTestService.shared.test(source: nil) { result in
                    guard generation == lyricSourceTestGeneration,
                          let matched = LyricsSource(rawValue: result.source) else { return }
                    sourceTestStates[matched] = .result(
                        status: result.status,
                        detail: result.reasonText)
                }
            } catch {
                // 子进程整个没跑起来(比如引擎二进制缺失)——已经标成"测试中"的
                // 那些格子要有个交代,不能永远转圈,统一改成失败并带上原因。仅在自己仍是
                // 最新一轮时才写,理由同 testSource 的 catch 分支。
                if generation == lyricSourceTestGeneration {
                    for source in LyricsSource.allCases where sourceTestStates[source] == .testing {
                        sourceTestStates[source] = .result(
                            status: .fail, detail: ErrorText.describe(error))
                    }
                }
            }
            if generation == lyricSourceTestGeneration {
                // 正常跑完时,还挂着「测试中」的是这一轮没测到的源(比如被这一轮取代的那次单测测的是个已关闭的源,
                // 或者还没落盘就点了测试):清回未测,不让它一直转圈、也点不了重测。
                for source in LyricsSource.allCases where sourceTestStates[source] == .testing {
                    sourceTestStates[source] = nil
                }
                isTestingLyricSources = false
            }
        }
    }

    // 「语言」这一段:歌词读成什么语言、写成什么字 —— 译文、繁简、读音各一张卡,所有展示面看到的是同一份结果。
    // 各展示面显不显示译文和读音是它们自己的开关,在「歌词显示」里(04 章决策 42)。
    private var languageSection: some View {
        // 间距同 SettingsPage 的卡间距(14):包一层只为挂同一片背景光,同「来源」那一段。
        VStack(spacing: 14) {
            translationCard
            if showsChineseVariant { chineseVariantCard }
            readingCard
        }
        // 玻璃要背后有东西才看得出来,跟 Last.fm 各段同一份淡色光(12 章决策 63)。
        .background { LastfmGlassGlow() }
    }

    private var translationCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("译文"))
            // 顺序是一条链:要哪种语言 → 没有译文时兜底 → 兜底要的语言包。
            SettingsRow(icon: "globe", title: L10n.t("译文语言")) {
                SettingsGlassMenuPicker(
                    selection: Binding(
                        get: { features.lyricsTranslationLanguage },
                        set: { features.lyricsTranslationLanguage = $0; Task { await features.save() } }
                    ),
                    options: LyricsTranslationLanguage.allCases,
                    label: \.displayName,
                    compact: true
                )
            }
            CardDivider()
            // 副标题要写出歌词会不会发到网上,按翻译来源列表此刻的样子算(09 章)。
            SettingsRow(
                icon: "character.book.closed",
                title: L10n.t("无译文时自动翻译"),
                subtitle: features.translationReach.settingsPageSubtitle
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { features.lyricsMachineTranslation },
                    set: { features.lyricsMachineTranslation = $0; Task { await features.save() } }
                ))
            }
            if features.lyricsMachineTranslation {
                CardDivider()
                // 「翻译语言包」「Bergamot 翻译模型」挂在列表里各自那一行下面。
                TranslationEngineRows()
            }
        }
    }

    /// 繁简转换对完全不听中文歌的人是纯噪声,按系统首选语言和界面语言收起来;条件见 `ChineseVariant.settingsCardShown`。
    private var showsChineseVariant: Bool {
        ChineseVariant.settingsCardShown(readsChinese: AppSettings.userReadsChinese, uiLanguage: L10n.current,
                                         hasSeenChineseLyrics: settings.hasSeenChineseLyrics,
                                         current: settings.lyricsChineseVariant)
    }

    /// 「繁简」卡:只有繁简转换一行,收起来的条件见 `showsChineseVariant`。
    private var chineseVariantCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("繁简"))
            SettingsRow(icon: "character.bubble", title: L10n.t("繁简转换"), trailingWrapsBelow: true) {
                SettingsGlassTabPicker(
                    selection: Binding(
                        get: { settings.lyricsChineseVariant },
                        set: { newValue in
                            settings.lyricsChineseVariant = newValue
                            local.chineseVariant = newValue
                        }
                    ),
                    options: ChineseVariant.allCases,
                    label: { variant in
                        switch variant {
                        case .off: return L10n.t("不转换")
                        case .simplified: return L10n.t("简体")
                        case .traditional: return L10n.t("繁体")
                        }
                    },
                    compact: true
                )
            }
        }
    }

    /// 「读音」卡:示例 → 标注读音的语言(组名「汉字与韩文」下的常用五种)→ 日语读音 → 注音位置 → 其他文字(展开后是其余语言)。示例按此刻的设置现算(繁简也算进去),
    /// 改一项立刻看到结果。
    private var readingCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("读音"))
            SettingsRawRow {
                LyricsTextSample(
                    scripts: settings.romanizationScripts,
                    japaneseReading: settings.japaneseReadingStyle,
                    chineseVariant: showsChineseVariant ? settings.lyricsChineseVariant : .off
                )
                .padding(.bottom, 6)
            }
            CardDivider()
            // 按语言分别开关 —— 同一个人对不同语言的需求常常是相反的:听日文歌要罗马字才跟得上,听中文歌完全
            // 不需要拼音。这一行只决定哪些语言产出读音、所有展示面共用。选项一律写**语言名**(标题问的就是语言),
            // 标成什么方案放在各自的悬停说明里;常用五种的格子里再写一个转写示例。
            SettingsRow(icon: "textformat.alt", title: L10n.t("标注读音的语言")) {
                Text(String(format: L10n.t("已开启 %@ / %@"),
                            "\(Self.allReadings.filter { settings.romanizationScripts.contains($0.option) }.count)",
                            "\(Self.allReadings.count)"))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // 组名跟「其他文字」展开后的组名同一样式,让两块读成按文字分的并列几组。见 14 章决策 333。
            SettingsRawRow {
                VStack(alignment: .leading, spacing: 6) {
                    readingGroupTitle(L10n.t("汉字与韩文"))
                    SettingsEqualColumns(columns: 2, spacing: 6) {
                        ForEach(Self.commonReadings) { romanizationTile($0) }
                    }
                }
                .padding(.bottom, 4)
            }
            // 日语勾着才有得选;跟语言格子同样双写。
            if settings.romanizationScripts.contains(.japanese) {
                CardDivider()
                SettingsRow(
                    icon: "character.ja",
                    title: L10n.t("日语读音"),
                    subtitle: settings.japaneseReadingStyle == .kana
                        ? L10n.t("只给汉字标注平假名") : L10n.t("整句标注罗马字")
                ) {
                    SettingsGlassTabPicker(
                        selection: Binding(
                            get: { settings.japaneseReadingStyle },
                            set: { newValue in
                                settings.japaneseReadingStyle = newValue
                                local.japaneseReading = newValue
                            }
                        ),
                        options: JapaneseReadingStyle.allCases,
                        label: { style in
                            switch style {
                            case .romaji: return L10n.t("罗马字")
                            case .kana: return L10n.t("假名")
                            }
                        },
                        compact: true
                    )
                }
            }
            CardDivider()
            // 按组标在字旁边的读音和整行显示的读音都跟它(菜单栏、触控栏的副行除外)。见 10 章决策 78、79。
            SettingsRow(icon: "arrow.up.arrow.down", title: L10n.t("注音位置"),
                        subtitle: L10n.t("逐词和整行显示的读音都按这里放")) {
                SettingsGlassTabPicker(
                    selection: $settings.perWordReadingPosition,
                    options: PerWordReadingPosition.allCases,
                    label: { position in
                        switch position {
                        case .above: return L10n.t("上方")
                        case .below: return L10n.t("下方")
                        }
                    },
                    compact: true
                )
            }
            CardDivider()
            otherScriptsRow
            if showOtherScripts {
                ForEach(Self.otherReadingGroups, id: \.title) { group in
                    readingGroupBlock(group)
                }
            }
        }
    }

    /// 读音语言的一格。日 / 韩 / 中以外的语言按 10 章决策 49、10 章决策 51 的标准写;阿拉伯语只管歌词源自带的读音。
    private struct ReadingLanguage: Identifiable {
        let title: String
        let option: RomanizationScripts
        let help: String
        var example: String?
        var id: Int { option.rawValue }
    }

    private struct ReadingGroup {
        let title: String
        var note: String?
        let languages: [ReadingLanguage]
    }

    /// 常用的五种:做成两列、格子里带转写示例。固定这五种,不按歌词库里出现过的语言挑:挑出来的会随库变,
    /// 同一个设置在不同时候出现在不同地方。示例是写死的样例,不随界面语言变。
    private static var commonReadings: [ReadingLanguage] {
        [
            ReadingLanguage(title: L10n.t("日语"), option: .japanese,
                            help: L10n.t("罗马字，如 こんにちは → konnichiwa"), example: "こんにちは → konnichiwa"),
            ReadingLanguage(title: L10n.t("韩语"), option: .korean,
                            help: L10n.t("罗马字，如 안녕하세요 → annyeonghaseyo"), example: "안녕하세요 → annyeonghaseyo"),
            ReadingLanguage(title: L10n.t("普通话"), option: .chinese,
                            help: L10n.t("拼音，如 你好 → nǐ hǎo"), example: "你好 → nǐ hǎo"),
            ReadingLanguage(title: L10n.t("粤语"), option: .cantonese,
                            help: L10n.t("粤拼（Jyutping），如 你好 → nei5 hou2"), example: "你好 → nei5 hou2"),
            ReadingLanguage(title: L10n.t("闽南语"), option: .hokkien,
                            help: L10n.t("台罗（Tâi-lô），如 阮 → guán"), example: "阮 → guán"),
        ]
    }

    /// 其余十九种按文字分组,收在「其他文字」里。
    private static var otherReadingGroups: [ReadingGroup] {
        [
            ReadingGroup(title: L10n.t("西里尔字母与希腊字母"), languages: [
                ReadingLanguage(title: L10n.t("俄语"), option: .russian,
                                help: L10n.t("GOST 1983（联合国推荐），如 Привет → Privet")),
                ReadingLanguage(title: L10n.t("乌克兰语"), option: .ukrainian,
                                help: L10n.t("乌克兰国家体系（联合国推荐），如 Привіт → Pryvit")),
                ReadingLanguage(title: L10n.t("保加利亚语"), option: .bulgarian,
                                help: L10n.t("保加利亚国家体系（联合国推荐），如 Здравей → Zdravey")),
                ReadingLanguage(title: L10n.t("白俄罗斯语"), option: .belarusian,
                                help: L10n.t("白俄罗斯国家体系（联合国推荐），如 Прывітанне → Pryvitannie")),
                ReadingLanguage(title: L10n.t("塞尔维亚语"), option: .serbian,
                                help: L10n.t("塞尔维亚语拉丁字母（联合国推荐），如 Љубав → Ljubav")),
                ReadingLanguage(title: L10n.t("马其顿语"), option: .macedonian,
                                help: L10n.t("北马其顿官方证件写法，如 Ѓорѓи → Gjorgji")),
                ReadingLanguage(title: L10n.t("哈萨克语"), option: .kazakh,
                                help: L10n.t("哈萨克斯坦官方拉丁字母（2021），如 Сәлем → Sälem")),
                ReadingLanguage(title: L10n.t("希腊语"), option: .greek,
                                help: L10n.t("ELOT 743（联合国推荐），如 Καλημέρα → Kaliméra")),
            ]),
            ReadingGroup(title: L10n.t("南亚与东南亚"), languages: [
                ReadingLanguage(title: L10n.t("泰语"), option: .thai,
                                help: L10n.t("皇家学术院转写（RTGS），如 สวัสดี → sawatdi")),
                ReadingLanguage(title: L10n.t("印地语"), option: .hindi,
                                help: L10n.t("ISO 15919，如 नमस्ते → namastē")),
                ReadingLanguage(title: L10n.t("孟加拉语"), option: .bengali,
                                help: L10n.t("ISO 15919，如 ভালোবাসা → bhālōbāsā")),
                ReadingLanguage(title: L10n.t("旁遮普语"), option: .punjabi,
                                help: L10n.t("ISO 15919，如 ਸਤਿ ਸ੍ਰੀ → sati srī")),
                ReadingLanguage(title: L10n.t("古吉拉特语"), option: .gujarati,
                                help: L10n.t("ISO 15919，如 નમસ્તે → namastē")),
                ReadingLanguage(title: L10n.t("泰米尔语"), option: .tamil,
                                help: L10n.t("ISO 15919，如 வணக்கம் → vaṇakkam")),
                ReadingLanguage(title: L10n.t("泰卢固语"), option: .telugu,
                                help: L10n.t("ISO 15919，如 నమస్కారం → namaskāraṁ")),
                ReadingLanguage(title: L10n.t("卡纳达语"), option: .kannada,
                                help: L10n.t("ISO 15919，如 ನಮಸ್ಕಾರ → namaskāra")),
                ReadingLanguage(title: L10n.t("马拉雅拉姆语"), option: .malayalam,
                                help: L10n.t("ISO 15919，如 നമസ്കാരം → namaskāraṁ")),
                ReadingLanguage(title: L10n.t("僧伽罗语"), option: .sinhala,
                                help: L10n.t("斯里兰卡国家体系，如 ලංකා → laṅkā")),
            ]),
            ReadingGroup(title: L10n.t("阿拉伯字母"), note: L10n.t("只显示歌词源自带的读音"), languages: [
                ReadingLanguage(title: L10n.t("阿拉伯语"), option: .arabic,
                                help: L10n.t("只显示歌词源自带的读音")),
            ]),
        ]
    }

    private static var allReadings: [ReadingLanguage] {
        commonReadings + otherReadingGroups.flatMap(\.languages)
    }

    /// 「其他文字」展开没有。只是界面状态,每次打开设置都收着。
    @State private var showOtherScripts = false

    private var otherScriptsRow: some View {
        let others = Self.otherReadingGroups.flatMap(\.languages)
        return SettingsRow(
            icon: "globe.europe.africa",
            title: L10n.t("其他文字"),
            subtitle: L10n.t("西里尔字母、希腊字母、南亚与东南亚文字、阿拉伯字母")
        ) {
            HStack(spacing: 8) {
                Text(String(format: L10n.t("已开启 %@ / %@"),
                            "\(others.filter { settings.romanizationScripts.contains($0.option) }.count)",
                            "\(others.count)"))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(showOtherScripts ? 90 : 0))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleOtherScripts() }
        .keyboardPressable { toggleOtherScripts() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(showOtherScripts ? L10n.t("已展开") : L10n.t("已折叠"))
        .accessibilityAction { toggleOtherScripts() }
    }

    private func toggleOtherScripts() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showOtherScripts.toggle() }
    }

    private func readingGroupBlock(_ group: ReadingGroup) -> some View {
        let allOn = group.languages.allSatisfy { settings.romanizationScripts.contains($0.option) }
        return SettingsRawRow {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    readingGroupTitle(group.title)
                    if let note = group.note {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if group.languages.count > 1 {
                        Button(allOn ? L10n.t("关闭全部") : L10n.t("开启全部")) {
                            setReadings(group.languages.map(\.option), on: !allOn)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
                SettingsEqualColumns(columns: SettingsLanguageTile.columns, spacing: 6) {
                    ForEach(group.languages) { romanizationTile($0) }
                }
            }
            .padding(.bottom, 6)
        }
    }

    private func readingGroupTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func romanizationTile(_ language: ReadingLanguage) -> some View {
        let on = settings.romanizationScripts.contains(language.option)
        return Button {
            setReadings([language.option], on: !on)
        } label: {
            SettingsLanguageTile(title: language.title, mark: on ? .on : .off, detail: language.example)
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(cornerRadius: SettingsLanguageTile.cornerRadius))
        .help(language.help)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// 读音语言开关双写:AppSettings 持久化,LocalPlaybackSource 让当前这首立刻重新加载。
    private func setReadings(_ options: [RomanizationScripts], on: Bool) {
        var next = settings.romanizationScripts
        for option in options {
            if on { next.insert(option) } else { next.remove(option) }
        }
        settings.romanizationScripts = next
        local.romanizationScripts = next
    }

    // 「时间与断句」这一段:歌词什么时候出现(时间轴偏移)、一句怎么断(断句)。
    private var timingSection: some View {
        VStack(spacing: 14) {
            offsetCard
            lineBreakCard
            if PodcastTranscriptAligner.isSupported { TranscriptFollowCard() }
        }
        .background { LastfmGlassGlow() }
    }

    /// 时间轴偏移:「全部播放器」一行,单独配过的、正在放的、刚加的播放器各一行。每个播放器的偏移都摆在明面上,
    /// 不藏在下拉菜单里 —— 看不见的非零偏移正是这一项要避免的事。
    private var offsetCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("时间轴偏移"), subtitle: L10n.t("正值使歌词提前，负值使歌词延后"))
            SettingsRow(icon: "timer", title: L10n.t("全部播放器")) {
                HStack(spacing: 8) {
                    if offsets.globalOffsetMs != 0 {
                        Button(L10n.t("重置")) { setOffset(0, scope: "") }
                            .buttonStyle(.link)
                            .fixedSize()
                    }
                    offsetStepper(scope: "")
                }
            }
            ForEach(offsetPlayerRows, id: \.self) { bundleID in
                CardDivider()
                playerOffsetRow(bundleID)
            }
            let rows = offsetPlayerRows
            let addable = offsetPlayerCandidates.filter { !rows.contains($0) }
            if !addable.isEmpty {
                CardDivider()
                SettingsRawRow(insetToText: true) {
                    SettingsGlassActionMenu(
                        title: L10n.t("为其他播放器单独设置"),
                        systemImage: "plus",
                        entries: addable.map { bundleID in
                            .action(playerDisplayName(bundleID)) { addedOffsetPlayers.append(bundleID) }
                        }
                    )
                    .padding(.vertical, 8)
                }
            }
        }
        .settingsPolling(every: 2) {
            refreshNowPlayingPlayer()
        }
        .onAppear { refreshNowPlayingPlayer() }
    }

    /// 一个播放器的偏移。没单独配过时显示「跟随「全部播放器」」,步进器里是「全部播放器」那档的值(灰字),
    /// 按一下就从那个值起改成它自己的一档;单独配过的尾部多一颗 ×,改回跟随。刚从菜单加进来、还跟随着的
    /// 那一行也有 ×,作用是把这一行拿掉。
    private func playerOffsetRow(_ bundleID: String) -> some View {
        let follows = offsetFollowsGlobal(bundleID)
        let removable = follows && addedOffsetPlayers.contains(bundleID)
        let xLabel = removable ? L10n.t("移除") : L10n.t("改回跟随「全部播放器」")
        let name = playerDisplayName(bundleID)
        return SettingsRow(
            icon: "app",
            iconImage: AppIconResolver.icon(forBundleID: bundleID),
            title: bundleID == nowPlayingBundleID ? name + L10n.t("（正在播放）") : name,
            subtitle: follows ? L10n.t("跟随「全部播放器」") : nil
        ) {
            HStack(spacing: 8) {
                if !follows || removable {
                    Button {
                        clearPlayerOffset(bundleID)
                        addedOffsetPlayers.removeAll { $0 == bundleID }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.glassIcon())
                    .help(xLabel)
                    .accessibilityLabel(xLabel)
                }
                offsetStepper(scope: bundleID)
            }
        }
    }

    /// 「− 数值 +」玻璃胶囊,±5 秒、步长 0.05 秒,到头那颗按钮变灰。跟随「全部播放器」时数值是那一档的(灰字),
    /// 从它起改。
    private func offsetStepper(scope: String) -> some View {
        let follows = offsetFollowsGlobal(scope)
        let base = follows ? offsets.globalOffsetMs : storedOffsetMs(scope)
        let step = 50
        let limit = 5000
        return HStack(spacing: 0) {
            Button { setOffset(max(-limit, base - step), scope: scope) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .disabled(base <= -limit)
            .accessibilityLabel(L10n.t("延后"))
            Text(String(format: L10n.t("%@ 秒"), AppSettings.signedSeconds(ms: base)))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(base == 0 || follows ? Color.secondary : Color.primary)
                .lineLimit(1)
                .frame(minWidth: 52)
                .padding(.horizontal, 2)
            Button { setOffset(min(limit, base + step), scope: scope) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .disabled(base >= limit)
            .accessibilityLabel(L10n.t("提前"))
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .foregroundStyle(.secondary)
        .settingsCardBackground(cornerRadius: 14)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t("时间轴偏移"))
    }

    // 两项跟繁简 / 罗马音同样双写:AppSettings 持久化,LocalPlaybackSource 让当前这首立刻重新加载。
    // 卡头的适用范围就是这两项生效的展示面;触控栏合并另有「合计不超过 5 秒」一条,写在 04 章,不进副标题。
    private var lineBreakCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("断句"), subtitle: L10n.t("仅用于悬浮歌词、灵动岛、菜单栏和触控栏"))
            SettingsRow(
                icon: "rectangle.split.2x1",
                title: L10n.t("长句拆分"),
                subtitle: L10n.t("单行无法完整显示时，拆分为多段依次显示")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { settings.splitLongLyricLines },
                    set: { settings.splitLongLyricLines = $0; local.splitsLongLyricLines = $0 }
                ))
            }
            CardDivider()
            SettingsRow(
                icon: "rectangle.compress.vertical",
                title: L10n.t("短句合并"),
                subtitle: L10n.t("相邻短句可容纳于一行时合并显示")
            ) {
                SettingsSwitch(isOn: Binding(
                    get: { settings.mergeShortLyricLines },
                    set: { settings.mergeShortLyricLines = $0; local.mergesShortLyricLines = $0 }
                ))
            }
        }
    }

    // 「歌词库」段:「歌词库」(库里有什么)、「批量匹配」(缺的怎么补)、「存储」(存在哪、存成什么格式)。
    // 三条规则贯穿:
    //   1. 每个动作都落在它所属那一行的**尾部**,不设独立的按钮行;
    //   2. 卡名行右侧只放"这张卡的入口动作"(跟「歌词来源」卡右上角的「测试」同一语法);
    //   3. 统计块的读法照系统设置「储存空间」:总数 + 一条比例条 + 图例,不用六格平级数字。
    @ViewBuilder
    private var managementCard: some View {
        // 三张卡:「歌词库」(只读统计)、「批量匹配」(两轮扫描)、「存储」。前两张由
        // LyricsLibraryStatsPanel 自己画 —— 两张卡共用同一份扫描状态和同一个轮询循环,拆到这里会变成两份。
        // 它自己订阅 store、自己在 .task 里 reload(onlyIfChanged:),不把 @ObservedObject 挂到这一页上。
        // 间距同 SettingsPage 的卡间距(14):包一层只为挂同一片背景光,同前三段。
        VStack(spacing: 14) {
        LyricsLibraryStatsPanel()
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("存储"))
            lyricsFolderRow
            CardDivider()
            lyricsWordFormatRow
            // 另外多存了几种格式时多出一条从属行:说明还存着哪些副本,并给出删掉的入口。
            if features.lyricsWordFormats.count > 1 {
                CardDivider()
                SettingsSubRow(title: String(format: L10n.t("同时存为：%@"),
                                             L10n.list(features.lyricsWordFormats.dropFirst().map(Self.lyricsWordFormatName)))) {
                    LyricsWordFormatDeleteCopiesButton { confirmDeleteLyricsWordFormatCopies() }
                }
            }
            // 只在偏离默认位置时多出一条从属行:既说明了状态(你现在不在默认位置),又给出退路。
            // 放在默认状态下也摆一颗"恢复默认"是在给一个点了什么都不会变的按钮占位。
            if !features.lyricsDir.isEmpty {
                CardDivider()
                SettingsSubRow(title: L10n.t("已改用自定义位置")) {
                    Button(L10n.t("恢复默认位置")) {
                        features.lyricsDir = ""
                        Task { await features.save() }
                    }
                    .buttonStyle(.link)
                }
            }
        }
        LyricsImportSettingsCard()
        }
        // 玻璃要背后有东西才看得出来,跟 Last.fm 各段同一份淡色光(12 章决策 63)。
        .background { LastfmGlassGlow() }
    }

    /// 「歌词文件夹」行:标题 + 路径胶囊(点了在访达中打开)+「更改…」,全部在同一行。
    ///
    /// 路径用 `~` 缩写,放不下时按整段省略(`folderPathCandidates`),完整路径放 tooltip。
    ///
    /// `SettingsRow` 的 HStack 里"标题列 / Spacer / 尾部"是三个可伸缩成员,SwiftUI **均分**亏空(见 04 章
    /// 「设计决策」第 15 条)。这个仓库为此踩过两种坑:按钮被压成没有文字的空圆角矩形(「我的配色主题」命名行)、
    /// 标题被压成换行。所以尾部**只有路径文字可压**:「更改…」`.fixedSize()` 一分不让,路径 `.layoutPriority(-1)`
    /// 最后拿空间、拿不够就换更短的写法。
    private var lyricsFolderRow: some View {
        let url = features.effectiveLyricsDir
        return SettingsRow(
            icon: "folder",
            title: L10n.t("歌词文件夹"),
            subtitle: L10n.t("更改位置后，已有文件不会随之移动")
        ) {
            HStack(spacing: 8) {
                // 路径本身就是「在访达中显示」那颗按钮:一行里不再另摆一颗同义的按钮。
                Button {
                    // 引擎那边(见 lyrimuse-engine/lyricsexport.go)只在真正解析/导出过
                    // 至少一首歌之后才会建这个目录,这里先兜底建一下。建不成(自选目录在一块没挂载的外置盘上、
                    // 没有写权限)或者打不开时要说一句,不能点了没反应。
                    let failed = { (error: Error) in
                        NSAlert.notice(String(format: L10n.t("无法打开此文件夹：%@"), url.path),
                                       detail: ErrorText.describe(error)).runModal()
                    }
                    do {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        ExternalOpener.open(url, onFailure: { failed($0) })
                    } catch {
                        failed(error)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        let candidates = Self.folderPathCandidates((url.path as NSString).abbreviatingWithTildeInPath)
                        ViewThatFits(in: .horizontal) {
                            ForEach(candidates.dropLast(), id: \.self) { Text($0).lineLimit(1).fixedSize() }
                            Text(candidates.last ?? "").lineLimit(1).truncationMode(.middle)
                        }
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                .layoutPriority(-1)
                .help(url.path)
                .accessibilityLabel(L10n.t("在访达中显示"))
                .accessibilityValue(url.path)
                Button(L10n.t("更改…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.prompt = L10n.t("选择")
                    panel.directoryURL = url
                    if panel.runModal() == .OK, let picked = panel.url {
                        // 选回默认位置就记成空串(= 用默认位置),别记成一条跟默认一样的「自定义路径」。
                        let isDefault = picked.standardizedFileURL.path
                            == LyrimusePaths.configFile("lyrics").standardizedFileURL.path
                        features.lyricsDir = isDefault ? "" : picked.path
                        Task { await features.save() }
                    }
                }
                .fixedSize()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
    }

    /// 路径胶囊的几种写法,从长到短:完整路径、首段 + 末两段、首段 + 末段(`~/…/lyrics`)。按整段省略,
    /// 别按字符从中间截:截在词中间时前后两截都是半个单词,看不出是哪个文件夹。
    static func folderPathCandidates(_ path: String) -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 3 else { return [path] }
        var out = [path]
        if parts.count > 4 { out.append(([parts[0], "…"] + parts.suffix(2)).joined(separator: "/")) }
        out.append(([parts[0], "…"] + parts.suffix(1)).joined(separator: "/"))
        return out
    }

    /// 「逐字歌词格式」行。进度那一块单独一个视图订阅 `LyricsWordFormatSwitchMonitor`,换格式期间每 0.25 秒刷新只重画这一行。
    private var lyricsWordFormatRow: some View {
        LyricsWordFormatRow(primary: features.lyricsWordFormats.first ?? .yrc) { pickLyricsWordFormat($0) }
    }

    static func lyricsWordFormatName(_ f: LyricsWordFormat) -> String {
        switch f {
        case .yrc: "YRC"
        case .ttml: "TTML"
        case .qrc: "QRC"
        case .krc: "KRC"
        case .enhancedLRC: L10n.t("增强 LRC")
        }
    }

    static func lyricsWordFormatDetail(_ f: LyricsWordFormat) -> String {
        switch f {
        case .yrc: L10n.t("网易云音乐的格式")
        case .ttml: L10n.t("Apple Music 等使用的标准格式，可带背景人声和译文")
        case .qrc: L10n.t("QQ 音乐的加密格式")
        case .krc: L10n.t("酷狗音乐的加密格式，可带译文")
        case .enhancedLRC: L10n.t("每个字带时间的 LRC，另存为 .enhanced.lrc")
        }
    }

    /// 换主格式:原来那几种留作副本,或删掉(删之前先打一份自动快照,设置里能恢复)。
    private func pickLyricsWordFormat(_ picked: LyricsWordFormat) {
        let current = features.lyricsWordFormats
        guard picked != current.first else { return }
        let alert = NSAlert()
        alert.messageText = String(format: L10n.t("逐字歌词改存为「%@」？"), Self.lyricsWordFormatName(picked))
        alert.informativeText = String(format: L10n.t("原来的 %@ 文件可以留作副本，删除前会先自动备份"),
                                       L10n.list(current.filter { $0 != picked }.map(Self.lyricsWordFormatName)))
        alert.addDefaultButton(L10n.t("保留副本"))
        alert.addDestructiveButton(L10n.t("删除原文件"))
        alert.addCancelButton()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            applyLyricsWordFormats([picked] + current.filter { $0 != picked }, backup: false)
        case .alertSecondButtonReturn:
            applyLyricsWordFormats([picked], backup: true)
        default:
            return
        }
    }

    /// 「同时存为」那行的「删除副本…」:会删文件,先确认,跟换主格式时那张确认框同一套说法(删前自动备份)。
    private func confirmDeleteLyricsWordFormatCopies() {
        let copies = Array(features.lyricsWordFormats.dropFirst())
        guard !copies.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = String(format: L10n.t("删除 %@ 副本？"), L10n.list(copies.map(Self.lyricsWordFormatName)))
        alert.informativeText = L10n.t("删除前会先自动备份")
        alert.addDestructiveButton(L10n.t("删除副本"))
        alert.addCancelButton()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        applyLyricsWordFormats(Array(features.lyricsWordFormats.prefix(1)), backup: true, deletingCopies: copies)
    }

    /// 写进 features.json,引擎热重读后先按旧格式导入、再整份按新格式导出(lyricsdirswitch.go 的 switchLyricsWordFormats)。
    /// backup:会删掉文件时先打一份自动快照;有歌词文件却没备份成就不改,同歌词管理的 takeAutoSnapshot。
    /// deletingCopies:「删除副本…」删掉的那几种,进度那一行据此说「删除」而不是「改存」。
    private func applyLyricsWordFormats(_ formats: [LyricsWordFormat], backup: Bool, deletingCopies: [LyricsWordFormat] = []) {
        let monitor = LyricsWordFormatSwitchMonitor.shared
        // 上一趟还没做完时不起第二趟:两趟各写一次 features.json,后写的会把先写的悄悄盖掉。
        guard !monitor.isBusy else { return }
        Task {
            if backup {
                monitor.beginBackup(to: formats, removing: deletingCopies)
                if await LyricsBackupStore.writeAutoSnapshot(reason: "word-format") == nil,
                   !LyricsBackupStore.hasNoLyricsFiles() {
                    monitor.cancel()
                    let alert = NSAlert.notice(L10n.t("自动备份失败，为避免数据无法恢复，本次未执行删除。请检查磁盘空间和配置文件夹的写入权限后重试"))
                    alert.alertStyle = .warning
                    _ = await NestedLoopLaunch.run { alert.runModal() }
                    return
                }
            }
            features.lyricsWordFormats = formats
            await features.save()
            monitor.requested(formats, removing: deletingCopies)
        }
    }

    // 只包含当前启用的来源、「播放器自带歌词」和开着的自定义歌词来源,按 lyricsPriorityOrder 里的相对顺序展示——"顺序优先"
    // 模式的列表只需要用户关心"我选的这几个,先后顺序是什么",被禁用的来源不出现在这份列表里,
    // 不需要用户先想着"跳过那些没打开的"。自定义歌词来源还没排进顺序表的接在最后(引擎同一个先后)。
    private var orderedEnabledSources: [LyricsPriorityEntry] {
        features.visibleLyricsPriorityEntries(pluginIDs: lyricPluginStore.priorityListIDs)
    }

    // MARK: 顺序优先列表:拖拽排序

    /// 卡片容器的命名坐标空间。行中线在它里面量、指针位移也在它里面算 —— 不能用 value.translation:
    /// 被拖的行自己在动,相对它量的位移会被它自己的位移吃掉(歌词管理列宽把手踩过同一个坑,
    /// 见 LyricsManagerView 那段注释)。
    private static let priorityListSpace = "lyrics-priority-list"

    struct SourceDragState {
        /// 被拖行在可见列表里的原下标。
        var source: Int
        /// 此刻该占的槽位(Core ReorderDrag.targetIndex 带滞回算出来的)。
        var target: Int
        /// 被拖行相对静止位置的纵向位移(已夹在列表首尾之间)。
        var translation: CGFloat
        /// 拖拽开始那一刻各可见行的静止中线,拖拽期间不再更新(让位动画进行中量到的是半路的位置)。
        var rowMidYs: [CGFloat]
    }

    /// 顺序列表里的一行:把手 + 序号 + 来源(勾选、状态图标,同网格那一格)+ 上下箭头。拖拽期间被拖行跟着指针走(不动画),其余行按
    /// Core 算出的让位位移挪(0.15s 让位动画;reduceMotion 时不动画)。frame 收集放在 .offset **之后**,量到的
    /// 才是静止位置而不是挪动中的位置。
    private func priorityRow(index: Int, source: LyricsPriorityEntry, visible: [LyricsPriorityEntry]) -> some View {
        let isDragged = sourceDrag?.source == index
        let offset: CGFloat = {
            guard let drag = sourceDrag else { return 0 }
            if isDragged { return drag.translation }
            return ReorderDrag.displacement(row: index, source: drag.source, target: drag.target, rowMidYs: drag.rowMidYs)
        }()
        // 把手落在图标列、序号落在标题那一列,跟上面「匹配算法」那一行的图标和标题对齐,所以不带 insetToText。
        return SettingsRawRow {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    // 锁拉丁语区,理由同 SettingsRow 里那处注释(SF Symbols 的部分符号有 CJK 变体)。
                    .environment(\.locale, Locale(identifier: "en"))
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
                    .help(L10n.t("拖动调整顺序"))
                    .accessibilityLabel(L10n.t("拖动调整顺序"))
                    .gesture(priorityDragGesture(index: index, visible: visible))
                Text("\(index + 1)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 14, alignment: .trailing)
                // 顺序优先时这份列表就是来源本身:勾掉一个来源,它落到下面「未启用的来源」里。
                if let lyricsSource = source.source {
                    sourceTileContent(lyricsSource)
                } else if let pluginID = source.pluginID {
                    lyricPluginPriorityTile(pluginID)
                    Spacer(minLength: 0)
                } else {
                    // 间距和内边距照 sourceCheckbox 的格子写,这一行才跟上下的来源行一样高、图标文字对齐。
                    HStack(spacing: 5) {
                        Image(systemName: "play.rectangle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 15, height: 15)
                            .accessibilityHidden(true)
                        Text(L10n.t("播放器自带歌词"))
                            .font(.system(size: 12.5))
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .hoverNote(L10n.t("KKBOX、Spotify、Amazon Music、洛雪音乐自己缓存的歌词"))
                    Spacer()
                }
                // 箭头保留:键盘 / VoiceOver 的通路。把手是 Image 不是按钮,VoiceOver 操作不了它。
                Button {
                    moveEnabledSource(source, direction: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.glassIcon())
                .disabled(index == 0)
                .opacity(index == 0 ? 0.3 : 1)
                .accessibilityLabel(L10n.t("上移"))
                Button {
                    moveEnabledSource(source, direction: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.glassIcon())
                .disabled(index == visible.count - 1)
                .opacity(index == visible.count - 1 ? 0.3 : 1)
                .accessibilityLabel(L10n.t("下移"))
            }
        }
        .offset(y: offset)
        .scaleEffect(isDragged ? 1.015 : 1)
        .zIndex(isDragged ? 1 : 0)
        .animation(isDragged || reduceMotion ? nil : .easeOut(duration: 0.15), value: sourceDrag?.target)
        .background(GeometryReader { geo in
            Color.clear.preference(
                key: PrioritySourceFramesKey.self,
                value: [source: geo.frame(in: .named(Self.priorityListSpace))]
            )
        })
    }

    /// 顺序列表里一个自定义歌词来源的那一格:勾选同来源格子(`LyricPluginSourceCheckbox`,勾掉它落到下面「未启用的来源」里;
    /// 被自动停用的勾是空的,再勾上是恢复)、「自定义」小标;开着却没参加匹配的(需要完成设置、被自动停用、没加载)后面跟一句原因。
    /// 名字和原因同一个布局优先级、各自截断:别给原因降优先级,名字一长它会被挤得只剩一点残字(14 章决策 264、304)。
    @ViewBuilder
    private func lyricPluginPriorityTile(_ id: String) -> some View {
        if let plugin = lyricPluginStore.installed.first(where: { $0.id == id }) {
            let note = lyricPluginStore.priorityListNote(id)
            HStack(spacing: 2) {
                LyricPluginSourceCheckbox(plugin: plugin)
                LyricPluginCustomBadge()
                if let note {
                    Text(verbatim: note)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(note)
                        .padding(.leading, 3)
                }
            }
        }
    }

    /// 把手上的拖拽手势。minimumDistance 4:点一下不算拖;macOS 没有按住拖动滚动这回事,不必担心跟滚动区抢。
    /// 开始时一次性快照各可见行的静止中线(任一行还没量到就不开始);拖拽中另一只把手来的事件不理;松手时
    /// 目标位变了才写回一次 lyricsPriorityOrder 并 save()。
    private func priorityDragGesture(index: Int, visible: [LyricsPriorityEntry]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.priorityListSpace))
            .onChanged { value in
                if sourceDrag == nil {
                    let mids = visible.compactMap { priorityRowFrames[$0]?.midY }
                    guard mids.count == visible.count, visible.indices.contains(index) else { return }
                    sourceDrag = SourceDragState(source: index, target: index, translation: 0, rowMidYs: mids)
                }
                guard var drag = sourceDrag, drag.source == index else { return }
                let raw = value.location.y - value.startLocation.y
                drag.translation = ReorderDrag.clampedTranslation(raw, source: drag.source, rowMidYs: drag.rowMidYs)
                drag.target = ReorderDrag.targetIndex(
                    rowMidYs: drag.rowMidYs, source: drag.source, current: drag.target,
                    draggedMidY: drag.rowMidYs[drag.source] + drag.translation
                )
                sourceDrag = drag
            }
            .onEnded { _ in
                guard let drag = sourceDrag, drag.source == index else { return }
                var changed = false
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    sourceDrag = nil
                    if drag.target != drag.source, visible.indices.contains(drag.source) {
                        changed = features.moveLyricsPriorityEntry(visible[drag.source], toVisibleIndex: drag.target,
                                                                   pluginIDs: lyricPluginStore.priorityListIDs)
                    }
                }
                if changed { Task { await features.save() } }
            }
    }

    // lyricsPriorityOrder 是全部源加「播放器自带歌词」的完整排列(用户排过的自定义歌词来源也在里面),不只是启用的那几个——
    // "上移/下移"是把 source 挪到"当前可见列表"里相邻的那一位,禁用的来源被跳过、位置不受影响,不需要临时把它们摘出数组
    // 再塞回去。跟把手拖拽松手走同一个入口(moveLyricsPriorityEntry → Core ReorderDrag.moved):相邻两行互换就是挪一位。
    private func moveEnabledSource(_ source: LyricsPriorityEntry, direction: Int) {
        guard let visibleIndex = orderedEnabledSources.firstIndex(of: source),
              features.moveLyricsPriorityEntry(source, toVisibleIndex: visibleIndex + direction,
                                               pluginIDs: lyricPluginStore.priorityListIDs) else { return }
        Task { await features.save() }
    }
}

/// 来源格子里那颗勾的样子:选中圈填来源色、里面一个白勾,没选中是一圈空心灰环加次要色的文字。内置来源(`sourceCheckbox`)
/// 和自定义歌词来源(`LyricPluginSourceCheckbox`)共用,两种格子的勾才长得一样。
///
/// 别拆回"系统复选框 + 品牌色圆点并排":那是同一个状态画了两遍。也别加胶囊底色,悬停反馈画在外面那一格上。
struct LyricSourceCheckLabel: View {
    let name: String
    let color: Color
    let on: Bool

    var body: some View {
        HStack(spacing: 5) {
            // 勾要留着:只画一个实心圆点的话,来源全开时这一排看上去就是一条静态色标图例,读不出"能点"。
            ZStack {
                Circle()
                    .fill(on ? color : .clear)
                    .overlay(
                        Circle().strokeBorder(
                            on ? .clear : Color.secondary.opacity(0.4), lineWidth: 1.5))
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 15, height: 15)
            // 固定 4 列网格里格宽是卡片宽度的四分之一,长译名先缩一点,再不够就单行 + 尾部省略号,不撑破整列;旁白读完整名字。
            Text(name)
                .font(.system(size: 12.5))
                .foregroundStyle(on ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
        }
        // 别加 `.frame(maxWidth: .infinity)`:按内容天然宽度来,"占满整格"交给外层 HStack,不然把尾部的小图标挤没。
        // 尾部小图标是 HStack 里的平级兄弟、不是叠上来的 overlay(叠加时点击互相抢占)。
        .padding(.vertical, 6)
        .padding(.leading, 6)
        .padding(.trailing, 2)
        // 整块(含内边距)都算命中区。
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// 「顺序优先」列表各行在卡片坐标空间里的 frame,按来源收集(见 LyricsSettingsTab.priorityRow)。
private struct PrioritySourceFramesKey: PreferenceKey {
    static let defaultValue: [LyricsPriorityEntry: CGRect] = [:]
    static func reduce(value: inout [LyricsPriorityEntry: CGRect], nextValue: () -> [LyricsPriorityEntry: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct AppearanceSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    /// 歌词窗口迷你那三根滑杆拖动中节流提交(`SliderCommitThrottle`):每写一次,设置页里的预览和真窗口都重排一遍。
    @State private var miniFontSizeThrottle = SliderCommitThrottle()
    @State private var miniHeaderWidthThrottle = SliderCommitThrottle()
    @State private var miniHeaderHeightThrottle = SliderCommitThrottle()
    /// 歌词窗口此刻开没开(`LyricsWindowSession.openKey`):开着时「打开」那颗键写「显示」,按下去是切到它。
    @AppStorage(LyricsWindowSession.openKey) private var lyricsWindowOpen = false
    /// 这台 Mac 此刻有没有触控栏:没有时「触控栏」那一段照样在,点进去只有一张「这台 Mac 没有触控栏」的说明卡。
    @ObservedObject private var touchBar = TouchBarAvailability.shared
    /// 系统或安装包不支持实时活动时,「实时活动」那一段整段不出现(`isOffered`)。
    @ObservedObject private var liveActivity = LiveActivityController.shared
    // (灵动岛「显示于」的选项快照和「所有屏幕」哨兵 tag 在 NotchSettingsRows.swift
    //  的 NotchScreenSettingsRows —— 只有那一处在用。)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 这一页用卡片组件(见 SettingsDesignSystem.swift),按展示方式分组:一张卡放四个总开关,
        // 之后每种展示方式各一张卡、只在这种方式开着时出现。「自动隐藏」那两行并进各形态的
        // 「行为」入口,真源见 UI/AutoHideSettingsRows.swift。
        //
        // 每一行自带一句副标题,而不是把四种方式的说明串成一整段 Section 尾注 —— 串起来的话
        // 读者得自己把每一小段对应回上面第几个开关。
        //
        // 分段选择器 + 实时预览一起钉在页顶,下面才是滚动区。预览必须常驻:这一页控件多到本来
        // 就要滚,调下半屏的字号时预览要是滚出视野,等于白做。
        //
        // 这里是真正的固定头部,不是 `.safeAreaInset`。safeAreaInset 是"悬浮"语义:ScrollView
        // 仍占着整块区域,内容会滑到那条悬浮层**底下**去 —— 滚过一段之后选择器和第一张卡看得见
        // 却点不动、鼠标放上去连滚都滚不动。详见 SettingsPageWithStickyHeader 上那段注释。
        //
        // 下面 Group 那段 switch 每个分支**全部**是 `EmptyView()`:三种形态都升级成了内容区里
        // 可交互的编辑台,`sectionPicker` 也因为同一个"固定头部点不动"的毛病挪回了滚动区(见下面
        // 那条注释),所以这个固定头部现在不挂任何东西、纯粹是一层空壳。要不要连壳一起拆是一次
        // 单独的决定。
        SettingsPageWithStickyHeader {
            // 每一段挂**自己那一段**的预览:三种形态各自有反映自己设置的预览,而且不看开关 ——
            // 配置卡关着也能调(见 currentSection),预览要是跟着开关藏起来,调的时候就看不见效果了。
            //
            // 分段选择器**放不进**这个固定头部,尽管"页级导航不该跟内容滚"听起来更对:放进来它
            // 整排点不动。跟预览里放的是哪一个、它内部有没有 hover 手势**无关**(给整块预览加
            // .allowsHitTesting(false) 也没用),是这个固定头部结构本身在 SwiftUI 里的事件派发行为。
            // 真要做,得把选择器换成 NSViewRepresentable 包的 NSSegmentedControl 绕开 SwiftUI 这一层。
            //
            // 选择器因此留在滚动区(那边是另一个 hosting view,命中正常),代价是滚下去之后要滚回
            // 顶部才能换段。
            //
            // 高度按当前段自己的预览走(见 SectionPreviewMetrics 头注),换段的高度变化用这条动画
            // 滑过去,别硬跳 —— 挂 value: sectionRaw,只在换段那一刻生效,不会波及预览内部的高频
            // 刷新(karaoke/跑马灯)。
            Group {
                switch section {
                // 悬浮歌词段和灵动岛段**刻意不钉预览条**:两段的预览都已经升级成内容区里的编辑台
                // (OverlayEditorStage / NotchEditorStage),里面有宽度调整条和工具栏浮层,而这个固定
                // 头部里的控件**点不动**(理由见上面那段注释)。能交互的预览只能待在滚动区。
                case .overlay: EmptyView()
                case .notch: EmptyView()
                // 实时活动的预览(LiveActivityPreviewStage)也在滚动区里。
                case .liveActivity: EmptyView()
                // 菜单栏这段也是内容区里的编辑台(MenuBarEditorStage),预览(MenuBarPreviewBar)在
                // 编辑台内部 —— 理由跟悬浮歌词/灵动岛那两支一致,这个固定头部收不到点击。
                case .menuBar: EmptyView()
                // 触控栏这段的预览(TouchBarPreviewStage)跟另外几段一样在滚动区里。
                case .touchBar: EmptyView()
                // 歌词窗口是一扇按需打开的真窗口,不做编辑台也不钉预览:要看效果就把那扇窗开着调。
                case .lyricsWindow: EmptyView()
                }
            }
            .animation(.easeOut(duration: 0.18), value: sectionRaw)
        } page: {
            SettingsPage(
                title: L10n.t("歌词显示"),
                // 展示方式开关互不排斥,直接点名、不写「前几种」让读者去对分段;实时活动不是每台都有,不点名。
                // 最后一段「歌词窗口」没有开关,靠快捷键/菜单按需打开,所以副标题要把它分开讲。
                // 控制在 29 字以内(13pt 下约 375pt,副标题限宽 380):再多一个字,末尾的词就单独折到第二行。
                subtitle: L10n.t("悬浮歌词、灵动岛、菜单栏和触控栏可同时开，歌词窗口按需打开")
                // 这里**不要**再写 showsHeader: false:六个分类里只有这一页没有 22pt 大标题会显得
                // 不一致。省下来的纵向空间由窗口高度补(见 SettingsView 的 .frame:minHeight 520 /
                // idealHeight 720),保证桌面悬浮歌词的开关能落在首屏。
            ) {
                sectionPicker
                currentSection
                    .id(section)
                    .transition(.opacity)
            }
        }
        .id(L10n.current)
        // 有没有触控栏会变(模拟器开关、外接触控栏的系统重连);打开这一页时补判一次,兜住漏掉的通知。
        .onAppear { touchBar.reevaluate() }
    }

    /// 这一页的五个分段,跟「歌词」页同一个范式(见 LyricsSettingsTab.Section 的注释)。
    ///
    /// 分法按**歌词落在哪块界面上**走 —— 这是这一页天然的结构:「桌面悬浮歌词」一张卡自己就有
    /// 十几项(字体/字号/颜色/描边/阴影/宽度/位置…),平铺的话开着两三个形态时这一页要滚很久,
    /// 想改灵动岛的一项得先翻过悬浮歌词的全部设置。歌词窗口的配置项(先是「动态封面」)归第四段,
    /// 不再散在「通用」页。
    ///
    /// **没有「其它」段**。跨形态的「自动隐藏」不再是一份共享的值:两个形态各自持有独立的
    /// 设置(`hideDuringScreenCapture` / `hideWhenNotPlaying` 归悬浮歌词,`notchHide*` 归灵动岛),
    /// 两行并进各形态**已经存在**的「行为」入口(悬浮歌词 =「行为」浮层 + 抽屉「窗口」组,
    /// 灵动岛 =「行为」浮层 + 抽屉「行为」组),真源合成一份 `UI/AutoHideSettingsRows.swift`。
    /// 这一页**不再有**任何一张只装隐藏开关的卡。
    ///
    /// 增减 rawValue 是安全的:`section` 那个计算属性带 `?? .overlay` 兜底,存的字符串认不出来
    /// (老版本停在一个已经删掉的段)时会落回悬浮歌词,不会白屏。
    ///
    /// **「歌词窗口」段不是一个 `LyricsSurface`**。前三个的 rawValue 是**跨文件契约**:菜单栏面板
    /// 那边的「全部设置…」要把这一页直接翻到对应的形态那一段,靠的就是往下面那个 @AppStorage 键
    /// 写这几个字符串(LyrimuseCore.LyricsSurface.appearanceSectionRawValue)。改名字不会编译报错,
    /// 只会表现成"长按灵动岛、设置窗口却停在悬浮歌词那一段"。`lyricsWindow` 没有对应的形态
    /// (那扇窗没有常驻开关,也进不了菜单栏面板那排磁贴),`LyricsSurface(rawValue:)` 对它返回 nil,
    /// 设置搜索目录那边因此单列一个构造器。
    ///
    /// **「触控栏」段同样不是一个 `LyricsSurface`**:它有常驻开关、也按宽度断句(断句用的是另一个类型
    /// `LineBreakSurface`),但不进菜单栏面板第一排那三个形态格子(面板里它在第二排,去处是
    /// `PanelQuickTarget.touchBar`)。分段取值在 `SettingsSearchCatalog.touchBarSectionValue`,
    /// 目录那边同样单列一个构造器。「实时活动」段同理,取值是 `SettingsSearchCatalog.liveActivitySectionValue`。
    private enum Section: String, CaseIterable, Identifiable {
        case overlay, notch, liveActivity, menuBar, touchBar, lyricsWindow
        var id: Self { self }
        var title: String {
            switch self {
            case .overlay: return L10n.t("悬浮歌词")
            case .notch: return L10n.t("灵动岛")
            case .liveActivity: return LiveActivitySurface.title
            case .menuBar: return L10n.t("菜单栏")
            case .touchBar: return L10n.t("触控栏")
            case .lyricsWindow: return L10n.t("歌词窗口")
            }
        }
    }

    // 键名跟菜单栏面板共用同一份常量,别再各写一遍字面量。
    @AppStorage(LyricsSurface.appearanceSectionStorageKey) private var sectionRaw = Section.overlay.rawValue
    /// 「歌词窗口」那一段的预览此刻在看哪个形态 —— 跟 LyricsWindowPreviewStage 共用同一个键
    /// (@AppStorage 同键自动同步),下面那些配置卡跟着它换:完整一套、迷你一套。
    @AppStorage(LyricsWindowPreviewStage.showsMiniStorageKey)
    private var lyricsWindowPreviewShowsMini = false
    /// 「歌词窗口」工具栏此刻弹着哪个浮层(同一时刻只弹一个,同菜单栏编辑台的 `popover`)。
    @State private var lyricsWindowPopover: LyricsWindowToolbarItem?
    /// 工具栏浮层的高度上限 = 点开那一刻按钮那一行上沿到屏幕顶的距离(见 lyricsWindowToolbarButton)。
    @State private var lyricsWindowPopoverMaxHeight: CGFloat = SettingsPopoverMetrics.defaultMaxHeight
    /// 浮层最多多宽(`StageTopProbe.popoverMaxWidth`),给了才分列。
    @State private var lyricsWindowPopoverMaxWidth: CGFloat?
    @State private var lyricsWindowRow1Probe = StageTopProbe()
    @State private var lyricsWindowRow2Probe = StageTopProbe()
    private var section: Section {
        let stored = Section(rawValue: sectionRaw) ?? .overlay
        return sections.contains(stored) ? stored : .overlay
    }

    private var sections: [Section] {
        Section.allCases.filter { $0 != .liveActivity || liveActivity.isOffered }
    }

    private var sectionPicker: some View {
        SettingsPageTabPicker(
            selection: Binding(
                get: { section },
                set: { next in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        sectionRaw = next.rawValue
                    }
                }),
            options: sections,
            label: \.title,
            mark: { .resolve(needsAttention: $0 == .liveActivity && liveActivityNeedsAttention, isOn: isSurfaceOn($0)) }
        )
        .padding(.bottom, 2)
    }

    /// 这一段的歌词此刻开着没有。歌词窗口没有开关,不标;没有触控栏的 Mac 上开关拨了也不生效,同样不标。
    private func isSurfaceOn(_ section: Section) -> Bool {
        switch section {
        case .overlay: return settings.classicOverlayEnabled
        case .notch: return settings.notchOverlayEnabled
        case .liveActivity: return settings.showLiveActivity
        case .menuBar: return settings.showLyricsInMenuBar
        case .touchBar: return settings.showLyricsInTouchBar && touchBar.settingsShowsPresent
        case .lyricsWindow: return false
        }
    }

    /// 实时活动开着却显示不出来(系统设置里关了,或没有可依附的窗口),提示见 `LiveActivityNoticeCard`。
    private var liveActivityNeedsAttention: Bool {
        if let shown = liveActivity.noticeOverride { return shown.needsAction }
        return settings.showLiveActivity && liveActivity.notice?.needsAction == true
    }

    @ViewBuilder
    private var currentSection: some View {
        switch section {
        case .overlay:
            // 编辑台:这一段的预览是内容区里的主体、不是顶部钉住的一条,因为它可交互(舞台里有
            // 宽度调整条、有点文字/点背景的命中区),而固定头部收不到事件(理由见上面 stickyHeader
            // 里那条注释)。钉条本身仍然在,只是这一段不用它 —— 灵动岛/菜单栏两段照旧,
            // SectionPreviewMetrics 的高度契约不受影响。
            OverlayEditorStage()
            // 总开关卡和抽屉背后垫一层光,玻璃卡才看得出边(同别的页的卡片列)。
            VStack(spacing: 14) {
                modeToggleCard(
                    icon: "captions.bubble",
                    title: L10n.t("悬浮歌词"),
                    isOn: Binding(
                        get: { settings.classicOverlayEnabled },
                        set: { LyricsOverlayWindowController.shared.setVisible($0) }))
                // 配置项**不跟开关联动**:关着也能调。把它藏起来只是让"先开、调完、再关"变成必须的
                // 操作顺序,并不能阻止什么;而想先配好再打开的人会以为这个形态没有可调项。
                //
                // 除总开关外的 18 项全在这个默认折叠的「全部设置」抽屉里 —— 高频项已经被编辑台和工具栏
                // 浮层接管,剩下的职责只有"全量兜底通路",没有理由常年占着两屏。每一组来自哪个文件见
                // `OverlayAllSettingsDrawer` 的头注,项数那个计数在同一个文件的 `disclosureHeader` 上。
                //
                // 别在这里长出常驻的「行为」卡或「自动隐藏」卡:锁定位置 / 长按拖动 / 悬浮淡化 + 两行
                // 自动隐藏这五项的宿主是编辑台工具栏第二行的「行为」浮层和抽屉的「行为」组,
                // 跟灵动岛那边取齐;真源 `UI/AutoHideSettingsRows.swift`。
                OverlayAllSettingsDrawer()
            }
            .background { LastfmGlassGlow() }
        case .notch:
            // 编辑台(照悬浮歌词那一段的范式):一小片屏幕顶端(菜单栏 + 刘海 + 桌面),灵动岛卡片
            // 1:1 挂在上面,里面有宽度调整条和两个工具栏浮层。它取代页顶那条钉住的 NotchPreviewBar
            // —— 那一层收不到点击(理由见上面 stickyHeader 里那条注释)。风格 / 宽度 / 显示在哪块屏幕
            // 都在编辑台里,这一段因此只剩"编辑台 + 总开关 + 显示歌词"三块。
            NotchEditorStage()
            // 总开关卡和抽屉背后垫一层光,玻璃卡才看得出边(同悬浮歌词那一段)。
            VStack(spacing: 14) {
                // 总开关排在编辑台下面而不是上面,跟悬浮歌词那一段同一个排法:先看见这个形态
                // 长什么样,再决定开不开。
                modeToggleCard(
                    icon: SurfaceGlyph.notch.rawValue,
                    title: L10n.t("灵动岛歌词"),
                    isOn: Binding(
                        get: { settings.notchOverlayEnabled },
                        set: { NotchLyricsWindowController.shared.setVisible($0) }))
                // 灵动岛那批布尔开关**不在页面上常驻**:宿主是编辑台工具栏第二行的三个浮层(见
                // NotchEditorStage.toolbarRow2)+ 下面「全部设置」抽屉兜底。分组按卡片解剖走(歌词行 /
                // 展开态 / 行为),浮层和抽屉调同一份分组视图,见 `NotchBehaviorItem` 头注。
                //
                // 别在这里长出常驻的「自动隐藏」卡:灵动岛自己那一份(`notchHide*`)的两行在编辑台
                // 工具栏的「行为」浮层和抽屉的「行为」组里,真源 `UI/AutoHideSettingsRows.swift`
                // (那条"开着「暂停/无播放时隐藏」就看不到收起动画"的结论也在那个文件里)。
                NotchAllSettingsDrawer()
            }
            .background { LastfmGlassGlow() }
        case .liveActivity:
            // 预览、总开关、按状态出现的提示,下面是样式、卡片内容和胶囊(`LiveActivityStyleCards`)。不看开关,关着也能先调好。
            LiveActivityPreviewStage()
            VStack(spacing: 14) {
                modeToggleCard(
                    icon: LiveActivitySurface.symbolName,
                    title: LiveActivitySurface.title,
                    subtitle: L10n.t("歌词显示在系统灵动岛中，未配备灵动岛的 Mac 显示在菜单栏中"),
                    isOn: $settings.showLiveActivity)
                LiveActivityNoticeCard()
                LiveActivityStyleCards()
            }
            .background { LastfmGlassGlow() }
        case .menuBar:
            // 编辑台(照悬浮歌词/灵动岛两段的范式):预览(MenuBarPreviewBar,原样复用)在编辑台
            // 内部 + 工具栏四个浮层(布局 / 配色 / 字体 / 行为)+ 重置 ▾ + 预览框里的宽度条。总开关沿用跟灵动岛一样
            // 的排法:排在编辑台**下面**,先看见长什么样再决定开不开。详见 MenuBarEditorStage.swift
            // 顶部注释。
            MenuBarEditorStage()
            // 总开关卡和抽屉背后垫一层光,玻璃卡才看得出边(同另外几段)。
            VStack(spacing: 14) {
                modeToggleCard(
                    icon: "menubar.rectangle",
                    title: L10n.t("菜单栏歌词"),
                    isOn: $settings.showLyricsInMenuBar)
                MenuBarAllSettingsDrawer()
            }
            .background { LastfmGlassGlow() }
        case .touchBar:
            // 编辑台:工具栏在预览上面,总开关卡和「全部设置」抽屉在预览下面,排法照歌词窗口那一段;工具栏、浮层、抽屉和三组行视图
            // 都在 UI/TouchBarSettingsRows.swift。有没有触控栏都给看预览,没有时预览下面只有一张说明卡。
            if touchBar.settingsShowsPresent {
                TouchBarEditorToolbar()
            }
            TouchBarPreviewStage()
            if touchBar.settingsShowsPresent {
                // 配置不看开关,关着也能先调好(同另外几段)。系统里取不到触控栏的那几个入口时(`TouchBarPrivateAPI.isAvailable`
                // 为假),开关的副标题换成「不会生效」的说明,开关照样能拨。
                // 总开关卡和抽屉背后垫一层光,玻璃卡才看得出边(同另外几段)。
                VStack(spacing: 14) {
                    modeToggleCard(
                        icon: SurfaceGlyph.touchBar.rawValue,
                        title: L10n.t("触控栏歌词"),
                        subtitle: TouchBarPrivateAPI.isAvailable
                            ? L10n.t("在功能栏中显示 Lyrimuse 图标，轻点展开歌词")
                            : L10n.t("当前系统未提供触控栏接口，开启后不生效"),
                        isOn: $settings.showLyricsInTouchBar)
                    TouchBarAllSettingsDrawer()
                }
                .background { LastfmGlassGlow() }
            } else {
                // 这台 Mac 此刻没有触控栏(真机没有,Xcode 的触控栏模拟器也没开):只放这一张说明卡,工具栏、开关和抽屉都不出现
                // —— 拨了也不会生效。开关存着的值不动。
                SettingsCard(cornerRadius: 18) {
                    SettingsRow(icon: "info.circle", title: L10n.t("此 Mac 未配备触控栏"),
                                subtitle: L10n.t("触控栏歌词仅适用于配备触控栏的 MacBook Pro")) {
                        EmptyView()
                    }
                }
            }
        case .lyricsWindow:
            // 预览排在最前面,跟另外三段的编辑台同一个位置 —— 先看见这个形态长什么样,再往下调它。
            //
            // 它跟那三块编辑台有一点本质不同:**不可交互**。那三块是"编辑台"(舞台里能拖宽度、能
            // 点工具栏浮层),这一块是纯预览 —— 歌词窗口的可调项本来就不靠拖拽(位置尺寸是用户自己
            // 拖那扇真窗口),而窗口里那十几处交互(「⋯」菜单、简介/榜单面板、逐行跳转、播控)放进
            // 设置页只会误触真实播放。理由和做法见 LyricsWindowPreviewStage。
            // 工具栏在预览上面,跟另外三段编辑台同一个位置:先看到能调什么,再看效果。
            lyricsWindowToolbar
            LyricsWindowPreviewStage(highlightsHeader: lyricsWindowPopover == .info) {
                lyricsWindowPopoverContent(.info)
            }
            // 预览下面那张卡,位置同另外三段的总开关卡。歌词窗口没有"开不开"这件事,这里放的是
            // 打开那扇真窗口(走 `AppActions.openLyricsWindow`,跟菜单栏面板、快捷键同一个入口)。
            // 「统计来源」(停播页、播放记录读 Last.fm 还是 ListenBrainz)在下面「全部设置」抽屉的「内容」组,两种尺寸共用、不进工具栏(12 章决策 211)。
            // 打开窗口那张卡和抽屉背后垫一层光,玻璃卡才看得出边(同另外几段)。
            VStack(spacing: 14) {
                SettingsCard(cornerRadius: 18) {
                    SettingsRow(icon: "macwindow", title: L10n.t("歌词窗口")) {
                        Button(lyricsWindowOpen ? L10n.t("显示") : L10n.t("打开")) {
                            // 按预览停在哪个尺寸开:迷你预览开迷你窗,完整预览开完整窗口;窗口已经开着就当场切过去。
                            if !LyricsWindowSession.requestForm(mini: lyricsWindowPreviewShowsMini) {
                                AppActions.shared.openLyricsWindow?()
                            }
                        }
                        .buttonBorderShape(.capsule)
                    }
                }
                // 配置分**两套**:上面预览那个「完整 / 迷你」切到哪个,下面就配哪个。
                //
                // 两种尺寸是两种用法 —— 完整多半是摊开来看的、跟随封面好看;迷你常年钉在角落当挂件,
                // 很多人要的是一块安静的纯色。共用一份就得二选一,所以各存各的(见 AppSettings 里那两组
                // 同名字段)。两边的行长得一模一样,所以抽成 lyricsWindowAppearanceRows 带参调用,
                // 别复制两份 —— 复制出来的那份迟早只改一边。
                //
                // 自定义颜色这两档会**反过来决定文字颜色**:歌词窗口的正文默认是白的,那是因为
                // 封面背景按 AM 的配方压暗(AMBackdrop)。用户填一个浅色背景时白字会直接
                // 消失,所以 LyricsWindowView.hasArtworkBackground 改成了真的算背景亮度 —— 判据在
                // LyricsWindowBackgroundLuma,selftest 钉着边界值。这里只管收集配置。
                // 工具栏浮层之外的全量兜底:默认折叠,展开后一组一张卡,顺序和组名跟工具栏一致。
                LyricsWindowAllSettingsDrawer(groupNames: lyricsWindowDrawerGroupNames) {
                    SettingsGroupCard(title: L10n.t("背景")) { lyricsWindowAppearanceRows(.background) }
                    SettingsGroupCard(title: L10n.t("字体")) { lyricsWindowAppearanceRows(.font) }
                    SettingsGroupCard(title: L10n.t("颜色")) { lyricsWindowAppearanceRows(.color) }
                    if lyricsWindowPreviewShowsMini {
                        SettingsGroupCard(title: L10n.t("行为")) { lyricsWindowBehaviorRows }
                    }
                    SettingsGroupCard(title: L10n.t("内容")) {
                        SettingsRowGroupStack {
                            lyricsWindowContentRows
                            ListeningStatsSourceRow()
                        }
                    }
                    SettingsGroupCard(title: L10n.t("布局")) { lyricsWindowAppearanceRows(.layout) }
                    if lyricsWindowPreviewShowsMini {
                        SettingsGroupCard(title: L10n.t("顶部信息")) { lyricsWindowMiniHeaderRows }
                    } else {
                        SettingsGroupCard(title: L10n.t("景深")) { lyricsWindowDepthTiles }
                        SettingsGroupCard(title: L10n.t("封面")) { lyricsWindowCoverRows }
                    }
                    // 网页显示的就是歌词窗口的完整布局、用的是这一套样式(19 章决策 12)。两种尺寸都有这一组。
                    SettingsGroupCard(title: L10n.t("网页歌词"), beta: true) { LyricsWindowWebSettingsRows() }
                    SettingsCard(cornerRadius: 18) {
                        lyricsWindowResetRow
                    }
                }
            }
            .background { LastfmGlassGlow() }
        }
    }

    /// 「重置」的作用范围声明,工具栏那颗和抽屉那一行共用这一句,两个入口必须一字不差。
    ///
    /// 用抽屉里的组名列出 `LyricsWindowStyleDefaults.restoreDefaults(mini:)` 恢复的那几组,组里只恢复一部分的
    /// 写设置名(完整的「动态封面」、迷你的「进度条」),再说另一种窗口不受影响;那个函数多管或少管一组时这两句跟着改。
    /// 别写成「当前预览的尺寸」或「仅限完整尺寸」,前者读起来像把窗口大小恢复默认,后者没说恢复了什么。见 07 章决策 224。
    private var lyricsWindowResetScope: String {
        lyricsWindowPreviewShowsMini
            ? L10n.t("背景、字体、颜色、行为、布局、顶部信息和进度条恢复默认，完整窗口不受影响")
            : L10n.t("背景、字体、颜色、布局、景深和动态封面恢复默认，迷你窗口不受影响")
    }

    /// 「重置」只管当前预览的那个尺寸,工具栏那颗和抽屉那一行共用。
    private var lyricsWindowResetForm: StyleResetForm { lyricsWindowPreviewShowsMini ? .lyricsWindowMini : .lyricsWindow }

    /// 「全部设置」抽屉折起来时列的组名,顺序同抽屉里各卡(迷你、完整两种尺寸的组不同)。
    private var lyricsWindowDrawerGroupNames: [String] {
        lyricsWindowPreviewShowsMini
            ? [L10n.t("背景"), L10n.t("字体"), L10n.t("颜色"), L10n.t("行为"), L10n.t("内容"), L10n.t("布局"), L10n.t("顶部信息"), L10n.t("网页歌词")]
            : [L10n.t("背景"), L10n.t("字体"), L10n.t("颜色"), L10n.t("内容"), L10n.t("布局"), L10n.t("景深"), L10n.t("封面"), L10n.t("网页歌词")]
    }

    /// 抽屉里的「恢复默认」:动作跟工具栏「重置 ▾」是同一个函数,标题 / 副标题也同一份。
    /// 这一行不能省:抽屉是键盘 / VoiceOver 的全量兜底通路,而工具栏那颗是 SwiftUI `Menu`
    /// (另外三段同款,见 `OverlayAllSettingsDrawer.resetRow`)。
    private var lyricsWindowResetRow: some View {
        SettingsRow(
            icon: "arrow.uturn.backward",
            title: L10n.t("恢复默认"),
            subtitle: lyricsWindowResetScope
        ) {
            StyleResetRowButton(form: lyricsWindowResetForm)
        }
    }

    /// 预览上面那排工具栏,照菜单栏编辑台(`MenuBarEditorStage.toolbar`)的样子:胶囊按钮 = 图标 ·
    /// 标题 · 当前值摘要,点开是浮层;浮层里的行跟下面「全部设置」抽屉是**同一份**。摘要和浮层
    /// 都跟着预览停在哪个尺寸走。
    ///
    /// 右边那格是「重置 ▾」,同另外三段:只恢复**当前预览的那个尺寸**(另一套不动,工具栏本来就
    /// 只管当前尺寸),管哪一套见 `lyricsWindowResetForm`,作用范围那句
    /// 见 `lyricsWindowResetScope`。
    ///
    /// 按钮按抽屉的顺序从上往下、从左往右排满,中间不留空:第一行两种尺寸都是「背景 · 字体 · 颜色」(管长什么样,同悬浮歌词
    /// 第一行),第二行迷你是「行为 · 内容 · 布局 · 顶部信息 · 网页歌词」,完整是「内容 · 布局 · 景深 · 封面 · 网页歌词」。第二行比
    /// 第一行多、本来对不成列,不放 `EditorToolbarResetReserve` 占位,同悬浮歌词第二行(19 章决策 19)。
    private var lyricsWindowToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 顺序同「全部设置」抽屉的卡,分组跟抽屉、设置搜索同名,字体 / 颜色两组跟另外三个形态同名。
            // 两行都按内容分宽,同悬浮歌词:第一行这一组的布局优先级高于中间的空白,先拿到「重置 ▾」以外的全部宽度。
            HStack(spacing: 8) {
                EditorToolbarContentWidthRow(spacing: 8) {
                    lyricsWindowToolbarButton(.background)
                    lyricsWindowToolbarButton(.font)
                    lyricsWindowToolbarButton(.color)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                EditorToolbarResetMenu(form: lyricsWindowResetForm, scope: lyricsWindowResetScope)
            }
            .overlay(alignment: .top) { lyricsWindowProbeAnchor(lyricsWindowRow1Probe) }
            // 第二行按内容分宽(同灵动岛第二行):「网页歌词」带 Beta 角标,等分时它那颗的摘要先被截成「…」。
            EditorToolbarContentWidthRow(spacing: 8) {
                if lyricsWindowPreviewShowsMini {
                    lyricsWindowToolbarButton(.behavior)
                }
                lyricsWindowToolbarButton(.content)
                lyricsWindowToolbarButton(.layout)
                if !lyricsWindowPreviewShowsMini {
                    lyricsWindowToolbarButton(.depth)
                }
                lyricsWindowToolbarButton(.info)
                lyricsWindowToolbarButton(.web)
            }
            .overlay(alignment: .top) { lyricsWindowProbeAnchor(lyricsWindowRow2Probe) }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 2)
        .editorToolbarGlassGroup()
        .environment(\.editorToolbarHoldsSummaries, lyricsWindowPopover != nil)
    }

    /// 按钮那一行上沿的测量点(同另外几段编辑台的 `StageTopProbe`)。
    private func lyricsWindowProbeAnchor(_ probe: StageTopProbe) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(StageTopProbeView(probe: probe))
    }

    /// 「背景」那颗的摘要:纯色 / 渐变用到的颜色全是不透明度 0 时写「透明」,不写档名 —— 那样读起来像铺了一块颜色。
    /// `colors` 是起止两色,纯色只看第一个。
    private func lyricsWindowBackgroundSummary(_ mode: LyricsWindowBackgroundMode, colors: [String]) -> String {
        switch mode {
        case .solid where LyricsWindowBackgroundLuma.allTransparent(hexes: Array(colors.prefix(1))),
             .gradient where LyricsWindowBackgroundLuma.allTransparent(hexes: colors):
            return L10n.t("透明")
        default:
            return lyricsWindowBackgroundModeName(mode)
        }
    }

    /// 文字颜色几档的名字,工具栏「颜色」摘要和那一格的下拉共用。
    private func lyricsWindowTextColorModeName(_ mode: LyricsWindowTextColorMode) -> String {
        switch mode {
        case .auto: L10n.t("自动")
        case .light: L10n.t("浅色")
        case .dark: L10n.t("深色")
        case .custom: L10n.t("自定义")
        }
    }

    /// 背景几档的名字,工具栏摘要和「背景」那一行的胶囊分段共用。
    private func lyricsWindowBackgroundModeName(_ mode: LyricsWindowBackgroundMode) -> String {
        switch mode {
        case .artwork: L10n.t("跟随封面")
        case .solid: L10n.t("纯色")
        case .gradient: L10n.t("渐变")
        case .glass: L10n.t("毛玻璃")
        }
    }

    private static let lyricsWindowToolbarFirstRow: [LyricsWindowToolbarItem] = [.background, .font, .color]

    /// 两行都按内容分宽,标签报文字本身的宽(`EditorToolbarContentWidthRow`)。
    private func lyricsWindowToolbarLabel(_ item: LyricsWindowToolbarItem) -> EditorToolbarButtonLabel {
        var label = lyricsWindowToolbarBaseLabel(item)
        label.fitsContent = true
        return label
    }

    private func lyricsWindowToolbarBaseLabel(_ item: LyricsWindowToolbarItem) -> EditorToolbarButtonLabel {
        let mini = lyricsWindowPreviewShowsMini
        switch item {
        case .background:
            let mode = mini ? settings.lyricsWindowMiniBackgroundMode : settings.lyricsWindowBackgroundMode
            let colors = mini
                ? [settings.lyricsWindowMiniBackgroundColorHex, settings.lyricsWindowMiniBackgroundColorEndHex]
                : [settings.lyricsWindowBackgroundColorHex, settings.lyricsWindowBackgroundColorEndHex]
            return EditorToolbarButtonLabel(icon: "photo.artframe", title: L10n.t("背景"),
                                            summary: lyricsWindowBackgroundSummary(mode, colors: colors))
        case .font:
            // 摘要报字体和粗细(迷你再加字号),同悬浮歌词「字体」那颗。
            var summary = FontFamilyPicker.displayName(
                for: mini ? settings.lyricsWindowMiniFontFamily : settings.lyricsWindowFontFamily)
                + " " + (mini ? settings.lyricsWindowMiniFontWeight : settings.lyricsWindowFontWeight).displayName
            if mini {
                summary += " " + String(format: L10n.t("%@pt"), "\(Int(settings.lyricsWindowMiniFontSize))")
            } else if settings.lyricsWindowFontScalePercent != LyricsWindowListTuning.Item.fontScale.defaultPercent {
                summary += " · " + LyricsWindowListTuning.Item.fontScale.percentText(settings.lyricsWindowFontScalePercent)
            }
            return EditorToolbarButtonLabel(icon: "textformat", title: L10n.t("字体"), summary: summary)
        case .color:
            // 卡拉OK效果开着报它(同菜单栏「颜色」那颗),关着报文字颜色的档位。
            let karaoke = mini ? settings.lyricsWindowMiniLyricsKaraoke : settings.lyricsWindowLyricsKaraoke
            let textMode = mini ? settings.lyricsWindowMiniTextColorMode : settings.lyricsWindowTextColorMode
            return EditorToolbarButtonLabel(icon: "paintpalette", title: L10n.t("颜色"),
                                            summary: karaoke ? L10n.t("卡拉OK效果") : lyricsWindowTextColorModeName(textMode))
        case .behavior:
            // 图标、摘要写法同悬浮歌词「行为」那颗(`OverlayEditorStage.behaviorSummary`)。
            return EditorToolbarButtonLabel(
                icon: "switch.2", title: L10n.t("行为"),
                summary: SettingsToggleSummary.text([
                    (title: L10n.t("悬停时显示播放控制"), isOn: settings.lyricsWindowMiniShowsControls),
                    (title: L10n.t("悬停时淡化"), isOn: settings.lyricsWindowMiniFadeOnHover),
                    (title: L10n.t("截屏时隐藏"), isOn: settings.lyricsWindowMiniHideDuringScreenCapture),
                    (title: L10n.t("暂停时隐藏"), isOn: settings.lyricsWindowMiniHideWhenNotPlaying),
                    (title: L10n.t("纯音乐/无歌词时隐藏"), isOn: settings.lyricsWindowMiniHideWhenNoLyrics),
                    (title: L10n.t("广告时隐藏"), isOn: settings.lyricsWindowMiniHideDuringAds),
                    (title: L10n.t("全屏时隐藏"), isOn: settings.lyricsWindowMiniHideInFullScreen),
                ]))
        case .layout:
            // 完整尺寸的「布局」摘要报对齐方式(「自动」报「自动对齐」);控件大小不是 100% 时追加。
            guard mini else {
                var summary = LyricsAlignmentSegmentedControl.summary(for: settings.lyricsWindowLyricsAlignment)
                if settings.lyricsWindowControlScalePercent != LyricsWindowControlScale.defaultPercent {
                    summary += " · \(Int(settings.lyricsWindowControlScalePercent.rounded()))%"
                }
                return EditorToolbarButtonLabel(icon: "rectangle.split.1x2", title: L10n.t("布局"), summary: summary)
            }
            // 「单行 / 双行」档下长句处理改成了滚动才追加 —— 默认值不报,跟菜单栏「布局」摘要同一条规则。
            var summary = LyricsWindowMiniLyricsLayoutLabel.text(for: settings.lyricsWindowMiniLyricsLayout)
            if settings.lyricsWindowMiniLyricsLayout != .list, settings.lyricsWindowMiniLineOverflow == .scroll {
                summary += " · " + OverlayLineOverflowLabel.text(for: .scroll)
            }
            return EditorToolbarButtonLabel(icon: "rectangle.split.1x2", title: L10n.t("布局"), summary: summary)
        case .depth:
            // 三项都是默认报「默认」,调过任一项报「自定义」。
            let tuning = settings.lyricsWindowListTuning.depth
            return EditorToolbarButtonLabel(icon: "camera.aperture", title: L10n.t("景深"),
                                            summary: tuning == .standard ? L10n.t("默认") : L10n.t("自定义"))
        case .content:
            var items = [
                (title: L10n.t("读音"), isOn: settings.showRomanization),
                (title: L10n.t("译文"), isOn: settings.showTranslation),
            ]
            if mini { items.append((title: L10n.t("进度条"), isOn: settings.lyricsWindowMiniShowsProgress)) }
            return EditorToolbarButtonLabel(icon: "checklist", title: L10n.t("内容"),
                                            summary: SettingsToggleSummary.text(items))
        case .info:
            if mini {
                let fields = settings.lyricsWindowMiniHeaderFields
                return EditorToolbarButtonLabel(
                    icon: "info.circle", title: L10n.t("顶部信息"),
                    summary: SettingsToggleSummary.text([
                        (title: L10n.t("封面"), isOn: settings.lyricsWindowMiniShowsCover),
                        (title: L10n.t("歌名"), isOn: fields.contains(.title)),
                        (title: L10n.t("歌手"), isOn: fields.contains(.artist)),
                        (title: L10n.t("专辑"), isOn: fields.contains(.album)),
                        (title: L10n.t("时间"), isOn: settings.lyricsWindowMiniShowsTime),
                    ]))
            }
            return EditorToolbarButtonLabel(
                icon: "photo", title: L10n.t("封面"),
                summary: SettingsToggleSummary.text([
                    (title: L10n.t("动态封面"), isOn: settings.motionCoverEnabled),
                ]))
        case .web:
            // 摘要报开没开,同悬浮歌词「OBS」那颗。
            return EditorToolbarButtonLabel(
                icon: "globe", title: L10n.t("网页歌词"),
                summary: settings.webLyricsEnabled ? L10n.t("已开启") : L10n.t("未开启"), beta: true)
        }
    }

    /// 浮层挂在按钮上往上弹(`arrowEdge: .top`),不往下压在预览上;高度封顶在按钮那一行上方的空间里,放不下时在浮层里滚,
    /// 不让系统翻下来(同另外几段编辑台,04 章决策 34、61)。
    private func lyricsWindowToolbarButton(_ item: LyricsWindowToolbarItem) -> some View {
        let label = lyricsWindowToolbarLabel(item)
        // 浮层开着时摘要量宽停住(`EditorToolbarHeldSummary`),按钮上的字照常换,同悬浮歌词、灵动岛编辑台。
        return EditorToolbarHeldSummary(summary: label.summary) { measured in
            Button {
                let probe = Self.lyricsWindowToolbarFirstRow.contains(item) ? lyricsWindowRow1Probe : lyricsWindowRow2Probe
                lyricsWindowPopoverMaxHeight = probe.popoverHeightLimit()
                lyricsWindowPopoverMaxWidth = probe.popoverMaxWidth()
                lyricsWindowPopover = item
            } label: {
                label.measuring(measured)
            }
            .editorToolbarButtonStyle()
            .popover(isPresented: Binding(
                get: { lyricsWindowPopover == item },
                set: { shown in
                    if shown { lyricsWindowPopover = item } else if lyricsWindowPopover == item { lyricsWindowPopover = nil }
                }), arrowEdge: .top) {
                lyricsWindowPopoverContent(item)
                    .environment(\.settingsPopoverMaxHeight, lyricsWindowPopoverMaxHeight)
                    .environment(\.settingsPopoverMaxWidth, lyricsWindowPopoverMaxWidth)
            }
        }
    }

    /// 浮层宽度按内容估、宁宽勿窄(`SettingsPopoverShell.width` 那条:窄了尾部控件 fixedSize
    /// 之后亏空全摊给标题,标题会被压没)。两列小块的那几个按一格放得下「名字 + ⓘ + 控件」定宽。
    @ViewBuilder
    private func lyricsWindowPopoverContent(_ item: LyricsWindowToolbarItem) -> some View {
        switch item {
        case .background:
            SettingsPopoverShell(title: L10n.t("背景"), width: 540) {
                VStack(spacing: 0) { lyricsWindowAppearanceRows(.background) }
            }
        case .font:
            SettingsPopoverShell(title: L10n.t("字体"), width: 640) {
                VStack(spacing: 0) { lyricsWindowAppearanceRows(.font) }
            }
        case .color:
            SettingsPopoverShell(title: L10n.t("颜色"), width: 640) {
                VStack(spacing: 0) { lyricsWindowAppearanceRows(.color) }
            }
        case .behavior:
            SettingsPopoverShell(title: L10n.t("行为"), width: 840) {
                VStack(spacing: 0) { lyricsWindowBehaviorRows }
            }
        case .layout:
            // 完整尺寸下面一排三格间距,西语、德语、英语的格名要 680 才不截断;迷你那几行不受影响。
            SettingsPopoverShell(title: L10n.t("布局"), width: lyricsWindowPreviewShowsMini ? 540 : 680) {
                VStack(spacing: 0) { lyricsWindowAppearanceRows(.layout) }
            }
        case .depth:
            SettingsPopoverShell(title: L10n.t("景深"), width: 680) {
                VStack(spacing: 0) { lyricsWindowDepthTiles }
            }
        case .content:
            SettingsPopoverShell(title: L10n.t("内容"), width: 440) {
                VStack(spacing: 0) { lyricsWindowContentRows }
            }
        case .info:
            if lyricsWindowPreviewShowsMini {
                SettingsPopoverShell(title: L10n.t("顶部信息"), width: 520) {
                    VStack(spacing: 0) { lyricsWindowMiniHeaderRows }
                }
            } else {
                SettingsPopoverShell(title: L10n.t("封面"), width: 420) {
                    VStack(spacing: 0) { lyricsWindowCoverRows }
                }
            }
        case .web:
            SettingsPopoverShell(title: L10n.t("网页歌词"), beta: true, width: 460) {
                LyricsWindowWebSettingsRows()
            }
        }
    }

    /// 「行为」那几行(工具栏浮层与抽屉同一份),只有迷你有(07 章决策 118、142、209)。标题、图标跟悬浮歌词「行为」里那颗
    /// (`OverlayBehaviorItem.fadeOnHover`、`AutoHideItem` 各项)和灵动岛 `NotchBehaviorItem.hideInFullScreen`
    /// 一样,几处一起改;值各管各的。自动隐藏几格的顺序同悬浮歌词:截屏、暂停、无歌词、广告、全屏。
    /// 「悬停时显示播放控制」跟迷你窗右上角那颗开关是同一个值,标题跟那颗按钮的悬停提示、悬浮歌词和菜单栏那两条同一个键,
    /// 图标同悬浮歌词 `OverlayBehaviorItem.showHoverControls`
    /// (07 章决策 26、14 章决策 239)。
    /// 浮层里三列(同悬浮歌词、灵动岛的「行为」):往上弹的浮层只有按钮上方约 200pt,两列时最后一排要滚才看得到。抽屉里照旧两列。
    @ViewBuilder
    private var lyricsWindowBehaviorRows: some View {
        SettingsTileGrid(columns: 3) {
            SettingsToggleTile(icon: "playpause.circle", title: L10n.t("悬停时显示播放控制"),
                               isOn: $settings.lyricsWindowMiniShowsControls)
            SettingsToggleTile(icon: "cursorarrow.motionlines", title: L10n.t("悬停时淡化"),
                               isOn: $settings.lyricsWindowMiniFadeOnHover)
            // 从属于「悬浮淡化」,只在它开着时出现(07 章决策 144)。
            if settings.lyricsWindowMiniFadeOnHover {
                SettingsToggleTile(icon: "cursorarrow.click", title: L10n.t("淡化时点按穿透"),
                                   help: L10n.t("淡化时点按将穿透到下层窗口；按住 ⌥ 可恢复不透明并进行操作"),
                                   isOn: $settings.lyricsWindowMiniFadeClickThrough)
            }
            SettingsToggleTile(icon: "camera.viewfinder", title: L10n.t("截屏时隐藏"),
                               help: L10n.t("截屏、录屏和屏幕共享均无法捕捉，但你仍可正常看到"),
                               isOn: $settings.lyricsWindowMiniHideDuringScreenCapture)
            SettingsToggleTile(icon: "pause.circle", title: L10n.t("暂停时隐藏"),
                               help: L10n.t("迷你尺寸下，暂停或未播放时隐藏，开始播放后重新显示"),
                               isOn: $settings.lyricsWindowMiniHideWhenNotPlaying)
            SettingsToggleTile(icon: "text.badge.xmark", title: L10n.t("纯音乐/无歌词时隐藏"),
                               help: L10n.t("迷你尺寸下，搜索确认无歌词后才隐藏，搜索期间照常显示"),
                               isOn: $settings.lyricsWindowMiniHideWhenNoLyrics)
            SettingsToggleTile(icon: "megaphone", title: L10n.t("广告时隐藏"),
                               isOn: $settings.lyricsWindowMiniHideDuringAds)
            SettingsToggleTile(icon: "arrow.up.left.and.arrow.down.right", title: L10n.t("全屏时隐藏"),
                               help: L10n.t("迷你尺寸下，所在屏幕有 App 全屏时隐藏"),
                               isOn: $settings.lyricsWindowMiniHideInFullScreen)
        }
        .animation(.default, value: settings.lyricsWindowMiniFadeOnHover)
    }

    /// 「内容」那几行(工具栏浮层与抽屉同一份):歌词窗口完整、迷你共用这一份读音 / 译文
    /// (`showRomanization` / `showTranslation`),跟悬浮歌词那份各管各的,见 04 章决策 42。
    /// 给哪些语言标读音只在「歌词 › 语言 › 标注读音的语言」里设,这里不放(04 章决策 47)。
    @ViewBuilder
    private var lyricsWindowContentRows: some View {
        SettingsTileGrid {
            SettingsToggleTile(icon: "textformat.alt", title: L10n.t("读音"), isOn: $settings.showRomanization)
            SettingsToggleTile(icon: "text.bubble", title: L10n.t("译文"), isOn: $settings.showTranslation)
            // 迷你底边那条进度条,只有迷你有(07 章决策 178)。
            if lyricsWindowPreviewShowsMini {
                SettingsToggleTile(icon: "slider.horizontal.below.rectangle", title: L10n.t("进度条"),
                                   help: L10n.t("关闭后，仅在悬停显示播放控制时出现"),
                                   isOn: $settings.lyricsWindowMiniShowsProgress)
            }
        }
    }

    /// 迷你「顶部信息」那几行(工具栏浮层与抽屉同一份)。只有迷你有这一组 —— 完整尺寸的曲目
    /// 信息在左栏,跟封面、进度、播控排在一起,是另一套排版。
    ///
    /// 一样一颗开关而不是一个多选下拉:系统 `Menu` 在这个项目里有前科 —— 它的实际可点范围
    /// 只有 label 固有尺寸那一点(「⋯」菜单为此整个换成了自绘面板,见 LyricsWindowView
    /// 的 titleSideButtons 注释),摆进 SettingsRow 的尾部槽位直接点不动。全仓的下拉都是
    /// `Picker(.menu)`,而 Picker 做不了多选,所以这里回到最朴素、也最经得起点的形态。
    @ViewBuilder
    private var lyricsWindowMiniHeaderRows: some View {
        // 五样显示开关三列小块,宽度 / 高度两根滑杆单独一框。
        SettingsRowGroupStack {
            SettingsTileGrid(columns: 3) {
                // 封面**自己一颗设置**,不并进 miniHeaderFields(同下面「时间」那条理由):
                // 那个 OptionSet 的 `visibleValues` 吐的是字符串,封面不是字符串。
                SettingsToggleTile(icon: "photo", title: L10n.t("封面"), isOn: $settings.lyricsWindowMiniShowsCover)
                SettingsToggleTile(icon: "music.note", title: L10n.t("歌名"), isOn: miniHeaderFieldBinding(.title))
                SettingsToggleTile(icon: "music.mic", title: L10n.t("歌手"), isOn: miniHeaderFieldBinding(.artist))
                SettingsToggleTile(icon: "square.stack", title: L10n.t("专辑"), isOn: miniHeaderFieldBinding(.album))
                // 时间自己一颗设置键(不并进 miniHeaderFields):上面三样是这首歌的元数据,时间不是,
                // 排版也不一样(更小更淡、单独一行)。并进那个 OptionSet 还会让老用户升级后默认拿不到 ——
                // 那个键他们早就有值,新加的位一律是 0。
                SettingsToggleTile(icon: "clock", title: L10n.t("时间"), isOn: $settings.lyricsWindowMiniShowsTime)
            }
            SettingsRowGroup {
                lyricsWindowMiniHeaderSizeRows
            }
        }
    }

    /// 相等守卫:拖动中量化后的等值赋值不再广播。
    private func commitMiniHeaderWidth(_ v: Double) {
        guard v != settings.lyricsWindowMiniHeaderWidthPercent else { return }
        settings.lyricsWindowMiniHeaderWidthPercent = v
    }

    private func commitMiniHeaderHeight(_ v: Double) {
        guard v != settings.lyricsWindowMiniHeaderHeightPercent else { return }
        settings.lyricsWindowMiniHeaderHeightPercent = v
    }

    /// 顶部信息区的宽度 / 高度两根滑杆。
    @ViewBuilder
    private var lyricsWindowMiniHeaderSizeRows: some View {
        SettingsRow(
            icon: "arrow.left.and.right",
            title: L10n.t("宽度"),
            help: L10n.t("顶部信息区占窗口宽度的百分比；文字超出时末尾显示省略号")
        ) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { miniHeaderWidthThrottle.value(or: settings.lyricsWindowMiniHeaderWidthPercent) },
                    set: { miniHeaderWidthThrottle.update($0, commit: commitMiniHeaderWidth) }
                ), in: LyricsWindowMiniHeaderWidth.percentRange, step: LyricsWindowMiniHeaderWidth.percentStep,
                   onEditingChanged: { miniHeaderWidthThrottle.editingChanged($0, commit: commitMiniHeaderWidth) })
                    .frame(width: 130)
                StableReadout(text: "\(Int(miniHeaderWidthThrottle.value(or: settings.lyricsWindowMiniHeaderWidthPercent).rounded()))%",
                              widest: StableReadout.percent(LyricsWindowMiniHeaderWidth.percentRange.upperBound), font: nil, minWidth: 38)
                    .foregroundStyle(.secondary)
            }
        }
        CardDivider()
        SettingsRow(
            icon: "arrow.up.and.down",
            title: L10n.t("高度"),
            help: L10n.t("顶部信息区占窗口高度的百分比（按歌名、歌手、时间三行均显示计算），字号与封面等比缩放")
        ) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { miniHeaderHeightThrottle.value(or: settings.lyricsWindowMiniHeaderHeightPercent) },
                    set: { miniHeaderHeightThrottle.update($0, commit: commitMiniHeaderHeight) }
                ), in: LyricsWindowMiniHeaderSize.percentRange, step: LyricsWindowMiniHeaderSize.percentStep,
                   onEditingChanged: { miniHeaderHeightThrottle.editingChanged($0, commit: commitMiniHeaderHeight) })
                    .frame(width: 130)
                StableReadout(text: "\(Int(miniHeaderHeightThrottle.value(or: settings.lyricsWindowMiniHeaderHeightPercent).rounded()))%",
                              widest: StableReadout.percent(LyricsWindowMiniHeaderSize.percentRange.upperBound), font: nil, minWidth: 38)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 完整尺寸「封面」那一行(工具栏浮层与抽屉同一份)。「动态封面」只有完整尺寸有 —— 迷你那枚
    /// 是顶部信息里的小图,不播动态封面。
    @ViewBuilder
    private var lyricsWindowCoverRows: some View {
        SettingsRowGroup {
            SettingsRow(
                icon: "photo.badge.arrow.down",
                title: L10n.t("动态封面"),
                help: L10n.t("仅部分专辑提供；低电量或「减弱动态效果」时自动暂停")
            ) {
                SettingsSwitch(isOn: $settings.motionCoverEnabled)
            }
            CardDivider()
            SettingsSubRow(
                title: L10n.t("来源"),
                help: String(format: L10n.t("其他平台包括 %@"),
                             L10n.list([L10n.t("QQ 音乐"), L10n.t("网易云音乐"), L10n.t("酷狗音乐")]))
            ) {
                HStack(spacing: 12) {
                    motionCoverSourceToggle(.apple, label: L10n.t("Apple Music"))
                    motionCoverSourceToggle(.other, label: L10n.t("其他平台"))
                }
                .disabled(!settings.motionCoverEnabled)
            }
            CardDivider()
            MotionCoverCacheRow()
        }
    }

    /// 「动态封面 › 来源」里的一处,可多选,最后一处取消不掉(置灰)。文字单独画、点文字也切换:子行尾部整体 `labelsHidden()`,
    /// 写成 Toggle 自己的标题会被吃掉,只剩一个勾。
    private func motionCoverSourceToggle(_ source: MotionCoverSource, label: String) -> some View {
        let on = features.motionCoverSources.contains(source)
        let locked = on && features.motionCoverSources.count == 1
        return HStack(spacing: 5) {
            Toggle(label, isOn: Binding(
                get: { on },
                set: { if $0 != on { features.toggleMotionCoverSource(source) } }))
                .toggleStyle(.checkbox)
            Text(label)
                .font(.system(size: 13))
                .contentShape(Rectangle())
                .onTapGesture { features.toggleMotionCoverSource(source) }
                .accessibilityHidden(true)
        }
        .disabled(locked)
    }

    /// 按预览停在哪个尺寸,把外观行绑到那一套字段上。
    @ViewBuilder
    private func lyricsWindowAppearanceRows(_ part: LyricsWindowAppearancePart) -> some View {
        if lyricsWindowPreviewShowsMini {
            lyricsWindowAppearanceRowsImpl(
                part: part,
                mode: $settings.lyricsWindowMiniBackgroundMode,
                direction: $settings.lyricsWindowMiniGradientDirection,
                startColor: Binding(
                    get: { settings.lyricsWindowMiniBackgroundColor },
                    set: { settings.lyricsWindowMiniBackgroundColorHex = $0.hexStringWithAlpha }),
                endColor: Binding(
                    get: { settings.lyricsWindowMiniBackgroundColorEnd },
                    set: { settings.lyricsWindowMiniBackgroundColorEndHex = $0.hexStringWithAlpha }),
                glass: $settings.lyricsWindowMiniGlassIntensity,
                textColorMode: $settings.lyricsWindowMiniTextColorMode,
                textColor: Binding(
                    get: { settings.lyricsWindowMiniTextColor },
                    set: { settings.lyricsWindowMiniTextColorHex = $0.hexStringWithAlpha }),
                font: $settings.lyricsWindowMiniFontFamily,
                fontSize: $settings.lyricsWindowMiniFontSize,
                lineOverflow: $settings.lyricsWindowMiniLineOverflow,
                miniLyricsLayout: $settings.lyricsWindowMiniLyricsLayout,
                karaoke: $settings.lyricsWindowMiniLyricsKaraoke,
                fontWeight: $settings.lyricsWindowMiniFontWeight,
                karaokeFill: $settings.lyricsWindowMiniKaraokeFill,
                karaokeFillColor: Binding(
                    get: { settings.lyricsWindowMiniKaraokeFillColor },
                    set: { settings.lyricsWindowMiniKaraokeFillColorHex = $0.hexStringWithAlpha }))
        } else {
            lyricsWindowAppearanceRowsImpl(
                part: part,
                mode: $settings.lyricsWindowBackgroundMode,
                direction: $settings.lyricsWindowGradientDirection,
                startColor: Binding(
                    get: { settings.lyricsWindowBackgroundColor },
                    set: { settings.lyricsWindowBackgroundColorHex = $0.hexStringWithAlpha }),
                endColor: Binding(
                    get: { settings.lyricsWindowBackgroundColorEnd },
                    set: { settings.lyricsWindowBackgroundColorEndHex = $0.hexStringWithAlpha }),
                glass: $settings.lyricsWindowGlassIntensity,
                textColorMode: $settings.lyricsWindowTextColorMode,
                textColor: Binding(
                    get: { settings.lyricsWindowTextColor },
                    set: { settings.lyricsWindowTextColorHex = $0.hexStringWithAlpha }),
                font: $settings.lyricsWindowFontFamily,
                karaoke: $settings.lyricsWindowLyricsKaraoke,
                fontWeight: $settings.lyricsWindowFontWeight,
                karaokeFill: $settings.lyricsWindowKaraokeFill,
                karaokeFillColor: Binding(
                    get: { settings.lyricsWindowKaraokeFillColor },
                    set: { settings.lyricsWindowKaraokeFillColorHex = $0.hexStringWithAlpha }),
                hdrHighlight: $settings.lyricsWindowHDRHighlight,
                spotifyCanvas: $settings.spotifyCanvasEnabled,
                alignment: $settings.lyricsWindowLyricsAlignment,
                showsControlScale: true,
                showsListTuning: true)
        }
    }

    /// 「歌词窗口」那一段外观配置的几块行(背景 / 文字 / 布局),**不带卡片外壳**:工具栏的浮层各取一块,
    /// 「全部设置」抽屉里同名的组摆的是同一份。完整尺寸和迷你尺寸各调
    /// 一次,只有绑定的字段不同(按预览停在哪个尺寸分派,见 `lyricsWindowAppearanceRows(_:)`)。
    @ViewBuilder
    private func lyricsWindowAppearanceRowsImpl(
        part: LyricsWindowAppearancePart,
        mode: Binding<LyricsWindowBackgroundMode>,
        direction: Binding<LyricsWindowGradientDirection>,
        startColor: Binding<Color>,
        endColor: Binding<Color>,
        glass: Binding<OverlayGlassIntensity>,
        textColorMode: Binding<LyricsWindowTextColorMode>,
        textColor: Binding<Color>,
        font: Binding<String>,
        /// 只有迷你尺寸传:完整尺寸的字号由视口高宽反推,不给上限,给「字号缩放」(见 AppSettings 那颗设置)。
        fontSize: Binding<Double>? = nil,
        /// 同样只有迷你尺寸传:完整尺寸是一整页正文,恒换行。
        lineOverflow: Binding<OverlayLineOverflow>? = nil,
        /// 同样只有迷你尺寸传:完整尺寸本来就是整页列表。
        miniLyricsLayout: Binding<LyricsWindowMiniLyricsLayout>? = nil,
        /// 卡拉OK效果、粗细、已唱颜色两种尺寸各一套(07 章决策 116、117、161)。
        karaoke: Binding<Bool>? = nil,
        fontWeight: Binding<OverlayFontWeight>? = nil,
        karaokeFill: Binding<LyricsWindowKaraokeFill>? = nil,
        karaokeFillColor: Binding<Color>? = nil,
        /// 只有完整尺寸传:「HDR 高亮」(07 章决策 165)。
        hdrHighlight: Binding<Bool>? = nil,
        /// 只有完整尺寸传:「Spotify Canvas」(07 章决策 183)。
        spotifyCanvas: Binding<Bool>? = nil,
        /// 只有完整尺寸传:迷你单行 / 双行居中、多行是完整布局那份列表的迷你版,不给对齐。
        alignment: Binding<LyricsRestingAlignment>? = nil,
        /// 只有完整尺寸传:「控件大小」(07 章决策 195)。迷你的控制条另有一套,不跟。
        showsControlScale: Bool = false,
        /// 只有完整尺寸传:「字体」里的字号缩放、读音 / 译文大小(07 章决策 216)。迷你「多行」共用这份列表但不跟。
        showsListTuning: Bool = false
    ) -> some View {
        switch part {
        case .background:
            SettingsRowGroupStack {
                SettingsRowGroup {
                    SettingsRow(icon: "photo.artframe", title: L10n.t("背景")) {
                        SettingsPillSegmentedControl(
                            selection: mode,
                            options: LyricsWindowBackgroundMode.allCases,
                            label: lyricsWindowBackgroundModeName)
                    }
                }
                if mode.wrappedValue == .artwork, let spotifyCanvas {
                    SettingsRowGroup {
                        SettingsRow(
                            icon: "play.rectangle",
                            title: L10n.t("Spotify Canvas"),
                            help: L10n.t("用这首歌在 Spotify 上的循环短片当背景；仅限在 Spotify 中放过的歌曲")
                        ) {
                            SettingsSwitch(isOn: spotifyCanvas)
                        }
                    }
                }
                // 下面几格都是「背景」的**从属项** —— 选了哪一档才出现哪一格,排成背景那一框下面的一组小块。
                if mode.wrappedValue != .artwork {
                    SettingsTileGrid {
                        if mode.wrappedValue == .gradient {
                            SettingsControlCell(icon: "arrow.up.and.down.righttriangle.up.righttriangle.down", title: L10n.t("方向")) {
                                // 玻璃下拉不用分段:两档放进这个小格子就挤满了,英文更放不下。
                                SettingsGlassMenuPicker(
                                    selection: direction,
                                    options: [LyricsWindowGradientDirection.vertical, .horizontal],
                                    label: { $0 == .vertical ? L10n.t("从上到下") : L10n.t("从左到右") },
                                    compact: true
                                )
                            }
                        }
                        if mode.wrappedValue.usesCustomColor {
                            // 两个颜色按**当前方向**叫「顶部/底部」或「左侧/右侧」,不叫「起点/终点」——
                            // 后者还要人回头去看方向那一格才知道是哪一端,而这几格本来就紧挨着。
                            SettingsControlCell(
                                icon: "paintpalette",
                                title: mode.wrappedValue != .gradient
                                    ? L10n.t("颜色")
                                    : (direction.wrappedValue == .vertical ? L10n.t("顶部颜色") : L10n.t("左侧颜色"))
                            ) {
                                AppColorPicker(selection: startColor)
                            }
                        }
                        if mode.wrappedValue == .gradient {
                            SettingsControlCell(
                                icon: "paintpalette.fill",
                                title: direction.wrappedValue == .vertical ? L10n.t("底部颜色") : L10n.t("右侧颜色")
                            ) {
                                AppColorPicker(selection: endColor)
                            }
                        }
                        // 浓淡复用悬浮歌词那套五档 Material(`OverlayGlassIntensity`),不另起一套档位 ——
                        // 系统就这五档,两处各定义一份只会漂。
                        if mode.wrappedValue == .glass {
                            SettingsControlCell(
                                icon: "square.on.square",
                                title: L10n.t("玻璃浓淡"),
                                help: L10n.t("毛玻璃效果折射窗口后方的桌面，因此在此模式下窗口本身为透明")
                            ) {
                                SettingsGlassMenuPicker(
                                    selection: glass,
                                    options: OverlayGlassIntensity.allCases,
                                    label: \.displayName,
                                    compact: true
                                )
                            }
                        }
                    }
                }
            }
            .animation(.default, value: mode.wrappedValue)
        case .font:
            // 字体 → 粗细 → 字号,同悬浮歌词、菜单栏、灵动岛的「字体」组。字号上限只有迷你传。
            // 完整尺寸的字号跟着窗口尺寸算(lyricFontSize),不给固定字号或上限,给的是在算出来的字号上整体乘的「字号缩放」,
            // 跟读音 / 译文大小排成下面一排三格(`lyricsWindowFontScaleTiles`),再下面是读音、译文各自的字体和粗细。
            // 两列小块:往上弹的浮层只有按钮上方约 200pt,一行一个控件放不下。
            SettingsRowGroupStack {
                SettingsTileGrid {
                    SettingsControlCell(
                        icon: "textformat",
                        title: L10n.t("字体"),
                        // 完整尺寸的字号由窗口大小推出、不给滑杆;迷你有「字号」上限滑杆。
                        help: fontSize != nil
                            ? L10n.t("仅作用于歌词；顶部信息和播放控制仍用系统字体")
                            : L10n.t("仅作用于歌词；字号随窗口大小自动调整")
                    ) {
                        FontFamilyPicker(selection: font)
                    }
                    // 排在字体和字号之间,同悬浮歌词:粗细是「这个字体族的哪一个粗细」。选的是正文那一档,读音 / 译文跟着细。
                    if let fontWeight {
                        SettingsControlCell(icon: "bold", title: L10n.t("粗细")) {
                            SettingsGlassMenuPicker(
                                selection: fontWeight,
                                options: OverlayFontWeight.allCases,
                                label: \.displayName,
                                compact: true
                            )
                        }
                    }
                    if let fontSize {
                        SettingsControlCell(
                            icon: "textformat.size",
                            title: L10n.t("字号"),
                            help: L10n.t("此为上限：窗口足够大时使用此字号，窗口缩小时文字随之缩小，以免超出窗口")
                        ) {
                            HStack(spacing: 6) {
                                // SteppedSlider 而不是原生带步长的构造器:后者会在轨道下面画一排刻度点。
                                // 相等守卫:拖动中量化后的等值赋值照样广播 objectWillChange,所有观察 AppSettings 的界面跟着白跑。
                                let commit: (Double) -> Void = { v in
                                    guard v != fontSize.wrappedValue else { return }
                                    fontSize.wrappedValue = v
                                }
                                SteppedSlider(value: Binding(
                                    get: { miniFontSizeThrottle.value(or: fontSize.wrappedValue) },
                                    set: { miniFontSizeThrottle.update($0, commit: commit) }
                                ), in: AppSettings.lyricsWindowMiniFontSizeRange, step: 1,
                                   onEditingChanged: { miniFontSizeThrottle.editingChanged($0, commit: commit) })
                                    .frame(width: 96)
                                StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(miniFontSizeThrottle.value(or: fontSize.wrappedValue)))"),
                                              widest: StableReadout.points(AppSettings.lyricsWindowMiniFontSizeRange.upperBound), font: nil, minWidth: 36)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if showsListTuning {
                    lyricsWindowFontScaleTiles
                    lyricsWindowSubLineFontTiles
                }
            }
        case .color:
            // 卡拉OK效果 → 文字颜色(开着卡拉OK时叫「未唱颜色」)→ 已唱颜色(只在开着卡拉OK时出现)→ HDR 高亮,
            // 叫法和图标同另外三个形态的「颜色」组。两列小块,理由同「字体」。
            // 完整尺寸下面另一排是读音、译文各自的颜色(`lyricsWindowSubLineColorTiles`)。
            SettingsRowGroupStack {
                SettingsTileGrid {
                    // 生效链路见 AppSettings.lyricsWindowMiniLyricsKaraoke / lyricsWindowLyricsKaraoke;关着时整行高亮(07 章决策 116)。
                    if let karaoke {
                        SettingsToggleTile(icon: "sparkles", title: L10n.t("卡拉OK效果"),
                                           help: L10n.t("逐字歌词随演唱逐字高亮；无逐字数据的歌曲整行高亮"),
                                           isOn: karaoke)
                    }
                    // 文字颜色是**自己一颗设置**,不是背景的派生物:「深底配深字」「毛玻璃上钉死白字」这类搭配要能表达。
                    // `.auto` 档按背景亮度算(LyricsWindowBackgroundLuma),仍是默认。
                    // 选「自定义」时取色块挂在这一格上;它叫「指定颜色」(悬停提示与搜索高亮),别叫「颜色」——
                    // 背景那一组已经有一格「颜色」。
                    SettingsControlCell(
                        icon: karaoke?.wrappedValue == true ? "circle.lefthalf.filled" : "paintpalette",
                        title: karaoke?.wrappedValue == true ? L10n.t("未唱颜色") : L10n.t("文字颜色"),
                        // 迷你的顶部信息和控制条跟歌词紧挨成一块,文字色一起走(LyricsWindowView.miniPrimaryColor);
                        // 完整尺寸只管歌词。说明按尺寸分开写,别合成一句。
                        help: fontSize != nil
                            ? L10n.t("作用于歌词、顶部信息和播放控制；「自动」根据背景亮度在浅色与深色之间切换")
                            : L10n.t("仅作用于歌词；「自动」根据背景亮度在浅色与深色之间切换")
                    ) {
                        HStack(spacing: 6) {
                            SettingsGlassMenuPicker(
                                selection: textColorMode,
                                options: [LyricsWindowTextColorMode.auto, .light, .dark, .custom],
                                label: lyricsWindowTextColorModeName,
                                compact: true
                            )
                            if textColorMode.wrappedValue.usesCustomColor {
                                AppColorPicker(selection: textColor)
                                    .help(L10n.t("指定颜色"))
                                    .settingsSearchHighlight(title: L10n.t("指定颜色"))
                            }
                        }
                    }
                    // 一格下拉,选「自定义」时旁边露出取色器(同悬浮歌词「未唱颜色」)。卡拉OK效果关着时没有已唱部分,不摆这一格。
                    if karaoke?.wrappedValue == true, let karaokeFill, let karaokeFillColor {
                        SettingsControlCell(
                            icon: "paintbrush.pointed",
                            title: L10n.t("已唱颜色"),
                            help: L10n.t("逐字填色时已唱部分使用此颜色")
                        ) {
                            HStack(spacing: 6) {
                                SettingsGlassMenuPicker(
                                    selection: karaokeFill,
                                    options: LyricsWindowKaraokeFill.allCases,
                                    label: LyricsWindowKaraokeFillLabel.text(for:),
                                    compact: true
                                )
                                if karaokeFill.wrappedValue == .custom {
                                    AppColorPicker(selection: karaokeFillColor)
                                }
                            }
                        }
                    }
                    if let hdrHighlight {
                        SettingsToggleTile(
                            icon: "sun.max",
                            title: L10n.t("HDR 高亮"),
                            help: L10n.t("在支持 HDR 的屏幕上提亮已唱部分，开启后更耗电"),
                            isOn: hdrHighlight)
                    }
                }
                if showsListTuning {
                    lyricsWindowSubLineColorTiles
                }
            }
            .animation(.default, value: karaoke?.wrappedValue)
        case .layout:
            if let miniLyricsLayout {
                SettingsRowGroup {
                    SettingsRow(
                        icon: "rectangle.split.1x2",
                        title: L10n.t("歌词布局"),
                        help: L10n.t("单行：仅显示当前句\n双行：显示当前句和下一句\n多行：与完整尺寸相同，整页滚动显示歌词")
                    ) {
                        SettingsPillSegmentedControl(
                            selection: miniLyricsLayout,
                            options: LyricsWindowMiniLyricsLayout.allCases,
                            label: LyricsWindowMiniLyricsLayoutLabel.text(for:)
                        )
                    }
                    // 长句处理只管「单行 / 双行」那套;「多行」是完整布局那份列表,恒换行。选了多行就不摆这一行,
                    // 摆着一颗改了没反应的开关只会让人以为坏了。
                    if miniLyricsLayout.wrappedValue != .list, let lineOverflow {
                        CardDivider()
                        SettingsRow(
                            icon: "arrow.left.and.right.text.vertical",
                            title: L10n.t("长句处理"),
                            help: L10n.t("换行（默认）：一行显示不下时折行显示\n滚动：每句只占一行，超出部分横向滚动；有逐字时间轴时随演唱进度滚动")
                        ) {
                            SettingsPillSegmentedControl(
                                selection: lineOverflow,
                                options: OverlayLineOverflow.allCases,
                                label: OverlayLineOverflowLabel.text(for:)
                            )
                        }
                    }
                }
            }
            if let alignment {
                lyricsWindowAlignmentRows(alignment, showsControlScale: showsControlScale)
            }
        }
    }

    /// 完整尺寸「布局」那一组:对齐方式(四档,同灵动岛)、控件大小、歌名大小(各一根 100%～200% 滑杆),下面一排三格歌词间距。
    /// 只有完整尺寸有,设置搜索那份名单靠这个函数认它们。
    private func lyricsWindowAlignmentRows(_ alignment: Binding<LyricsRestingAlignment>,
                                           showsControlScale: Bool) -> some View {
        SettingsRowGroupStack {
            SettingsRowGroup {
                SettingsRow(
                    icon: "text.alignleft",
                    title: L10n.t("对齐方式"),
                    help: L10n.t("「自动」按对唱声部对齐，合唱居中，无对唱信息时靠左")
                ) {
                    LyricsAlignmentSegmentedControl(selection: alignment, options: LyricsRestingAlignment.notchOptions)
                }
                if showsControlScale {
                    SettingsRow(
                        icon: "hand.tap",
                        title: L10n.t("控件大小"),
                        help: L10n.t("放大播放控制和其他按钮，网页歌词同样生效")
                    ) {
                        LyricsWindowControlScaleSlider()
                    }
                    SettingsRow(
                        icon: "textformat.size",
                        title: L10n.t("歌名大小"),
                        help: L10n.t("放大歌名和歌手，网页歌词同样生效")
                    ) {
                        LyricsWindowTitleScaleSlider()
                    }
                }
            }
            if showsControlScale {
                // 行与行、正文与读音、读音与译文之间,按卡片里从上到下的顺序。那一行在「内容」里关着时置灰。
                SettingsTileGrid(columns: 3) {
                    LyricsWindowListTuningTile(item: .lineSpacing, title: L10n.t("行间距"))
                    LyricsWindowListTuningTile(item: .romanizationGap, title: L10n.t("读音间距"))
                        .disabled(!settings.showRomanization)
                    LyricsWindowListTuningTile(item: .translationGap, title: L10n.t("译文间距"))
                        .disabled(!settings.showTranslation)
                }
            }
        }
    }

    /// 完整尺寸「字体」那一排:字号缩放、读音大小、译文大小(百分数,`LyricsWindowListTuning`)。只有完整尺寸有。
    @ViewBuilder
    private var lyricsWindowFontScaleTiles: some View {
        SettingsTileGrid(columns: 3) {
            LyricsWindowListTuningTile(item: .fontScale, title: L10n.t("字号缩放"))
            LyricsWindowListTuningTile(item: .romanizationSize, title: L10n.t("读音大小"))
                .disabled(!settings.showRomanization)
            LyricsWindowListTuningTile(item: .translationSize, title: L10n.t("译文大小"))
                .disabled(!settings.showTranslation)
        }
    }

    /// 完整尺寸「景深」:没唱到的行、唱过的行各自变暗多少,非当前行模糊多少(都是相对默认的倍数,随距离渐变的形状不变)。
    /// 只有完整尺寸有;系统「减弱动态效果」开着时模糊照旧全关。
    @ViewBuilder
    private var lyricsWindowDepthTiles: some View {
        SettingsTileGrid(columns: 3) {
            LyricsWindowListTuningTile(item: .upcomingDim, title: L10n.t("未唱变暗"))
            LyricsWindowListTuningTile(item: .pastDim, title: L10n.t("已唱变暗"))
            LyricsWindowListTuningTile(item: .blur, title: L10n.t("模糊"))
        }
    }

    /// 完整尺寸「字体」里读音、译文各自的字体和粗细(`LyricsWindowSubLineStyle`),左列读音、右列译文,每项都能跟随正文。
    /// 只有完整尺寸有;「内容」里关着读音 / 译文时那一格置灰。
    @ViewBuilder
    private var lyricsWindowSubLineFontTiles: some View {
        SettingsTileGrid {
            SettingsControlCell(icon: "textformat.alt", title: L10n.t("读音字体")) {
                FontFamilyPicker(selection: $settings.lyricsWindowRomanizationFontFamily, followsMain: true)
            }
            .disabled(!settings.showRomanization)
            SettingsControlCell(icon: "text.bubble", title: L10n.t("译文字体")) {
                FontFamilyPicker(selection: $settings.lyricsWindowTranslationFontFamily, followsMain: true)
            }
            .disabled(!settings.showTranslation)
            SettingsControlCell(icon: "bold", title: L10n.t("读音粗细"), help: L10n.t("「跟随正文」时比正文细两档")) {
                lyricsWindowSubLineWeightPicker($settings.lyricsWindowRomanizationFontWeight)
            }
            .disabled(!settings.showRomanization)
            SettingsControlCell(icon: "bold", title: L10n.t("译文粗细"), help: L10n.t("「跟随正文」时比正文细一档")) {
                lyricsWindowSubLineWeightPicker($settings.lyricsWindowTranslationFontWeight)
            }
            .disabled(!settings.showTranslation)
        }
    }

    /// 完整尺寸「颜色」里读音、译文各自的颜色:跟随正文,或自定义(旁边露出取色器)。只有完整尺寸有。
    @ViewBuilder
    private var lyricsWindowSubLineColorTiles: some View {
        SettingsTileGrid {
            SettingsControlCell(icon: "textformat.alt", title: L10n.t("读音颜色")) {
                SubLineColorPicker(hex: $settings.lyricsWindowRomanizationColorHex) { lyricsWindowSubLineSeedHex }
            }
            .disabled(!settings.showRomanization)
            SettingsControlCell(icon: "text.bubble", title: L10n.t("译文颜色")) {
                SubLineColorPicker(hex: $settings.lyricsWindowTranslationColorHex) { lyricsWindowSubLineSeedHex }
            }
            .disabled(!settings.showTranslation)
        }
    }

    /// 读音 / 译文的粗细:「跟随正文」(存空串)或六档之一(存 `OverlayFontWeight` 的原始值)。
    private func lyricsWindowSubLineWeightPicker(_ stored: Binding<String>) -> some View {
        SettingsGlassMenuPicker(
            selection: Binding<OverlayFontWeight?>(
                get: { OverlayFontWeight(rawValue: stored.wrappedValue) },
                set: { stored.wrappedValue = $0?.rawValue ?? "" }),
            options: [nil] + OverlayFontWeight.allCases.map { Optional($0) },
            label: { $0?.displayName ?? L10n.t("跟随正文") },
            compact: true)
    }

    /// 读音 / 译文跟随正文时此刻的颜色(按完整尺寸的文字颜色档;「自动」档背景跟随封面时按白字算)。
    private var lyricsWindowSubLineSeedHex: String {
        let tone = settings.lyricsWindowTextColorMode.tone(hasArtworkBackground: settings.lyricsWindowBackgroundMode == .artwork)
        let color: NSColor
        switch LyricsWindowSubLineStyle.followColor(tone) {
        case let .white(opacity): color = NSColor.white.withAlphaComponent(opacity)
        case .systemSecondary:
            var resolved = NSColor.secondaryLabelColor
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                resolved = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? resolved
            }
            color = resolved
        case let .black(opacity): color = NSColor.black.withAlphaComponent(opacity)
        case let .textColor(opacity):
            let text = NSColor(hexStringWithAlpha: settings.lyricsWindowTextColorHex) ?? .white
            color = text.withAlphaComponent(text.alphaComponent * opacity)
        case let .fixed(rgba): color = rgba.nsColor
        }
        return color.hexStringWithAlpha
    }

    /// 迷你顶部那一行的某一样勾没勾。
    private func miniHeaderFieldBinding(_ field: LyricsWindowMiniHeaderFields) -> Binding<Bool> {
        Binding(
            get: { settings.lyricsWindowMiniHeaderFields.contains(field) },
            set: { on in
                var v = settings.lyricsWindowMiniHeaderFields
                if on { v.insert(field) } else { v.remove(field) }
                settings.lyricsWindowMiniHeaderFields = v
            })
    }


    /// 每一段开头那张"这个形态开不开"的卡。
    ///
    /// 放在这一段的最上面,而不是集中成一张总开关卡:"开启 → 立刻在下面调它的样子"是一条直线,
    /// 集中的话要开某个形态得先退回总览、开完再切回来,来回两次。
    ///
    /// 关着的时候这一段也不会是空白 —— 这张卡本身就是内容,不需要另给"还没开启"的占位提示。
    private func modeToggleCard(
        icon: String, title: String, subtitle: String? = nil, isOn: Binding<Bool>
    ) -> some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: icon, title: title, subtitle: subtitle) {
                SettingsSwitch(isOn: Binding(
                    get: { isOn.wrappedValue },
                    set: { newValue in
                        // withAnimation 包在"改状态"这一处,理由见 Animation.settingsCardReveal
                        withAnimation(.settingsCardReveal) { isOn.wrappedValue = newValue }
                    }
                ))
            }
        }
    }


    // 「桌面悬浮歌词」那一整套配置卡(配色 / 我的配色主题 / 文字 / 窗口 / 恢复)不在这个文件里:
    //   - 五张卡的内容在 OverlayAllSettingsDrawer —— 默认折叠的「全部设置」抽屉。高频项已经被
    //     编辑台和工具栏浮层接管,剩下的职责只有"全量兜底通路",没有理由常年占着两屏;
    //   - 「窗口」卡里那三个行为项在编辑台工具栏第二行的「行为」浮层。
    // 行本体分别在 OverlayStyleSettingsRows.swift 和 OverlayBehaviorSettingsRows.swift,那也是
    // 编辑台几个浮层用的同一份。别在这里重新长出一张同名的卡:这一段有工具栏浮层和抽屉两个
    // 宿主,多一份实现就多两处会漂的地方(理由见那两个文件顶部)。

    // 「灵动岛歌词」那张配置卡(风格 / 宽度 / 显示在哪块屏幕)在编辑台(NotchEditorStage.swift,浮层里的行在 NotchSettingsRows.swift)——
    // 前两项在编辑台工具栏的两个浮层和舞台里那条宽度调整条,屏幕那一项在「屏幕」浮层。别在
    // 这里重新长出一张同名的卡:那一段只有编辑台一个宿主,多一份实现就多一处会漂的地方。

    // 「菜单栏歌词」的配置项在 UI/MenuBarEditorStage.swift —— 编辑台工具栏四个浮层(布局 / 配色 / 字体 /
    // 行为),最大宽度在预览框里那条常驻宽度条,「全部设置」抽屉(MenuBarAllSettingsDrawer)兜底。别在这里
    // 重新长出一张同名的卡:那一段只有编辑台一个宿主,多一份实现就多一处会漂的地方。
}

// MARK: - 灵动岛「歌词行 / 展开态 / 行为」三组内容开关(唯一数据源 + 三个分组视图)

/// 灵动岛几个纯布尔"设一次就不动"的内容开关的唯一一份**数据**:图标 / 标题 /
/// 帮助文案 / Binding 只在这里定义一次。渲染它们的是下面三个**分组视图**
/// (`NotchLyricRowSettingsRows` / `NotchExpandedSettingsRows` / `NotchBehaviorSettingsRows`),
/// 工具栏第二行三个浮层和「全部设置」抽屉的三个组各调**同一份**分组视图 —— 两个宿主的内容在
/// 结构上就是一份,不靠"两处 `items` 数组必须逐字相同"这种靠人守的约定。
///
/// **分组按卡片解剖走**:
///   - 「歌词行」= 歌词行本身的一切:显不显示 → 对齐方式 → 副行(展开时预览下一句)→ 卡拉OK效果
///     → 行末封面(封面位置);
///   - 「展开态」= 只有 hover 展开才有的东西:控制区(播放控制 / 歌词校准)+ 快捷操作(头部右侧
///     四颗键)+ 曲目信息头部(封面 / 歌名 / 歌手 / 专辑,四项归在一个「曲目信息」标题行下面);
///   - 「行为」= 什么时候缩、什么时候藏:暂停时收起 + 两项自动隐藏(`AutoHideSettingsRows`)。
///
/// 「展开时预览下一句」(`.expandedNextLine`)归「歌词行」不归「展开态」:它在用户眼里是
/// "第二行歌词"(预览卡可点区域就是按这个划的,见 `NotchEditorStage.cardHotspots`),而且跟
/// 「副行 · 下一句」讲的是同一件事。`AppSettings` 的键名仍是 `notchExpanded*`(持久化格式,
/// 不随 UI 挪动迁移)。
///
/// 「显示音浪」**不在这个枚举里**:它带一个从属的"贴靠的一侧",宿主是左右耳浮层顶部那行开关
/// (`NotchEarSettingsRows`,`NotchSettingsRows.swift`),不要顺手挪进来。
enum NotchBehaviorItem: String, CaseIterable, Identifiable {
    case showLyrics
    /// 歌词行要不要按逐字时间轴填色(灵动岛这一份见 AppSettings.notchLyricsKaraoke)。
    /// 归「歌词行」:它讲的是这一行**怎么画**。
    case karaoke
    case collapseWhenPaused
    /// 开启后，灵动岛所在屏幕有全屏应用时隐藏整张卡片(`AppSettings.notchHideInFullScreen`)。归「行为」。
    case hideInFullScreen
    /// 锁屏时把灵动岛摆到锁屏之上(`AppSettings.notchShowOnLockScreen`)。归「行为」。
    case showOnLockScreen
    /// 收听里程碑(`AppSettings.notchListenMilestones`)。归「行为」。
    case listenMilestones
    /// 换歌时显示歌名(`AppSettings.notchShowsTrackDrop`)。归「行为」。耳朵里的封面那一翻一直开,不在这里管。
    case trackDrop
    /// 触控板手势(`AppSettings.notchGestures`)。归「行为」。
    case gestures
    /// 按音量键时提示(`AppSettings.notchVolumeBannerForVolumeKeys`)。归「行为」的提示那一组。
    case volumeKeyBanner
    /// 悬浮淡化(`AppSettings.notchFadeLyricRowOnHover`)。归「歌词行」。
    case lyricRowFade
    case lyricRowArtwork
    case expandedNextLine
    case expandedShowsControls
    case expandedShowsLyricsOffset
    /// 展开态头部右侧那排快捷操作画不画;放哪几颗在下面的编辑区(`NotchQuickActionsEditor`)。
    case expandedShowsQuickActions
    case expandedShowsArtwork
    case expandedShowsTrackTitle
    case expandedShowsArtist
    case expandedShowsAlbum

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .showLyrics: return "text.alignleft"
        case .karaoke: return "sparkles"
        case .collapseWhenPaused: return "arrow.down.right.and.arrow.up.left"
        case .hideInFullScreen: return "arrow.up.left.and.arrow.down.right"
        case .showOnLockScreen: return "lock.display"
        case .listenMilestones: return "trophy"
        case .trackDrop: return "rectangle.topthird.inset.filled"
        case .gestures: return "hand.draw"
        case .volumeKeyBanner: return "speaker.wave.2"
        case .lyricRowFade: return "cursorarrow.motionlines"
        case .lyricRowArtwork: return "photo"
        case .expandedNextLine: return "text.bubble"
        case .expandedShowsControls: return "playpause.fill"
        case .expandedShowsLyricsOffset: return "timer"
        case .expandedShowsQuickActions: return "ellipsis.circle"
        case .expandedShowsArtwork: return "photo"
        case .expandedShowsTrackTitle: return "textformat"
        case .expandedShowsArtist: return "music.mic"
        case .expandedShowsAlbum: return "opticaldisc"
        }
    }

    var title: String {
        switch self {
        case .showLyrics: return L10n.t("歌词放在")
        case .karaoke: return L10n.t("卡拉OK效果")
        case .collapseWhenPaused: return L10n.t("暂停时收起")
        case .hideInFullScreen: return L10n.t("全屏时隐藏")
        case .showOnLockScreen: return L10n.t("锁屏时显示")
        case .listenMilestones: return L10n.t("收听里程碑")
        case .trackDrop: return L10n.t("换歌时显示歌名")
        case .gestures: return L10n.t("触控板手势")
        case .volumeKeyBanner: return L10n.t("按音量键时提示")
        case .lyricRowFade: return L10n.t("悬停时淡化")
        case .lyricRowArtwork: return L10n.t("显示封面")
        // 标题里要把"只在展开时"说出来,否则跟上一行「副行 · 下一句」读起来像同一个开关的两种写法。
        case .expandedNextLine: return L10n.t("展开时预览下一句")
        case .expandedShowsControls: return L10n.t("显示播放控制")
        case .expandedShowsLyricsOffset: return L10n.t("显示歌词偏移")
        case .expandedShowsQuickActions: return L10n.t("快捷操作")
        // 曲目信息头部的四项挂在「曲目信息」标题行下面(`NotchExpandedSettingsRows`),标题是
        // 光秃秃的名词 —— 复用耳朵模块那四个词条,不另造"显示封面 / 显示歌名…":那样会跟
        // 「歌词行」浮层里另一枚封面的开关同名「显示封面」,分不清是哪一枚。
        case .expandedShowsArtwork: return NotchEarModule.artwork.displayName
        case .expandedShowsTrackTitle: return NotchEarModule.title.displayName
        case .expandedShowsArtist: return NotchEarModule.artist.displayName
        case .expandedShowsAlbum: return NotchEarModule.album.displayName
        }
    }

    /// 带帮助气泡的项;其余返回 nil,宿主据此决定要不要传 `help:` 参数。
    var help: String? {
        switch self {
        case .expandedNextLine: return L10n.t("展开时在进度条上方显示下一句要唱的歌词")
        case .karaoke: return L10n.t("逐字歌词随演唱逐字高亮；无逐字数据的歌曲整行高亮")
        case .hideInFullScreen: return L10n.t("灵动岛所在屏幕有 App 全屏时隐藏")
        case .showOnLockScreen: return L10n.t("锁屏后灵动岛仍显示歌曲和歌词，旁人也能看到")
        case .listenMilestones:
            return L10n.t("单曲收听达到 100、1,000… 次，或累计收听达到 1,000、5,000… 次时，灵动岛展开庆祝。需连接 Last.fm 或 ListenBrainz")
        case .trackDrop:
            return L10n.t("切歌时新歌名从刘海下方滑出，数秒后收回")
        case .gestures:
            return L10n.t("指针停在灵动岛上时，双指左右滑动切歌，上下滑动调节音量")
        case .volumeKeyBanner:
            return L10n.t("关闭后只在灵动岛上滑动调节音量时显示音量提示，键盘音量键等只显示系统自带的提示")
        case .lyricRowFade:
            return L10n.t("指针在歌词行上时不展开，歌词行淡化，点按穿透到下层窗口")
        case .expandedShowsQuickActions:
            return L10n.t("展开时在曲目信息右侧显示喜欢、搜索歌词、设置等按钮")
        default: return nil
        }
    }

    @MainActor
    var binding: Binding<Bool> {
        let settings = AppSettings.shared
        switch self {
        case .showLyrics:
            return Binding(get: { settings.notchShowLyrics }, set: { settings.notchShowLyrics = $0 })
        case .karaoke:
            return Binding(get: { settings.notchLyricsKaraoke }, set: { settings.notchLyricsKaraoke = $0 })
        case .collapseWhenPaused:
            return Binding(get: { settings.notchCollapsesWhenPaused },
                            set: { settings.notchCollapsesWhenPaused = $0 })
        case .hideInFullScreen:
            return Binding(get: { settings.notchHideInFullScreen },
                            set: { settings.notchHideInFullScreen = $0 })
        case .showOnLockScreen:
            return Binding(get: { settings.notchShowOnLockScreen },
                            set: { settings.notchShowOnLockScreen = $0 })
        case .listenMilestones:
            return Binding(get: { settings.notchListenMilestones },
                            set: { settings.notchListenMilestones = $0 })
        case .trackDrop:
            return Binding(get: { settings.notchShowsTrackDrop },
                            set: { settings.notchShowsTrackDrop = $0 })
        case .gestures:
            return Binding(get: { settings.notchGestures }, set: { settings.notchGestures = $0 })
        case .volumeKeyBanner:
            return Binding(get: { settings.notchVolumeBannerForVolumeKeys },
                            set: { settings.notchVolumeBannerForVolumeKeys = $0 })
        case .lyricRowFade:
            return Binding(get: { settings.notchFadeLyricRowOnHover }, set: { settings.notchFadeLyricRowOnHover = $0 })
        case .lyricRowArtwork:
            return Binding(get: { settings.notchLyricRowShowsArtwork },
                            set: { settings.notchLyricRowShowsArtwork = $0 })
        case .expandedNextLine:
            return Binding(get: { settings.notchExpandedShowsNextLine },
                            set: { settings.notchExpandedShowsNextLine = $0 })
        case .expandedShowsControls:
            return Binding(get: { settings.notchExpandedShowsControls },
                            set: { settings.notchExpandedShowsControls = $0 })
        case .expandedShowsLyricsOffset:
            return Binding(get: { settings.notchExpandedShowsLyricsOffset },
                            set: { settings.notchExpandedShowsLyricsOffset = $0 })
        case .expandedShowsQuickActions:
            return Binding(get: { settings.notchExpandedShowsQuickActions },
                            set: { settings.notchExpandedShowsQuickActions = $0 })
        case .expandedShowsArtwork:
            return Binding(get: { settings.notchExpandedShowsArtwork },
                            set: { settings.notchExpandedShowsArtwork = $0 })
        case .expandedShowsTrackTitle:
            return Binding(get: { settings.notchExpandedShowsTrackTitle },
                            set: { settings.notchExpandedShowsTrackTitle = $0 })
        case .expandedShowsArtist:
            return Binding(get: { settings.notchExpandedShowsArtist },
                            set: { settings.notchExpandedShowsArtist = $0 })
        case .expandedShowsAlbum:
            return Binding(get: { settings.notchExpandedShowsAlbum },
                            set: { settings.notchExpandedShowsAlbum = $0 })
        }
    }
}

/// 一个 `NotchBehaviorItem` 的标准渲染:图标 + 标题(+ ⓘ)+ 开关。三个分组视图都用它,不各抄一份
/// `SettingsRow` + `Toggle` 的样板。
///
/// `@ObservedObject` 是**必需**的,不是照抄的样板:`item.binding` 是手搓的 `Binding(get:set:)`,
/// 写入不经过任何能让 SwiftUI 失效的通道,而这个视图的存储属性只有一个 POD 的 `item` —— 宿主刷新
/// 时 SwiftUI 判等相等,就跳过它的 body 不再求值,开关于是画着陈旧值:点一次真值确实翻了、圆钮却
/// 不动;再点真值照样翻、圆钮还是不动,要切页把这个视图整个重建才会刷回真值。没有子项联动的那几项
/// (卡拉OK效果 / 显示封面)因此点下去一点反馈都没有,用户读到的就是"点不动"。
/// 同 `AutoHideSettingsRows`。
@MainActor
private struct NotchBehaviorToggleRow: View {
    let item: NotchBehaviorItem
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(icon: item.icon, title: item.title, help: item.help) {
            SettingsSwitch(isOn: item.binding)
        }
    }
}

/// 灵动岛一个开关的小块版本(放进 `SettingsTileGrid`)。
@MainActor
private struct NotchBehaviorToggleTile: View {
    let item: NotchBehaviorItem
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsToggleTile(icon: item.icon, title: item.title, help: item.help, isOn: item.binding)
    }
}

/// 「收听里程碑」的小块版本:开关左边带「试用」。
@MainActor
private struct NotchListenMilestonesTile: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let item = NotchBehaviorItem.listenMilestones
        SettingsToggleTile(icon: item.icon, title: item.title, help: item.help, isOn: item.binding) {
            Button(L10n.t("试用")) { ListenMilestoneCenter.shared.preview() }
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .disabled(!settings.notchOverlayEnabled || !settings.notchListenMilestones)
        }
    }
}

/// 「收听里程碑」那一行:开关旁边一颗「试一下」,在真灵动岛上摆一次报喜(`ListenMilestoneCenter.preview`)。
/// 灵动岛关着、或这一项关着时按钮灰掉 —— 没有灵动岛可摆。`@ObservedObject` 必需,理由同 `NotchBehaviorToggleRow`。
@MainActor
private struct NotchListenMilestonesRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let item = NotchBehaviorItem.listenMilestones
        SettingsRow(icon: item.icon, title: item.title, help: item.help) {
            HStack(spacing: 8) {
                Button(L10n.t("试用")) { ListenMilestoneCenter.shared.preview() }
                    .controlSize(.small)
                    .disabled(!settings.notchOverlayEnabled || !settings.notchListenMilestones)
                SettingsSwitch(isOn: item.binding)
            }
        }
    }
}

/// 同上,但画成**从属子行**(`SettingsSubRow`:左边一条淡竖线、标题缩进到主行标题那一列)——
/// 「曲目信息」下面的四项和「副行」下面的「展开时预览下一句」用它。
/// `@ObservedObject` 同样必需,理由见 `NotchBehaviorToggleRow`。
@MainActor
private struct NotchBehaviorToggleSubRow: View {
    let item: NotchBehaviorItem
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsSubRow(title: item.title, help: item.help) {
            SettingsSwitch(isOn: item.binding)
        }
    }
}

/// 「封面位置」那一行(左/右两选一),从属于 `.lyricRowArtwork`,只在它开着时出现。
@MainActor
private struct NotchLyricRowArtworkPositionRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsSubRow(title: L10n.t("封面位置")) {
            SettingsPillSegmentedControl(selection: $settings.notchLyricRowArtworkPosition,
                                         options: NotchLyricRowArtworkPosition.allCases,
                                         label: \.displayName)
        }
    }
}

/// 「对齐方式」那一行 —— 装得下的短句在歌词行里靠哪边。
///
/// 跟菜单栏那个同名设置**共用**枚举(`LyricsRestingAlignment`)和分段控件
/// (`UI/LyricsAlignmentSegmentedControl.swift`)—— 两边的选项、语义、标签逐字相同,
/// 而那个控件是手搓的(不用系统 segmented picker,理由见它的头注),不该有第三份。
///
/// 用 `SettingsRow(icon:)` 而不是 `SettingsSubRow`:它是歌词行的一个**顶层**设置项,
/// 不从属于上面任何一个开关(跟「封面位置」不一样,那个确实是「显示封面」的子项)。
/// `MenuBarWidthModeRow` / `MenuBarColorRows` 同此。
///
/// 图标跟菜单栏那一行用同一个 `text.alignleft` —— 同一件事在两个展示面上该长一样。
/// 四档放不下一行时折到标题下面(同一组「歌词颜色」那一行),不然德语、俄语的标题被挤成一个字(06 章决策 120)。
@MainActor
private struct NotchLyricsAlignmentRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "text.alignleft",
            title: L10n.t("对齐方式"),
            // 「自动」那一档按什么走也写在这条 help 里(菜单栏那一行用的是另一条词条)。
            help: L10n.t("仅作用于能完整显示的句子；「自动」按对唱声部对齐，合唱居中，无对唱信息时靠左"),
            trailingWrapsBelow: true
        ) {
            LyricsAlignmentSegmentedControl(selection: $settings.notchLyricsAlignment,
                                            options: LyricsRestingAlignment.notchOptions)
        }
    }
}

/// 「歌词颜色」那一行:跟随强调色(歌名、音浪、进度线同一个颜色)、自定义色或流动彩虹(`NotchLyricsColor`)。只管歌词字:
/// 主行、副行、展开时的「下一句」;展开时的多行歌词列表只跟自定义。选了自定义时档位右边露出取色器(同触控栏「文字颜色」)。
@MainActor
private struct NotchLyricsColorRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(icon: "paintpalette", title: L10n.t("歌词颜色"), trailingWrapsBelow: true) {
            HStack(spacing: 8) {
                SettingsGlassTabPicker(
                    selection: $settings.notchLyricsColor,
                    options: NotchLyricsColor.allCases,
                    label: \.displayName,
                    compact: true
                )
                .fixedSize()
                if settings.notchLyricsColor == .custom {
                    AppColorPicker(selection: Binding(
                        get: {
                            let c = NotchLyricsColor.customRGB(hex: settings.notchLyricsColorHex)
                            return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
                        },
                        set: { settings.notchLyricsColorHex = $0.hexStringWithAlpha }
                    ), supportsOpacity: false)
                }
            }
        }
    }
}

extension NotchLyricsColor {
    var displayName: String {
        switch self {
        case .accent: return L10n.t("跟随强调色")
        case .custom: return L10n.t("自定义")
        case .rainbow: return L10n.t("彩虹")
        }
    }
}

/// 「副行」那一行:主歌词下方显示什么,四选一(不显示 / 下一句 / 译文 / 罗马音),
/// 默认「下一句」。开着副行时歌词行的高度下限是放得下两行(`NotchLyricRowMetrics.effectiveRowHeight`),
/// 默认高度就停在这个下限上;关掉又矮回一行的高度。跟「对齐方式」一样是歌词行自己的**顶层**
/// 设置项(`SettingsRow`,不是从属的 `SettingsSubRow`),顺序紧跟「对齐方式」。
///
/// 控件用玻璃下拉(`SettingsGlassMenuPicker`)而不是分段控件:四个英文标签(Nothing / Next Line /
/// Translation / Romanization)在 420pt 的浮层里放不下(同悬浮歌词「粗细」那一行选下拉的理由);
/// 也不用「风格」浮层那种单选列表 —— 这个浮层已经有五行,再加一头四行会撑到要滚。
/// 选的是值(带勾),不是 `Menu` + `Toggle` 条目。
@MainActor
private struct LyricSecondaryLineRow: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRow(
            icon: "text.append",
            title: L10n.t("副行"),
            help: L10n.t("在主歌词下方增加一行。译文和读音对应当前句，「下一句」显示即将演唱的歌词，选择后展开区不再重复显示下一句预览。空间不足时歌词行自动增高")
        ) {
            SettingsGlassMenuPicker(
                selection: $settings.notchSecondaryLine,
                options: LyricSecondaryLine.allCases,
                label: \.displayName,
                compact: true
            )
        }
    }
}

/// 「高度」那一行:歌词行的高度,平时和展开时同高,上限见 `NotchLyricRowMetrics.rowHeight`,默认刚好放得下文字。
/// 滑杆下界跟着字号和副行现算(`AppSettings.notchLyricRowHeightRange`);设定值低于下界时,滑杆和读数都按实际画出来的
/// 高度显示(同宽度滑杆「实际宽度 = max(设定值, 耳朵下限)」的口径)。拖动写回走 `setNotchLyricRowHeight(fromSlider:)`:
/// 拖到最底存成「刚好放得下」,之后开关副行仍跟着最小值走。控件照「字体」组「字号」那一行:`SteppedSlider` 150 + 读数 46。
@MainActor
private struct NotchLyricRowHeightRow: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 拖动中节流提交(`SliderCommitThrottle`):行高一变,主窗口和每个镜像都重排一次几何。
    @State private var heightThrottle = SliderCommitThrottle()

    var body: some View {
        SettingsRow(
            icon: "arrow.up.and.down",
            title: L10n.t("高度"),
            help: L10n.t("歌词行的高度，常态与展开时相同。默认恰好容纳文字（开启副行时更高），可调高")
        ) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { heightThrottle.value(or: Double(settings.notchEffectiveLyricRowHeight)) },
                    set: { heightThrottle.update($0, commit: { settings.setNotchLyricRowHeight(fromSlider: $0) }) }
                ), in: settings.notchLyricRowHeightRange, step: 1,
                   onEditingChanged: { heightThrottle.editingChanged($0, commit: { settings.setNotchLyricRowHeight(fromSlider: $0) }) })
                    .frame(width: 150)
                StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(heightThrottle.value(or: Double(settings.notchEffectiveLyricRowHeight))))"),
                              widest: StableReadout.points(settings.notchLyricRowHeightRange.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 「歌词行」组 —— 工具栏「歌词行」浮层(`NotchLyricRowPopover`)与「全部设置」抽屉
/// `lyricRowGroup` 调的是这同一份。
///
/// 顺序:歌词放在 →(对齐方式 → 副行 → 展开时预览下一句 → 高度)→ 卡拉OK效果 → 显示封面(→ 封面位置)。
/// 先把歌词这一格自己的事说完(放在哪、怎么对齐、下面加哪一行、多高、怎么填色),再说行末那枚封面。
/// 「高度」紧跟「副行」:它的下限跟着副行开没开走,挨着放才看得出为什么拖不下去。
///
/// **每一行在任一态(平时或展开)看得见才出现**(不是禁用),判据是 `NotchLyricLookReach`,跟预设判等比不比这一项同一份:
/// 展开时总有多行歌词或展开那份歌词行在画,所以选「不显示」也照样有卡拉OK、对齐方式、歌词颜色、副行;无译文时、歌词行封面
/// 跟着「画着某一份歌词行」;悬停时淡化、高度只管稳态下方那一行;「耳朵里对齐」跟着有没有耳朵放歌词类模块。
///
/// 「展开时预览下一句」从属于「副行」(`SettingsSubRow`):副行选了「下一句」时稳态就常显下一句,
/// 展开再画一行是重复,这颗开关翻了也没有效果 —— 没有意义的开关不显示(判据只有 Core 一份
/// `LyricSecondaryLine.hidesExpandedNextLinePreview`,跟真窗口 / 编辑台画不画那行同源)。开着「多行歌词」时同理不显示:
/// 展开时那一行让给了列表。工具栏「歌词行」按钮的摘要按同样的判据决定列不列它(`NotchEditorStage.lyricRowSummary`)。
///
/// `@ObservedObject` 不是样板:浮层宿主 `NotchLyricRowPopover` 自己不观察 `AppSettings`,
/// 这里的条件显隐要靠它自己刷新。
@MainActor
struct NotchLyricRowSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.settingsInPopover) private var inPopover

    // 最上面一行「歌词放在」四档,下面只露出任一态看得见的设置;开关排成两列小块(卡拉OK / 封面 / 悬浮淡化 / 预览下一句),
    // 其余带下拉、分段、滑杆的行一框(字体在「字体」组,同样管耳朵)。见 05 章决策 158、172、184。
    var body: some View {
        let reach = settings.notchLyricLookReach
        let showsSize = reach.steadyRow || (reach.anyLyricRow && settings.notchLyricRowShowsArtwork)
        SettingsRowGroupStack {
            SettingsRowGroup {
                NotchLyricsLocationRow()
            }
            SettingsTileGrid {
                NotchBehaviorToggleTile(item: .karaoke)
                if reach.anyLyricRow {
                    NotchBehaviorToggleTile(item: .lyricRowArtwork)
                }
                if reach.steadyRow {
                    NotchBehaviorToggleTile(item: .lyricRowFade)
                }
                if !settings.notchSecondaryLine.hidesExpandedNextLinePreview, !settings.notchExpandedLyricList {
                    NotchBehaviorToggleTile(item: .expandedNextLine)
                }
            }
            if inPopover {
                SettingsRowGroup { VStack(spacing: 0) { lookRows(reach) } }
                SettingsRowGroup { VStack(spacing: 0) { secondaryRows(reach) } }
                if showsSize {
                    SettingsRowGroup { VStack(spacing: 0) { sizeRows(reach) } }
                }
            } else {
                SettingsRowGroup {
                    VStack(spacing: 0) {
                        lookRows(reach)
                        CardDivider()
                        secondaryRows(reach)
                        if showsSize {
                            CardDivider()
                            sizeRows(reach)
                        }
                    }
                }
            }
        }
    }

    // 对齐和颜色、副行、高度和封面:浮层里各一框,一列放不下时可以排到不同列(`SettingsRowGroupStack` 分列,14 章决策 248);
    // 抽屉里仍是一框。
    /// 「对齐方式」管歌词行、顶行和展开时的歌词,一直在;「耳朵里对齐」只在有耳朵放歌词类模块时跟在后面。
    @ViewBuilder private func lookRows(_ reach: NotchLyricLookReach) -> some View {
        NotchLyricsAlignmentRow()
        if reach.earAlignment {
            CardDivider()
            NotchEarLyricsAlignmentRow()
        }
        CardDivider()
        NotchLyricsColorRow()
    }

    @ViewBuilder private func secondaryRows(_ reach: NotchLyricLookReach) -> some View {
        LyricSecondaryLineRow()
        // 只有译文 / 读音会整首没有(05 章决策 148);只剩多行列表时这句没有译文就空着,用不上它。
        if reach.showsSecondaryFallback(settings.notchSecondaryLine) {
            CardDivider()
            LyricSecondaryFallbackRow(secondary: settings.notchSecondaryLine,
                                      selection: $settings.notchSecondaryFallback)
        }
    }

    @ViewBuilder private func sizeRows(_ reach: NotchLyricLookReach) -> some View {
        if reach.steadyRow {
            NotchLyricRowHeightRow()
        }
        if reach.anyLyricRow, settings.notchLyricRowShowsArtwork {
            if reach.steadyRow { CardDivider() }
            NotchLyricRowArtworkPositionRow()
        }
    }
}

/// 「字体」组 —— 工具栏第二行「字体」浮层(`NotchFontPopover`)与「全部设置」抽屉的「字体」组
/// 调的是这同一份。三行照搬悬浮歌词「字体」浮层的三行(`OverlayTypeSettingsRows`):同一个
/// `FontFamilyPicker`、同一个六档粗细下拉、同一根 `SteppedSlider`,只是绑到灵动岛自己的三个键。
/// 控件形态的理由(下拉不用分段、`.fixedSize()` 不能省、`SteppedSlider` 不画刻度点、相等守卫)
/// 都写在那边,这里不复述。
///
/// 大字档同步放大副行。字号范围与菜单栏面板共用 NotchLyricRowMetrics。
@MainActor
struct NotchFontSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.settingsInPopover) private var inPopover
    /// 拖动中节流提交(`SliderCommitThrottle`),同悬浮歌词「字号」。
    @State private var fontSizeThrottle = SliderCommitThrottle()

    /// 相等守卫,理由同悬浮歌词「字号」那根:等值赋值会白白广播 + 重算三个派生字体。
    private func commitFontSize(_ value: Double) {
        guard value != settings.notchFontSize else { return }
        settings.notchFontSize = value
    }

    private var sizeRange: ClosedRange<Double> {
        Double(NotchLyricRowMetrics.mainFontSizeRange.lowerBound)...Double(NotchLyricRowMetrics.mainFontSizeRange.upperBound)
    }

    // 浮层里字号单独一框,一列放不下时可以排到别的列(`SettingsRowGroupStack` 分列,14 章决策 248);抽屉里一框。
    var body: some View {
        if inPopover {
            SettingsRowGroupStack {
                SettingsRowGroup { VStack(spacing: 0) { familyRows } }
                SettingsRowGroup { sizeRow }
            }
        } else {
            SettingsRowGroup {
                VStack(spacing: 0) {
                    familyRows
                    CardDivider()
                    sizeRow
                }
            }
        }
    }

    @ViewBuilder private var familyRows: some View {
        SettingsRow(icon: "character", title: L10n.t("字体")) {
            FontFamilyPicker(selection: $settings.notchFontFamilyName)
        }
        CardDivider()
        SettingsRow(
            icon: "bold",
            title: L10n.t("粗细"),
            help: L10n.t("主行的字重；副行和展开时的下一句预览比主行细一档")
        ) {
            SettingsGlassMenuPicker(
                selection: $settings.notchFontWeight,
                options: OverlayFontWeight.allCases,
                label: \.displayName,
                compact: true
            )
        }
    }

    @ViewBuilder private var sizeRow: some View {
        SettingsRow(icon: "textformat.size", title: L10n.t("字号")) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { fontSizeThrottle.value(or: settings.notchFontSize) },
                    set: { fontSizeThrottle.update($0, commit: commitFontSize) }
                ), in: sizeRange, step: 1,
                   onEditingChanged: { fontSizeThrottle.editingChanged($0, commit: commitFontSize) })
                    .frame(width: 150)
                // 报实际画字用的字号:存的是原值、画的时候才夹(手改 / 旧版写下的越界值)。
                StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(NotchLyricRowMetrics.clampedMainFontSize(CGFloat(fontSizeThrottle.value(or: settings.notchFontSize)))))"),
                              widest: StableReadout.points(sizeRange.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 「展开态」组 —— 工具栏「展开态」浮层(`NotchExpandedPopover`)与抽屉 `expandedGroup` 同一份。
///
/// 两组小块(三列 / 四列):先是控制区的两颗(显示播放控制 / 显示歌词校准)加「快捷操作」(头部右侧那排键的
/// 总开关;开着时下面跟一块按钮编辑区 `NotchQuickActionsEditor`),另一组以「曲目信息」为组名(纯说明,没有控件)带四个从属子行
/// (封面 / 歌名 / 歌手 / 专辑)。分成两截是因为它们本来就是不同的东西 —— 平铺成一列开关的话,
/// 这里的「显示封面」会跟「歌词行」浮层那枚同名的项混在一起。
///
/// 「曲目信息」**没有总开关**:头部画不画 = 四项里任一开着(四项全关整块不占地方,见 05 章
/// 「展开区」节),再加一个总开关等于第五个状态来源,"总开关开着、四项全关、什么都没显示"这种
/// 组合说不清楚。标题行只负责把四项圈成一组。
@MainActor
struct NotchExpandedSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared

    private func actionVisible(_ action: NotchQuickAction) -> Binding<Bool> {
        Binding(get: { settings.notchQuickSlots.placed.contains(action) },
                set: { settings.notchQuickSlots = settings.notchQuickSlots.setting(action, visible: $0) })
    }

    var body: some View {
        SettingsRowGroupStack {
            NotchQuickActionsEditor()
            SettingsTileGrid(columns: 3) {
                SettingsToggleTile(icon: "rectangle.topthird.inset.filled", title: L10n.t("合并到顶行"),
                                   isOn: $settings.notchInlineHeader)
                SettingsToggleTile(icon: NotchQuickAction.toggleLyrics.symbolName, title: L10n.t("隐藏歌词按钮"),
                                   isOn: actionVisible(.toggleLyrics))
                    .disabled(!settings.notchExpandedShowsQuickActions)
                SettingsToggleTile(icon: NotchQuickAction.close.symbolName, title: L10n.t("关闭灵动岛按钮"),
                                   isOn: actionVisible(.close))
                    .disabled(!settings.notchExpandedShowsQuickActions)
            }
            SettingsTileGrid(columns: 3) {
                NotchBehaviorToggleTile(item: .expandedShowsControls)
                NotchBehaviorToggleTile(item: .expandedShowsLyricsOffset)
                NotchBehaviorToggleTile(item: .expandedShowsQuickActions)
            }
            SettingsTileGrid(title: L10n.t("曲目信息"),
                               help: L10n.t("展开时显示在歌词行上方；全部关闭时不占空间"),
                               columns: 4) {
                NotchBehaviorToggleTile(item: .expandedShowsArtwork)
                NotchBehaviorToggleTile(item: .expandedShowsTrackTitle)
                NotchBehaviorToggleTile(item: .expandedShowsArtist)
                NotchBehaviorToggleTile(item: .expandedShowsAlbum)
            }
            NotchExpandedLyricListRows()
        }
    }
}

/// 「多行歌词」+ 从属的「行数」(只在开着时出现)。展开时歌词那一格换成多行列表(`NotchExpandedLyricList`);
/// 开着时「歌词行」组里的「展开时预览下一句」不显示(列表里本来就有下一句)。
/// `@ObservedObject` 必需:子行的显隐要跟着开关刷新,宿主浮层不观察 `AppSettings`。
@MainActor
private struct NotchExpandedLyricListRows: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        SettingsRowGroup {
            VStack(spacing: 0) {
                SettingsRow(icon: "text.justify.left", title: L10n.t("多行歌词"),
                            help: L10n.t("展开时显示多行歌词，当前句逐字高亮")) {
                    SettingsSwitch(isOn: $settings.notchExpandedLyricList)
                }
                if settings.notchExpandedLyricList {
                    CardDivider()
                    SettingsSubRow(title: L10n.t("行数")) {
                        SettingsGlassTabPicker(selection: $settings.notchExpandedLyricListLines,
                                               options: NotchExpandedMetrics.lyricListLineCounts,
                                               label: { "\($0)" }, compact: true)
                    }
                }
            }
        }
    }
}

/// 「行为」组 —— 工具栏「行为」浮层(`NotchBehaviorPopover`)与抽屉 `behaviorGroup` 同一份:
/// 最上面「显示在」(屏幕,`NotchScreenSettingsRows`:屏幕是「在哪儿显示」,跟什么时候显示 / 隐藏同类)+「暂停时收起」+ 自动隐藏那几行(`AutoHideSettingsRows`,跟悬浮歌词共用同一份视图、靠 `surface`
/// 分流到灵动岛那几个键,无歌词那一行在灵动岛上是收起歌词行)+「全屏时隐藏」(只有灵动岛有,所以不进 `AutoHideItem`)+「锁屏时显示」+「换歌时显示歌名」+「收听里程碑」
/// +「按音量键时提示」+「触控板手势」。
///
/// 工具栏「行为」按钮的摘要(`NotchEditorStage.behaviorSummary`)要把这里每一项都算进去 ——
/// 少算不会编译报错,只会让按钮在漏掉的那项开着时照旧显示「全部关闭」。
@MainActor
struct NotchBehaviorSettingsRows: View {
    @Environment(\.settingsInPopover) private var inPopover
    /// 换了屏幕之后宿主要做的事(编辑台重算刘海几何);抽屉里没有预览,不给。
    var onScreenChange: () -> Void = {}

    // 浮层里一组小块(三列)、不带组名:组名和组间距多出的二十来 pt 正好让第三行出界,浮层要滚。
    // 抽屉不限高,分「收起与隐藏 / 提示 / 手势」三组。两种排法的项和顺序一致。
    var body: some View {
        // 浮层里「显示在」是网格第一格(十二格正好四行,跟没有它时一样高);抽屉里是最上面单独一行。
        if inPopover {
            SettingsTileGrid(columns: 3) {
                NotchScreenSettingsRows(onScreenChange: onScreenChange, asTile: true)
                collapseAndHideTiles
                notificationTiles
                NotchBehaviorToggleTile(item: .gestures)
            }
        } else {
            SettingsRowGroupStack {
                NotchScreenSettingsRows(onScreenChange: onScreenChange)
                SettingsTileGrid(title: L10n.t("收起与隐藏"), columns: 3) { collapseAndHideTiles }
                SettingsTileGrid(title: L10n.t("提示"), columns: 3) { notificationTiles }
                SettingsTileGrid(title: L10n.t("手势"), columns: 3) { NotchBehaviorToggleTile(item: .gestures) }
            }
        }
    }

    @ViewBuilder private var collapseAndHideTiles: some View {
        NotchBehaviorToggleTile(item: .collapseWhenPaused)
        AutoHideToggleTiles(surface: .notch)
        NotchBehaviorToggleTile(item: .hideInFullScreen)
    }

    @ViewBuilder private var notificationTiles: some View {
        NotchBehaviorToggleTile(item: .showOnLockScreen)
        NotchBehaviorToggleTile(item: .trackDrop)
        NotchListenMilestonesTile()
        NotchBehaviorToggleTile(item: .volumeKeyBanner)
    }
}

/// 工具栏第二行「歌词行」入口的浮层。内容就是 `NotchLyricRowSettingsRows`,没有第二份。
///
/// `width` 470 是**离屏量的**(`NSHostingView.fittingSize`),不是估的。瓶颈是「对齐方式」
/// 那一行尾部的 4 段分段控件。470 按英文四段都撑破每段 56pt 下限的最坏情况量:分段 278.3pt,加 `SettingsRow`
/// 固定开销 96pt(2×14 内边距 + 20 图标列 + 3×12 iconTextSpacing + 12 `Spacer(minLength:)`)+ 标题("Alignment" 61.1)
/// + ⓘ 19 = 英文 **454.4**,留 15.6pt 余量;中文四段 234 + 96 + 51.6 + 19 = 400.6,同样在内。实际英文标签
/// (Automatic / Center / Left / Right)只有 "Automatic" 撑过 56pt,比这个上界窄。
/// 「展开时预览下一句」子行英文约 345pt,不是瓶颈。悬浮歌词那个装同一套四段控件的「排版」浮层
/// 是 460,这里多 10 是因为这一行还带一个 ⓘ。
/// 不能指望截断兜底:`SettingsRow` 的标题没有 `lineLimit`,超宽的表现是**折行**。
struct NotchLyricRowPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("歌词行"), width: 470) {
            NotchLyricRowSettingsRows()
        }
    }
}

/// 工具栏第二行「字体」入口的浮层。内容就是 `NotchFontSettingsRows`。
///
/// 宽度 420:「字号」行是英文「Font Size」+ ⓘ + 字号滑杆 150 + 读数 46,380 时行名折成两行。
struct NotchFontPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("字体"), width: 420) {
            NotchFontSettingsRows()
        }
    }
}

/// 工具栏第二行「展开态」入口的浮层。内容就是 `NotchExpandedSettingsRows`。
///
/// 宽度 640:上面三格要把英文「Show Playback Controls」排成两行,「曲目信息」四格要放下英文「Artwork」。
struct NotchExpandedPopover: View {
    var body: some View {
        SettingsPopoverShell(title: L10n.t("展开时"), width: 640) {
            NotchExpandedSettingsRows()
        }
    }
}

/// 工具栏第二行「行为」入口的浮层。内容就是 `NotchBehaviorSettingsRows`。
///
/// 宽度 840:三列开关小块,最长的英文「Collapse Lyric Row for Instrumentals & No Lyrics」+ ⓘ + 开关要两行排下,
/// 窄了第二行截尾。
struct NotchBehaviorPopover: View {
    var onScreenChange: () -> Void

    var body: some View {
        SettingsPopoverShell(title: L10n.t("行为"), width: 840) {
            NotchBehaviorSettingsRows(onScreenChange: onScreenChange)
        }
    }
}


// MARK: - 歌词窗口「全部设置」抽屉

/// 「已唱颜色」各档的名字:下拉标题和菜单项共用一份(07 章决策 117)。
enum LyricsWindowKaraokeFillLabel {
    static func text(for fill: LyricsWindowKaraokeFill) -> String {
        switch fill {
        // 「已唱颜色」只在卡拉OK效果开着时出现,那时文字颜色那一格叫「未唱颜色」。
        case .text: return L10n.t("跟随未唱颜色")
        case .artwork: return L10n.t("跟随封面")
        case .custom: return L10n.t("自定义")
        }
    }
}

/// 「歌词窗口」外观行分成的四块(见 `SettingsView.lyricsWindowAppearanceRowsImpl`)。
enum LyricsWindowAppearancePart {
    case background
    /// 字体 / 粗细 / 字号;字号只在迷你摆。
    case font
    /// 卡拉OK效果 / 文字颜色(未唱颜色)/ 已唱颜色 / HDR 高亮;HDR 高亮只在完整尺寸摆。
    case color
    /// 迷你专有:歌词布局(单行 / 双行 / 多行)+ 长句处理。完整尺寸没有这一块。
    case layout
}

/// 「动态封面缓存」那一行:下载下来的动态封面占了多少磁盘,一键清掉。
///
/// 数字在这一行出现时现量、清完再量一次,不常驻刷新:下载在后台随播放发生,这里显示的是打开浮层
/// 那一刻的量。字节数的写法走 `EnrichCacheStore.byteText`,跟「歌词库」那一行同一个口径。
private struct MotionCoverCacheRow: View {
    @State private var usage: Int64?
    @State private var clearing = false

    var body: some View {
        SettingsRow(
            icon: "internaldrive",
            title: L10n.t("动态封面缓存"),
            help: L10n.t("已下载的动态封面占用的磁盘空间；清除后再次显示时会重新下载")
        ) {
            HStack(spacing: 10) {
                Text(usage.map(EnrichCacheStore.byteText) ?? "—")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button(L10n.t("清除")) {
                    clearing = true
                    Task {
                        // 歌词窗口此刻正在播的那一份留着,见 MotionCoverStore.removeAllCached。
                        usage = await MotionCoverStore.shared.removeAllCached(
                            keeping: PlaybackCoordinator.shared.motionCoverFile)
                        clearing = false
                    }
                }
                .disabled(clearing || (usage ?? 0) == 0)
            }
        }
        .task { usage = await MotionCoverStore.shared.diskUsage() }
    }
}

/// 「歌词布局」三档的显示名(枚举本体在 Core、不带界面文案)。
enum LyricsWindowMiniLyricsLayoutLabel {
    static func text(for value: LyricsWindowMiniLyricsLayout) -> String {
        switch value {
        case .oneLine: return L10n.t("单行")
        case .twoLines: return L10n.t("双行")
        case .list: return L10n.t("多行")
        }
    }
}

/// 「歌词窗口」工具栏「重置 ▾」的动作。按尺寸各恢复各的,默认值跟 `AppSettings` 读盘时的兜底值一致。
/// 两种尺寸共用的读音 / 译文、网页歌词、动态封面的「来源」和窗口大小不在这里。恢复范围变了,
/// `lyricsWindowResetScope` 那两句列的组跟着改。
@MainActor
enum LyricsWindowStyleDefaults {
    /// `StyleResetUndo` 撤销时放回的各项,跟下面恢复的逐项对上。
    static let resetFields: [StyleResetField] = [
        .init(\.lyricsWindowBackgroundMode), .init(\.lyricsWindowBackgroundColorHex),
        .init(\.lyricsWindowBackgroundColorEndHex), .init(\.lyricsWindowGradientDirection), .init(\.lyricsWindowGlassIntensity),
        .init(\.lyricsWindowTextColorMode), .init(\.lyricsWindowTextColorHex), .init(\.lyricsWindowFontFamily),
        .init(\.lyricsWindowLyricsKaraoke), .init(\.lyricsWindowFontWeight), .init(\.lyricsWindowKaraokeFill),
        .init(\.lyricsWindowKaraokeFillColorHex), .init(\.lyricsWindowLyricsAlignment),
        .init(\.lyricsWindowControlScalePercent), .init(\.lyricsWindowTitleScalePercent), .init(\.lyricsWindowHDRHighlight),
        .init(\.lyricsWindowListTuning), .init(\.lyricsWindowSubLines), .init(\.motionCoverEnabled),
        .init(\.spotifyCanvasEnabled),
    ]
    /// 同上,迷你尺寸那一套。
    static let miniResetFields: [StyleResetField] = [
        .init(\.lyricsWindowMiniBackgroundMode), .init(\.lyricsWindowMiniBackgroundColorHex),
        .init(\.lyricsWindowMiniBackgroundColorEndHex), .init(\.lyricsWindowMiniGradientDirection),
        .init(\.lyricsWindowMiniGlassIntensity), .init(\.lyricsWindowMiniTextColorMode), .init(\.lyricsWindowMiniTextColorHex),
        .init(\.lyricsWindowMiniFontFamily), .init(\.lyricsWindowMiniFontSize), .init(\.lyricsWindowMiniLineOverflow),
        .init(\.lyricsWindowMiniLyricsLayout), .init(\.lyricsWindowMiniShowsControls), .init(\.lyricsWindowMiniFadeOnHover),
        .init(\.lyricsWindowMiniFadeClickThrough), .init(\.lyricsWindowMiniHideWhenNotPlaying),
        .init(\.lyricsWindowMiniHideInFullScreen), .init(\.lyricsWindowMiniHideWhenNoLyrics),
        .init(\.lyricsWindowMiniHideDuringScreenCapture), .init(\.lyricsWindowMiniHideDuringAds),
        .init(\.lyricsWindowMiniLyricsKaraoke), .init(\.lyricsWindowMiniFontWeight), .init(\.lyricsWindowMiniKaraokeFill),
        .init(\.lyricsWindowMiniKaraokeFillColorHex), .init(\.lyricsWindowMiniHeaderFields),
        .init(\.lyricsWindowMiniShowsCover), .init(\.lyricsWindowMiniShowsProgress), .init(\.lyricsWindowMiniShowsTime),
        .init(\.lyricsWindowMiniHeaderWidthPercent), .init(\.lyricsWindowMiniHeaderHeightPercent),
    ]

    static func restoreDefaults(mini: Bool) {
        let s = AppSettings.shared
        if mini {
            s.lyricsWindowMiniBackgroundMode = .artwork
            s.lyricsWindowMiniBackgroundColorHex = AppSettings.defaultLyricsWindowBackgroundColorHex
            s.lyricsWindowMiniBackgroundColorEndHex = AppSettings.defaultLyricsWindowBackgroundColorEndHex
            s.lyricsWindowMiniGradientDirection = .vertical
            s.lyricsWindowMiniGlassIntensity = .default
            s.lyricsWindowMiniTextColorMode = .auto
            s.lyricsWindowMiniTextColorHex = AppSettings.defaultLyricsWindowTextColorHex
            s.lyricsWindowMiniFontFamily = ""
            s.lyricsWindowMiniFontSize = AppSettings.defaultLyricsWindowMiniFontSize
            s.lyricsWindowMiniLineOverflow = .wrap
            s.lyricsWindowMiniLyricsLayout = .twoLines
            s.lyricsWindowMiniShowsControls = true
            s.lyricsWindowMiniFadeOnHover = false
            s.lyricsWindowMiniFadeClickThrough = false
            s.lyricsWindowMiniHideWhenNotPlaying = false
            s.lyricsWindowMiniHideInFullScreen = false
            s.lyricsWindowMiniHideWhenNoLyrics = false
            s.lyricsWindowMiniHideDuringScreenCapture = false
            s.lyricsWindowMiniHideDuringAds = false
            s.lyricsWindowMiniLyricsKaraoke = true
            s.lyricsWindowMiniFontWeight = .bold
            s.lyricsWindowMiniKaraokeFill = .text
            s.lyricsWindowMiniKaraokeFillColorHex = AppSettings.defaultLyricsWindowMiniKaraokeFillColorHex
            s.lyricsWindowMiniHeaderFields = .default
            s.lyricsWindowMiniShowsCover = true
            s.lyricsWindowMiniShowsProgress = true
            s.lyricsWindowMiniShowsTime = true
            s.lyricsWindowMiniHeaderWidthPercent = LyricsWindowMiniHeaderWidth.defaultPercent
            s.lyricsWindowMiniHeaderHeightPercent = LyricsWindowMiniHeaderSize.defaultPercent
        } else {
            s.lyricsWindowBackgroundMode = .artwork
            s.lyricsWindowBackgroundColorHex = AppSettings.defaultLyricsWindowBackgroundColorHex
            s.lyricsWindowBackgroundColorEndHex = AppSettings.defaultLyricsWindowBackgroundColorEndHex
            s.lyricsWindowGradientDirection = .vertical
            s.lyricsWindowGlassIntensity = .default
            s.lyricsWindowTextColorMode = .auto
            s.lyricsWindowTextColorHex = AppSettings.defaultLyricsWindowTextColorHex
            s.lyricsWindowFontFamily = ""
            s.lyricsWindowLyricsKaraoke = true
            s.lyricsWindowFontWeight = .bold
            s.lyricsWindowKaraokeFill = .text
            s.lyricsWindowKaraokeFillColorHex = AppSettings.defaultLyricsWindowMiniKaraokeFillColorHex
            s.lyricsWindowLyricsAlignment = .automatic
            s.lyricsWindowControlScalePercent = LyricsWindowControlScale.defaultPercent
            s.lyricsWindowTitleScalePercent = LyricsWindowTitleScale.defaultPercent
            s.lyricsWindowHDRHighlight = false
            s.lyricsWindowListTuning = .standard
            s.lyricsWindowSubLines = .follow
            s.motionCoverEnabled = AppSettings.defaultMotionCoverEnabled
            s.spotifyCanvasEnabled = AppSettings.defaultSpotifyCanvasEnabled
        }
    }
}

/// 「歌词窗口」工具栏的胶囊。`info` 按尺寸是「顶部信息」(迷你)或「封面」(完整);`behavior` 只有迷你有,`depth` 只有完整有。
enum LyricsWindowToolbarItem: Equatable {
    case background
    case font
    case color
    case behavior
    case content
    case layout
    /// 只有完整尺寸有:未唱 / 已唱变暗、模糊。
    case depth
    case info
    case web
}

/// 「歌词显示 → 歌词窗口」那一段的「全部设置」抽屉。外壳照另外三个抽屉(`OverlayAllSettingsDrawer` /
/// `NotchAllSettingsDrawer` / `MenuBarAllSettingsDrawer`):默认折叠、整行可点、展开动画写在改状态
/// 那一处。内容由调用方给 —— 行本体是 SettingsView 的私有方法,跟预览上面那排工具栏的浮层调的是同一份。
///
/// 设置搜索的"该展开了"信号走**行高亮**,不走 `settingsSearchPendingDrawer`:那个信号的类型是
/// `LyricsSurface`,而歌词窗口不是一个 `LyricsSurface`(没有常驻开关,进不了那个枚举)。这个抽屉
/// 只在「歌词窗口」那一段渲染,搜索命中落到这一段、有行被点名高亮时就展开(被点名的行只在
/// 抽屉里有常驻位置,工具栏浮层要点开才看得到)。
struct LyricsWindowAllSettingsDrawer<Content: View>: View {
    private let content: () -> Content
    /// 折起来时标题右边列的组名,跟 `content` 里各卡的顺序一致(迷你、完整两种尺寸的组不同,由调用方给)。
    private let groupNames: [String]
    /// 同另外三个抽屉:用 @State 不用 @AppStorage,每次打开设置窗口都是折叠的。
    @State private var isExpanded = false
    @Environment(\.settingsSearchHighlightedTitles) private var highlightedTitles

    init(groupNames: [String], @ViewBuilder content: @escaping () -> Content) {
        self.groupNames = groupNames
        self.content = content
    }

    // 展开后一组一张卡(同另外几个抽屉,14 章决策 83、84),各组的卡由调用方给。
    var body: some View {
        VStack(spacing: 14) {
            SettingsCard(cornerRadius: 18) {
                disclosureHeader
            }
            if isExpanded {
                content()
            }
        }
        .onAppear { expandForSearchIfNeeded() }
        .onChange(of: highlightedTitles) { _, _ in expandForSearchIfNeeded() }
    }

    /// 这一段里不在抽屉中的行(「歌词窗口」卡):点名的只有它时不展开。要跟 `SettingsSearchCatalog` 里歌词窗口那条卡片条目同步。
    private static var outsideTitleKeys: [String] { ["歌词窗口"] }

    private func expandForSearchIfNeeded() {
        let outside = Set(Self.outsideTitleKeys.map { L10n.t($0) })
        guard !highlightedTitles.subtracting(outside).isEmpty, !isExpanded else { return }
        withAnimation(.settingsCardReveal) { isExpanded = true }
    }

    /// 折叠/展开那一行,逐字照 `MenuBarAllSettingsDrawer.disclosureHeader`。
    private var disclosureHeader: some View {
        Button {
            withAnimation(.settingsCardReveal) { isExpanded.toggle() }
        } label: {
            HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                Text(L10n.t("全部设置"))
                    .font(.system(size: 13))
                // 撑满宽度:整行可点靠下面的 contentShape,它认的是 HStack 的实际尺寸。
                Spacer(minLength: 12)
                if !isExpanded {
                    AllSettingsGroupNames(groupNames)
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .accessibilityLabel(L10n.t("全部设置"))
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
        .accessibilityValue(isExpanded ? L10n.t("已展开") : L10n.t("已折叠"))
    }
}

// MARK: - 灵动岛「全部设置」抽屉

/// 灵动岛的「全部设置」抽屉。定位完全对齐 `OverlayAllSettingsDrawer`:不是"新配置项的
/// 收纳盒",是**这个形态全部可配项的完整兜底通路**(键盘 / VoiceOver / "我就想找个开关,不想点开
/// 浮层"的场合)。工具栏那几个浮层入口和宽度调整条这些**原有**配置项,也必须能在"全部设置"里找到。
///
/// **各组的顺序 = 工具栏两行入口的顺序**(预设 → 风格 → 左耳 → 右耳 → 宽度 / 展开宽度 →
/// 歌词行 → 字体 → 展开态 → 行为(最上面是屏幕)→ 恢复默认),标题也跟工具栏按钮一字不差 —— 抽屉是浮层的镜像,
/// 同一组东西在两个入口叫两个名字、排两种顺序就是"这一个那一个"。
///
/// 顶部工具栏和编辑台里那条宽度调整条**本体不受影响** —— 那条横向空间是"刚好塞满、不能再挤"
/// 的上限(见 NotchEditorStage.toolbar 头上那条提醒)。这里是**多开一条兜底入口**,不是挪走原来
/// 那条:每一组都复用浮层背后**同一份**组件,不是另起一份平行实现:
///   - 预设 → `NotchPresetSettingsRows()`
///   - 风格 → `NotchStyleSettingsRows()`
///   - 左耳 / 右耳 → `NotchEarSettingsRows(side:)`(顶部那行「显示音浪」开关也在里面)
///   - 宽度 / 展开宽度 → 本文件的 `widthRow` / `expandedWidthRow`,只调 `NotchEditorStage` 的静态入口;两只耳朵恒等宽
///   - 歌词行 / 展开态 / 行为 → `NotchLyricRowSettingsRows` / `NotchExpandedSettingsRows` /
///     `NotchBehaviorSettingsRows`(跟三个浮层是同一份视图,不是"同样的 items 数组";「行为」最上面的屏幕那一行
///     在抽屉里没有编辑台预览要刷新,不传 `onScreenChange`)
///   - 字体 → `NotchFontSettingsRows`(跟工具栏第二行「字体」浮层同一份;字体族 / 粗细 / 字号三行)
private struct NotchAllSettingsDrawer: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 两根宽度滑杆拖动中节流提交(`SliderCommitThrottle`):每写一次都要广播、写盘,主窗口和每个镜像各重排一次几何。
    @State private var widthThrottle = SliderCommitThrottle()
    @State private var expandedWidthThrottle = SliderCommitThrottle()
    /// 拖「宽度」那一下按下时的展开宽度。拖动中按它归一「展开 ≥ 稳态」:拖过它展开跟着顶上去,拖回来展开回到它;
    /// 按已经写进去的展开宽度归一的话,拖过去再拖回来,展开就停在拖到过的最宽处。
    @State private var expandedAtWidthDragStart: Double?

    /// 展开状态用 @State 而不是 @AppStorage,理由同 OverlayAllSettingsDrawer:设计要求
    /// "默认折叠",@AppStorage 会把上次展开的样子带到下次打开设置窗口。
    @State private var isExpanded = false
    /// 设置搜索命中了这个抽屉里的行时的"该展开了"信号(理由与写法同 `OverlayAllSettingsDrawer`)。
    @Environment(\.settingsSearchPendingDrawer) private var pendingSearchDrawer

    // 展开后一组一张卡(同悬浮歌词抽屉,14 章决策 83)。宽度、展开宽度两根滑杆合成「宽度」一张卡。
    var body: some View {
        VStack(spacing: 14) {
            SettingsCard(cornerRadius: 18) {
                disclosureHeader
            }
            if isExpanded {
                SettingsGroupCard(title: L10n.t("预设")) { NotchPresetSettingsRows() }
                SettingsGroupCard(title: L10n.t("风格")) { NotchStyleSettingsRows() }
                SettingsGroupCard(title: L10n.t("左耳")) { NotchEarSettingsRows(side: .left) }
                SettingsGroupCard(title: L10n.t("右耳")) { NotchEarSettingsRows(side: .right) }
                SettingsGroupCard(title: L10n.t("宽度")) {
                    SettingsRowGroup {
                        VStack(spacing: 0) {
                            widthRow
                            CardDivider()
                            expandedWidthRow
                        }
                    }
                }
                SettingsGroupCard(title: L10n.t("歌词行")) { NotchLyricRowSettingsRows() }
                SettingsGroupCard(title: L10n.t("字体")) { NotchFontSettingsRows() }
                SettingsGroupCard(title: L10n.t("展开时")) { NotchExpandedSettingsRows() }
                SettingsGroupCard(title: L10n.t("行为")) { NotchBehaviorSettingsRows() }
                resetRow
            }
        }
        .onAppear { expandForSearchIfNeeded() }
        .onChange(of: pendingSearchDrawer) { _, _ in expandForSearchIfNeeded() }
        // 理由同 OverlayAllSettingsDrawer:展开/收起的动画挂在改状态那一处(disclosureHeader
        // 里的 withAnimation),不挂在卡片上——挂在卡片上会把同一个事务里任何不相干的布局
        // 变化(比如「显示封面」开着时下面多长出的「封面位置」行)一起带动起来。
    }

    private func expandForSearchIfNeeded() {
        guard pendingSearchDrawer == .notch else { return }
        if !isExpanded {
            withAnimation(.settingsCardReveal) { isExpanded = true }
        }
        SettingsSearchRouter.shared.consumeDrawer(.notch)
    }

    /// 一组:标题行 + 分隔线 + 内容。标题文案跟工具栏对应那颗按钮用同一个词条。
    /// 「恢复默认风格与开关」——抽屉里的兜底入口。
    ///
    /// 动作本体跟工具栏那颗「重置 ▾」是**同一个函数**(`NotchStyleDefaults.restoreDefaults()`),
    /// 两处不能各写一份赋值 —— 理由与悬浮歌词那份逐字相同,见 `OverlayAllSettingsDrawer.resetRow`。
    ///
    /// 这一行不能省:**抽屉的定位是键盘 / VoiceOver 的全量兜底通路**,而工具栏那颗是 SwiftUI
    /// `Menu`,抽屉里这一行是普通 `SettingsRow` + Button。三个形态都要有。
    /// 标题/副标题跟工具栏那颗**一字不差** —— 同一个动作在两个入口自报两种范围是最坏的情况。
    /// 抽屉展开后单独一张卡,挂在各组卡最后。
    private var resetRow: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(
                icon: "arrow.uturn.backward",
                title: L10n.t("恢复默认"),
                subtitle: L10n.t("不含宽度和「灵动岛歌词」开关")
            ) {
                StyleResetRowButton(form: .notch)
            }
        }
    }

    private func commitSteadyWidth(_ value: Double) {
        NotchEditorStage.commitWidths(steady: value, expanded: expandedAtWidthDragStart)
    }

    /// 宽度滑杆。编辑台里那条调整条改的是同一个值,这里是它的兜底通路。
    ///
    /// 三条容易猜错的约束:
    ///   ① 区间/读数走 `NotchEditorStage` 那两个**静态**入口(`usableWidthRangeOnCurrentScreen`
    ///      / `effectiveWidth(baseWidth:)`),自己现算屏幕几何、不碰 `.shared`——这里没有
    ///      编辑台的 chrome 可以问。
    ///   ② 读数必须是 `effectiveWidth(baseWidth:)` 算出来的**真实**卡片宽度,不能直接显示
    ///      `notchContentWidth` 这个设定值:两者在下界附近会不一样(存过更小的旧值,或者
    ///      换了耳朵配置把下限抬上去了),直接显示设定值会出现"滑杆停在最左、卡片却是另一个
    ///      宽度"。
    ///   ③ 写回必须带 `notchOverlayEnabled` 守卫——`NotchLyricsWindowController.shared` 是
    ///      `static let`,哪怕只是读一下也会执行 init() 建出整扇窗;灵动岛关着的用户碰一下
    ///      这根滑杆,不该凭空多一套窗口。
    /// step 10(不是画布那条的 2):这里是兜底通路,旁边没有实时预览,粗一点好落值;落盘值
    /// 不是 10 的倍数也没关系,step 只约束滑杆自己产生的值,不约束模型。
    private var widthRow: some View {
        SettingsRow(icon: "arrow.left.and.right", title: L10n.t("宽度")) {
            widthControl
        }
    }

    private var widthControl: some View {
        Group {
            HStack(spacing: 8) {
                // SteppedSlider 而不是原生带步长的构造器:后者会在轨道下面画一排刻度点。
                // 这一根的量化栅格必须锚在区间下界(SteppedSlider 就是这么做的),因为这里的下界是
                // 这台机器的"耳朵下限"、是个任意数,锚到 0 会让所有落值整体偏移。
                // 写回走 `NotchEditorStage.commitWidths`(三个入口唯一的落盘路径):相等守卫、
                // 「展开 ≥ 稳态」归一(稳态拖过展开时把展开顶上去)、以及上面③那条 `notchOverlayEnabled`
                // 守卫都在里面,这里不再各写一份。
                SteppedSlider(value: Binding(
                    get: { widthThrottle.value(or: NotchEditorStage.effectiveWidth(baseWidth: settings.notchContentWidth)) },
                    set: { widthThrottle.update($0, commit: commitSteadyWidth) }
                ), in: NotchEditorStage.usableWidthRangeOnCurrentScreen, step: 10,
                   onEditingChanged: { began in
                       if began { expandedAtWidthDragStart = settings.notchExpandedContentWidth }
                       widthThrottle.editingChanged(began, commit: commitSteadyWidth)
                       if !began { expandedAtWidthDragStart = nil }
                   })
                .frame(width: 150)
                StableReadout(text: String(format: L10n.t("%@pt"),
                                           "\(Int(widthThrottle.value(or: NotchEditorStage.effectiveWidth(baseWidth: settings.notchContentWidth))))"),
                              widest: StableReadout.points(NotchWidthBounds.storageRange.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 展开宽度滑杆—— 编辑台那根双滑块调整条右边那只滑块的兜底通路。hover 展开后
    /// 卡片撑到的宽度,不许比上面那根「宽度」(稳态)窄,所以区间下界就是稳态**真实**宽
    /// (`usableExpandedWidthRangeOnCurrentScreen`),读数是 `effectiveExpandedWidth` 算出来的真实
    /// 展开宽(= max(稳态真实宽, 展开设定)),跟编辑台读数「稳态–展开」的右半边是同一个数。
    /// 其余三条(静态入口 / 真实宽读数 / 写回守卫)跟 `widthRow` 逐字同一套。
    private var expandedWidthRow: some View {
        SettingsRow(icon: "arrow.left.and.right.square", title: L10n.t("展开宽度")) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: {
                        expandedWidthThrottle.value(or: NotchEditorStage.effectiveExpandedWidth(
                            steadyBase: settings.notchContentWidth,
                            expandedBase: settings.notchExpandedContentWidth))
                    },
                    set: { expandedWidthThrottle.update($0, commit: { NotchEditorStage.commitWidths(expanded: $0) }) }
                ), in: NotchEditorStage.usableExpandedWidthRangeOnCurrentScreen, step: 10,
                   onEditingChanged: { expandedWidthThrottle.editingChanged($0, commit: { NotchEditorStage.commitWidths(expanded: $0) }) })
                .frame(width: 150)
                // 读数跟滑块同一个值(拖动中是节流器的草稿),不然每 0.12 秒才跳一次、跟滑块对不上。
                StableReadout(text: String(format: L10n.t("%@pt"),
                                           "\(Int(expandedWidthThrottle.value(or: NotchEditorStage.effectiveExpandedWidth(steadyBase: settings.notchContentWidth, expandedBase: settings.notchExpandedContentWidth))))"),
                              widest: StableReadout.points(NotchWidthBounds.storageRange.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 抽屉头

    /// 折叠/展开那一行,逐字复用 OverlayAllSettingsDrawer.disclosureHeader 的写法:用
    /// Button 手搭而不是 DisclosureGroup(后者的三角形+缩进排版跟这套卡片组件对不上),
    /// 整行(含右边留白)都可点。
    private var disclosureHeader: some View {
        Button {
            withAnimation(.settingsCardReveal) { isExpanded.toggle() }
        } label: {
            HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                Text(L10n.t("全部设置"))
                    .font(.system(size: 13))
                Spacer(minLength: 12)
                if !isExpanded {
                    AllSettingsGroupNames([L10n.t("预设"), L10n.t("风格"), L10n.t("左耳"), L10n.t("右耳"), L10n.t("宽度"), L10n.t("歌词行"),
                                            L10n.t("字体"), L10n.t("展开时"), L10n.t("行为")])
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .accessibilityLabel(L10n.t("全部设置"))
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
        .accessibilityValue(isExpanded ? L10n.t("已展开") : L10n.t("已折叠"))
    }
}

// 「显示音浪」在设置页里的唯一入口是左右耳浮层 / 抽屉左右耳组顶部那一行开关
// (`NotchEarSettingsRows`,`NotchSettingsRows.swift`)。别在这里另起一张合并了开关 +
// 「贴靠的一侧」分段选择器的卡 —— 那是同一对状态(`notchShowsEqualizer` /
// `notchEqualizerEar`)的第二种控件、第二个位置。落点的来龙去脉见 05 章「编辑台改造」。

// 「播放器」分类:播放器选择/权限/常驻服务/App 联动这几块全部围绕"选哪个播放器、能不能
// 正常读到它的播放状态"转,是同一件事的四个侧面;语言/开机启动/配置备份这些不相干的杂项
// 留在「通用」。
/// 「播放器」页的**窄订阅代理**(机制同 OverlayPlayback / PanelPlayback,见 MenuBarPanel.swift
/// 那份的头注)。整对象订阅 `AppSettings.shared`(几十个 @Published)、`FeatureSettingsStore.shared`、
/// `MediaControlHealth.shared` 三个单例的话,别的分页拖个滑杆、播放链路刷一次健康状态,这一页
/// 整个 body 都要重算一遍 —— 而实读的只有下面九个字段。
///
/// 只转发实读字段、值类型一律 removeDuplicates;**写**不经过这里 —— 视图直接写
/// `AppSettings.shared` / 调 `FeatureSettingsStore.shared` 的方法,源一变自然经订阅回流。
/// sink 只用参数值,不回读源属性(@Published willSet 时机,回读是旧值)。
/// body 里不要嵌同步的跨进程调用(见 `refreshBrowserLiveStatus` 头注):重算一次就是几十到
/// 几百毫秒的主线程阻塞。
@MainActor
private final class PlayerTabStores: ObservableObject {
    // ---- AppSettings(只挑这一页实读的四项) ----
    @Published private(set) var browserJSVerifiedAt: [String: Date] = [:]
    @Published private(set) var browserPlatformPairs: [String: Set<String>] = [:]
    @Published private(set) var manualBrowserFamilies: [String: String] = [:]
    @Published private(set) var launchPlayersOnLyrimuseOpen: Set<PlaybackPlayer> = []
    @Published private(set) var quitWithPlayers: Set<PlaybackPlayer> = []
    // ---- FeatureSettingsStore(三项) ----
    @Published private(set) var players: Set<PlaybackPlayer> = [.auto]
    @Published private(set) var trustedPlayers: [String: String] = [:]
    @Published private(set) var launchLyrimuseOnPlayers: Set<PlaybackPlayer> = []
    // ---- MediaControlHealth ----
    @Published private(set) var mediaControlState: MediaControlHealth.State = .unknown
    private var subs: [AnyCancellable] = []

    init() {
        let s = AppSettings.shared
        let f = FeatureSettingsStore.shared
        let h = MediaControlHealth.shared
        browserJSVerifiedAt = s.browserJSVerifiedAt
        browserPlatformPairs = s.browserPlatformPairs
        manualBrowserFamilies = s.manualBrowserFamilies
        launchPlayersOnLyrimuseOpen = s.launchPlayersOnLyrimuseOpen
        quitWithPlayers = s.quitWithPlayers
        players = f.players
        trustedPlayers = f.trustedPlayers
        launchLyrimuseOnPlayers = f.launchLyrimuseOnPlayers
        mediaControlState = h.state
        subs = [
            s.$browserJSVerifiedAt.removeDuplicates().sink { [weak self] in self?.browserJSVerifiedAt = $0 },
            s.$browserPlatformPairs.removeDuplicates().sink { [weak self] in self?.browserPlatformPairs = $0 },
            s.$manualBrowserFamilies.removeDuplicates().sink { [weak self] in self?.manualBrowserFamilies = $0 },
            s.$launchPlayersOnLyrimuseOpen.removeDuplicates().sink { [weak self] in self?.launchPlayersOnLyrimuseOpen = $0 },
            s.$quitWithPlayers.removeDuplicates().sink { [weak self] in self?.quitWithPlayers = $0 },
            f.$players.removeDuplicates().sink { [weak self] in self?.players = $0 },
            f.$trustedPlayers.removeDuplicates().sink { [weak self] in self?.trustedPlayers = $0 },
            f.$launchLyrimuseOnPlayers.removeDuplicates().sink { [weak self] in self?.launchLyrimuseOnPlayers = $0 },
            h.$state.removeDuplicates().sink { [weak self] in self?.mediaControlState = $0 },
        ]
    }

}

/// 「自动跳过 YouTube Music 广告」一行,开着却没有辅助功能权限时下面补一段说明。单独成一个视图:
/// 只有它订阅 AppSettings,别的设置变化不打醒整个「播放器」页。
private struct YouTubeMusicAutoSkipRow: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permission = AccessibilityPermission.shared
    /// 回到 App 时 +1(`webPlayersCard` 的 didBecomeActive),让「有没有辅助功能权限」重读一次:
    /// TCC 状态没有通知可订阅,用户去系统设置勾完回来这里才会跟着变。
    let refreshTick: Int
    /// 「网页版」卡里跟平台格并排的那块面板:标题、开关、副标题挤在一块圆角框里,缺权限时只留一句提示和按钮
    /// (操作步骤挂在提示的悬停说明上),别把整段步骤塞进面板,会把同一行的平台格一起撑高。
    var asPanel = false

    private var helpText: String {
        L10n.t("出现「跳过」按钮时自动点按，无法跳过的广告照常播放。适用于网页版和 Pear Desktop，需要「辅助功能」权限。网页版位于后台标签页时将短暂切换至该标签页再切回，当前使用的浏览器窗口不受影响。Pear Desktop 的窗口需露在屏幕上，最小化或被其他窗口完全挡住时无法跳过")
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { settings.youTubeMusicAutoSkipAds },
            set: { on in
                settings.youTubeMusicAutoSkipAds = on
                // 打开的那一下就把授权要到手,不等第一条广告来了才在后台弹框。已授权时什么都不弹。
                if on { AccessibilitySkipPress.promptForTrust(AccessibilityPermission.adSkipApps) }
            })
    }

    private var need: AccessibilityPermission.Need { .apps(AccessibilityPermission.adSkipApps) }

    /// 开着却缺权限时那句橙字;不缺为 nil。只放行了部分 App 时点名说还差哪几个。
    private var permissionNote: String? {
        guard settings.youTubeMusicAutoSkipAds, !permission.isMet(need) else { return nil }
        return permission.trusted
            ? L10n.formatNames(L10n.t("未授权访问%@，自动跳过无法生效"), permission.names(need))
            : L10n.t("尚未获得「辅助功能」权限，自动跳过无法生效")
    }

    var body: some View {
        let _ = refreshTick
        if asPanel { panel } else { row }
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: "forward.end")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(L10n.t("自动跳过 YouTube Music 广告"))
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HelpButton(text: helpText)
                Spacer(minLength: 6)
                SettingsSwitch(isOn: isOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            .settingsControlName(L10n.t("自动跳过 YouTube Music 广告"))
            Text(L10n.t("可跳过的广告出现时自动跳过"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if let permissionNote {
                HStack(spacing: 6) {
                    Text(permissionNote)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(permission.steps(need))
                    Spacer(minLength: 4)
                    Button(L10n.t("打开系统设置"), action: permission.openSystemSettings)
                        .controlSize(.small)
                        .settingsGlassButtons()
                        .buttonBorderShape(.capsule)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        // 自绘的面板不会自动挂搜索高亮(只有 SettingsRow / SettingsCardHeader 会),手挂。
        .settingsSearchHighlight(title: L10n.t("自动跳过 YouTube Music 广告"))
    }

    @ViewBuilder
    private var row: some View {
        SettingsRow(
            icon: "forward.end",
            title: L10n.t("自动跳过 YouTube Music 广告"),
            subtitle: L10n.t("可跳过的广告出现时自动跳过"),
            help: helpText
        ) {
            SettingsSwitch(isOn: isOn)
        }
        if let permissionNote {
            SettingsNote {
                Text(permissionNote)
                Text(permission.steps(need))
                Button(L10n.t("打开系统设置"), action: permission.openSystemSettings)
            }
        }
    }
}

private struct PlayerSettingsTab: View {
    @StateObject private var stores = PlayerTabStores()
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared
    /// SettingsView 根上注入的那一份,引擎服务状态从它这里拿(见引擎卡片的 onReceive)。
    @EnvironmentObject private var playerHealth: PlayerHealthMonitor
    // 「自动化」权限的状态/请求全在这个共享模型里,引导页那一步用的是同一个实例 ——
    // 需要这份权限的播放器不止一个,每家一套状态机分散在两个界面里必然漂。
    // 系统层面的权限变化(用户自己去系统设置里手动改)不会推通知回来,只能在这个页面
    // 被看到的时候被动刷新一次(askIfNeeded: false,不弹窗,纯读状态)。
    @ObservedObject private var automation = PlayerAutomationPermissions.shared
    // 「完全磁盘访问」同理,引导页那一步用的是同一个实例。
    @ObservedObject private var fullDiskAccess = FullDiskAccessPermission.shared
    // 「辅助功能」同理(替要读界面的播放器要,目前是 Amazon Music)。
    @ObservedObject private var accessibility = AccessibilityPermission.shared
    /// Firefox 系浏览器的扩展连没连上,点头像的气泡和头像角标据此画。
    @ObservedObject private var extensionServer = BrowserExtensionServer.shared
    // 引擎常驻服务是否真的在跑——跟自动化权限同样的道理,只在 .onAppear
    // 和每次操作后重新查一次,不是 @Published:这个状态由 launchd 管,App 自己不会主动
    // 收到"进程挂了"这类通知,只能被动查。
    // 三态而不是 Bool —— 要展示"装了但没跑起来"这个中间态(见 LaunchdJobState)。
    @State private var engineState: LaunchdJobState = .notRegistered
    /// 上面那份读到过没有。
    @State private var engineStateLoaded = false
    /// 「权限与服务」里收起的两组。不记住,每次打开设置都是收着的。
    @State private var grantedExpanded = false
    @State private var idleExpanded = false
    @Environment(\.settingsSearchHighlightedTitles) private var highlightedTitles
    /// 洛雪开放 API 那一行:它配置里开没开、端口、局域网(`LXMusicOpenAPI.currentConfig`,按修改时间缓存)。
    @State private var lxOpenAPIConfig: LXMusicOpenAPI.Config?
    @State private var showsLXOpenAPIGuide = false
    /// Pear Desktop 本机接口那一行:开没开、授没授权、连不连得上(`PearDesktopAPI.link`)。
    @State private var pearLink: PearDesktopAPI.Link = .off
    @State private var pearConfig: PearDesktopAPI.Config?
    @State private var showsPearAPIGuide = false
    /// ytm-rs 遥控接口那一行:开没开、连不连得上(`YtmRsRemote.link`)。
    @State private var ytmRsLink: YtmRsRemote.Link = .off
    @State private var showsYtmRsRemoteGuide = false
    @State private var isTogglingEngineService = false
    // 只在"这次点了启用、结果没启动起来"时才为真,切走这个 tab 就清掉,不会把上一次失败的
    // 提示留着误导下一次操作。没有它的话,点"启用"失败后前台只会看到红叉+"未运行",跟从没
    // 点过一模一样,没有任何具体原因或下一步指引。
    @State private var engineEnableFailed = false
    // 引擎没在跑时,它要写的位置里不归当前用户或写不进的那几处(HomeFolderAccess)。非空就换成具体原因和修复命令,
    // 不再只说「可能是权限或系统限制」。
    @State private var engineFolderFindings: [HomeFolderAccess.Finding] = []
    @State private var engineFolderCheckInFlight = false
    /// 引擎被「登录项与扩展 › 允许在后台」关掉了(`EngineServiceManager.isBlockedByBackgroundItemSetting`)。为真时卡片下面
    /// 说这个原因、给打开系统设置的按钮,盖过文件夹和笼统的启用失败说明。
    @State private var engineBlockedByBackgroundItem = false
    @State private var engineBackgroundItemCheckInFlight = false
    // App 本体版本 vs 打包进这份 App 的引擎版本是否一致(见
    // EngineServiceManager.bundledEngineVersion 头注)。nil = 一致或没法判断(两种
    // 都不该报警,见 refreshEngineVersionCheck);非 nil 才代表真的查到了不一致,存的是
    // (App 版本, 引擎版本)这一对,卡片直接把两个号都摊出来给用户看。
    //
    // 只在 .onAppear 查一次,不放进每 2 秒一拍的 refreshEngineState——那条路径要跑得
    // 够轻(只是解析 `launchctl print` 的文本输出),而这里要真的 spawn 一次引擎
    // 子进程,版本号在一次设置页停留期间不会变,没必要反复起进程。
    @State private var engineVersionMismatch: (appVersion: String, engineVersion: String)?
    // 「检测到未知播放器」那张卡的数据源。MediaControlClient 那份观察是普通静态变量、
    // 不是 @Published(它在 LyrimuseCore、每 2 秒轮询里顺手记的一笔,不该为了一张设置卡
    // 背上发布语义),所以这里自己按拍取一次。
    @State private var ungatedNowPlaying: MediaControlClient.UngatedNowPlaying?
    /// 通知授权是不是被拒了。系统**不会**把权限变化推给你,所以 onAppear 查一次、
    /// 回到前台再查一次(用户可能刚去系统设置里改过)。
    @State private var notificationsDenied = false

    /// 这一页的三个分段:认哪些来源、跟播放器一起开关、要授的权限和后台服务。
    private enum Section: String, CaseIterable, Identifiable {
        case players, linkage, permissions
        var id: Self { self }
        var title: String {
            switch self {
            case .players: return L10n.t("播放器")
            case .linkage: return L10n.t("联动")
            case .permissions: return L10n.t("权限与服务")
            }
        }
    }

    @AppStorage(SettingsSearchCatalog.playerSectionKey) private var sectionRaw = Section.players.rawValue
    private var section: Section { Section(rawValue: sectionRaw) ?? .players }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsPage(
            title: L10n.t("播放器")
        ) {
            sectionPicker
            // 切段只淡入淡出,理由同「歌词」页 body 那条注释。
            currentSection
                .id(section)
                .transition(.opacity)
        }
        .id(L10n.current)
        .onAppear {
            refreshUngatedNowPlaying(); refreshNotificationStatus(); refreshBrowserLiveStatus()
            // 卡里那句「媒体信息通道用不了」是启动时自检的结论,而那一下正好跑在最容易抖的
            // 时刻(见 MediaControlHealth 头注)。用户看到那句话的自然动作就是回这一页,
            // 借这一下复查:只在结论确实是「不可用」时才真跑一次,好的时候什么都不做。
            MediaControlHealth.shared.recheckIfUnavailable()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshNotificationStatus()
            // 用户可能切去系统设置 / 浏览器菜单改了权限再切回来,不等下一拍。
            refreshBrowserLiveStatus()
        }
        // 2 秒一拍跟主轮询同频 —— 这里只是**读**一个已经被填好的静态变量,不起任何子进程
        // (记录那一笔挂在 LocalPlaybackSource 既有的 media-control 调用上,见
        // MediaControlClient.recordUngatedNowPlaying)。浏览器实时状态那一查在后台线程跑。
        .settingsPolling(every: 2) {
            refreshUngatedNowPlaying()
            refreshBrowserLiveStatus()
        }
        .onChange(of: automationRefreshTick) { _, _ in refreshBrowserLiveStatus() }
        .onChange(of: stores.browserPlatformPairs) { _, _ in refreshBrowserLiveStatus() }
    }

    /// 取一次"系统此刻在报谁"。**带陈旧过滤**:播放停了之后那笔观察还挂在静态变量上,
    /// 不过滤的话卡片会一直挂着一个早就不放了的 App,用户点了信任却完全看不出效果。
    /// 15 秒 = 主轮询周期(2s)的七倍多,足够容忍一次卡顿,又不至于把停播后的残影留太久。
    private func refreshUngatedNowPlaying() {
        guard let seen = MediaControlClient.lastUngatedNowPlaying,
              Date().timeIntervalSince(seen.at) < UnknownPlayerAlert.freshWindow else {
            if ungatedNowPlaying != nil { ungatedNowPlaying = nil }
            return
        }
        // 只在「谁在放、放的什么」变了才赋值。观察时刻 `at` 每一拍都刷新,带着它比较(结构体的 ==)就是
        // 每 2 秒整页重算一次 —— 每次还要逐个浏览器查安装、从磁盘读 features.json 判信任。陈旧由上面那道
        // 判据负责(每拍都跑),存下来的 at 停在第一次看到的时刻,所以卡片那边的新鲜度按此刻算。
        if let current = ungatedNowPlaying, current.bundleID == seen.bundleID, current.artist == seen.artist,
           current.album == seen.album, current.title == seen.title { return }
        ungatedNowPlaying = seen
    }

    private var sectionPicker: some View {
        SettingsGlassTabPicker(
            selection: Binding(
                get: { section },
                set: { next in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        sectionRaw = next.rawValue
                    }
                }),
            options: Section.allCases,
            label: \.title,
            // 判据跟侧栏「播放器」那颗警告徽标是同一份(`PlayerHealth` 的四类警告全在这一段里)。
            mark: { .resolve(needsAttention: $0 == .permissions && !playerHealth.warnings.isEmpty, isOn: false) }
        )
        .fixedSize()
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var currentSection: some View {
        switch section {
        case .players:
            // 「发现未知播放器」「通知被关」两张是临时的提醒卡,有才出现,排在常驻那张前面。
            VStack(spacing: 14) {
                unknownPlayerCard
                notificationDeniedCard
                musicAppsCard
                webPlayersCard
                trustedPlayersCard
            }
            .background { LastfmGlassGlow() }
        case .linkage:
            companionCard
                .background { LastfmGlassGlow() }
        case .permissions:
            permissionsCard
                .background { LastfmGlassGlow() }
        }
    }

    private func refreshNotificationStatus() {
        Task {
            let denied = await UnknownPlayerNotifier.authorizationStatus() == .denied
            if notificationsDenied != denied { notificationsDenied = denied }
        }
    }

    /// 「音乐 App」卡:跟引导页「选择播放器」是同一个组件(`PlayerPicker`,这里用紧凑模式);「自动识别」在卡头当总开关。
    ///
    /// 播放器段三张卡(音乐 App / 网页版 / 其他 App)回答的是同一件事(认哪些来源),用同一种方块格
    /// (`compactTileChrome`)、同样的列数(`PlayerPicker.compactColumnCount`),三张卡的格子一样大。
    private var musicAppsCard: some View {
        let isAuto = stores.players.contains(.auto)
        // 跟网格里摆出来的那几格是同一份(`PlayerPicker` 也这么算),没装又没勾的在「更多播放器」里、不算进来。
        let shown = PlayerPickerLayout.tiles(order: PlaybackPlayer.displayOrder, selected: stores.players,
                                             installed: InstalledPlayersCache.current()).main
        let chosen = shown.filter { stores.players.contains($0) }.count
        return SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("音乐 App")) {
                HStack(spacing: 12) {
                    if !isAuto {
                        HStack(spacing: 8) {
                            Text(String(format: L10n.t("已选 %d / %d"), chosen, shown.count))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            if chosen < shown.count {
                                Button(L10n.t("全选")) { FeatureSettingsStore.shared.selectPlayers(Set(shown)) }
                                    .buttonStyle(.glassIcon())
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    autoDetectSwitch
                }
            }
            // 开着「自动识别」时说明如何预先勾选播放器，关着时说明手动识别的范围。
            SettingsRawRow {
                if isAuto {
                    autoDetectBanner
                } else {
                    Text(L10n.t("仅识别勾选的播放器；未勾选的播放器不显示歌词，也不计入收听记录"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, -4)
            SettingsRawRow {
                PlayerPicker(features: FeatureSettingsStore.shared, compact: true)
            }
            .padding(.top, -6)
            if pearAdSkipShown {
                CardDivider()
                YouTubeMusicAutoSkipRow(refreshTick: automationRefreshTick)
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        automationRefreshTick &+= 1
                    }
            }
        }
    }

    /// 第二句讲列表以外的 App:它们靠「发现未知播放器」提示加进来,没有逐个适配过。
    private var autoDetectBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text(L10n.t("自动识别中")).fontWeight(.semibold).foregroundStyle(Color.accentColor)
                + Text("  ")
                + Text(L10n.t("下列播放器均会自动识别。若要仅识别部分播放器，请先勾选它们，再关闭右上角开关")))
            Text(L10n.t("未列出的 App 会在检测到时提示添加。此类 App 未经专门适配，兼容性无法保证，部分功能可能不可用"))
        }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.09)))
    }

    /// 卡头那颗「自动识别」总开关。跟网格里点格子走同一条 `togglePlayerSelection`(「最后一个不能取消」
    /// 的判断、勾上时顺带要自动化权限都在那条路上)。
    private var autoDetectSwitch: some View {
        HStack(spacing: 7) {
            Text(PlaybackPlayer.auto.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            SettingsSwitch(isOn: Binding(
                get: { stores.players.contains(.auto) },
                set: { on in
                    guard on != stores.players.contains(.auto) else { return }
                    togglePlayerSelection(.auto, features: FeatureSettingsStore.shared)
                }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(stores.players == [.auto])
            HelpButton(text: L10n.t("开启后识别所有内置播放器和「其他 App」中的 App"))
        }
        .settingsControlName(PlaybackPlayer.auto.displayName)
    }


    // 「检测到未知播放器」——「自动识别」不再限死内置那几个 App 的入口。
    //
    // 为什么是"发现 + 一键信任"而不是"一律接受":那道白名单不只挡显示,**也挡打卡**
    // (引擎只记 App 认下的播放)。一律接受等于让 YouTube 视频、播客、网课被当成
    // 收听写进 Last.fm / ListenBrainz 的**永久历史**,还会往"设计上永不清理"的歌词缓存里
    // 灌垃圾条目。而靠内容形状分辨也不可靠 —— 浏览器里的网页播放器能用 MediaSession API
    // 自己填 title/artist/artwork,一个 YouTube 音乐视频跟一首歌长得一模一样。所以口径是
    // 用户显式同意:这里只负责把"系统正在报一个我们没见过的 App"这件事**如实告诉用户**,
    // 点不点由他定。详见 LyrimuseCore/TrustedPlayers。
    @ViewBuilder
    private var unknownPlayerCard: some View {
        // 只在「自动识别」下出现:选了具体播放器时,系统在报谁跟这个 App 无关,提示只是噪声。
        // 只提议"看起来像一首歌"的 —— 判据必须跟 TrustedPlayers.notASong 完全一致
        // (歌手名和专辑名都非空,且都是 trim 后判空;裸 `!isEmpty` 会让 album = " " 的播放
        // 过了这张卡、过不了那道守卫)。否则会摆出一张"点了必定没反应"的卡片:YouTube 视频
        // 就是 artist 有(频道名)、album 空这个形状,信任之后照样会被那道守卫丢掉。
        // 判据下沉到 LyrimuseCore.UnknownPlayerAlert.shouldOffer:通知那条路必须用**同一套**
        // 门槛,不然会出现「通知让你去信任,点进来这张卡却不在」。
        if let seen = ungatedNowPlaying,
           UnknownPlayerAlert.shouldOffer(
               bundleID: seen.bundleID, artist: seen.artist, album: seen.album,
               // 新鲜度由 refreshUngatedNowPlaying 每拍把关(陈旧就置 nil),这里存的 at 是第一次看到的时刻。
               observedAt: Date(), isAutoDetect: stores.players.contains(.auto), now: Date(),
               isAccepted: { TrustedPlayers.isAccepted($0, trusted: FeatureSettingsStore.shared.trustedPlayers) }) {
            SettingsCard(cornerRadius: 18) {
                SettingsRow(
                    // 用真图标,跟隔壁两张卡同一份取图逻辑(AppIconResolver)。这张「发现未知播放器」
                    // 卡恰恰是最需要图标的一张:另外两张卡里的 App 用户本来就认识,这张问的是"这个你
                    // 没见过的 App 要不要信任",图标正是他判断"这是我刚在用的那个浏览器"最快的那条
                    // 线索,比 bundle id 那行小字快得多。
                    //
                    // 取不到(理论上不太可能:它此刻正在报播放,必然装着)才退回那个虚线问号 —— 那个
                    // 占位本身仍然是对的:"这个 App 是谁我们还不确定"。
                    icon: "questionmark.app.dashed",
                    iconImage: AppIconResolver.icon(forBundleID: seen.bundleID),
                    title: FeatureSettingsStore.appDisplayName(forBundleID: seen.bundleID) ?? seen.bundleID,
                    subtitle: unknownPlayerSubtitle(seen),
                    help: L10n.t("添加后与内置播放器相同：显示歌词，并计入收听记录")
                ) {
                    Button(L10n.t("添加到其他 App")) {
                        Task { await UnknownPlayerNotifier.trust(seen.bundleID) }
                    }
                }
            }
        }
    }

    /// 通知权限被拒时说出来。
    ///
    /// 「发现未知播放器」**只做系统通知、没有菜单栏兜底**,所以权限被拒时这个功能会完全
    /// 静默,而用户会把它理解成「它没检测到新播放器」。这一行是唯一能说清"不是没检测到,
    /// 是通知被关了"的地方。只在真的 .denied 时出现,不占常态版面。
    @ViewBuilder
    private var notificationDeniedCard: some View {
        if stores.players.contains(.auto), notificationsDenied {
            SettingsCard(cornerRadius: 18) {
                SettingsRow(
                    icon: "bell.slash",
                    title: L10n.t("新播放器提醒"),
                    subtitle: L10n.t("系统通知已关闭")
                ) {
                    Button(L10n.t("打开系统设置")) {
                        if let url = URL(string:
                            "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            ExternalOpener.open(url)
                        }
                    }
                }
            }
        }
    }

    /// 未知播放器卡的副标题:bundle id + 它此刻在放什么。放什么这件事很重要 —— 用户得靠它
    /// 判断"这是我的播放器"还是"某个网页视频"。
    private func unknownPlayerSubtitle(_ seen: MediaControlClient.UngatedNowPlaying) -> String {
        let what = [seen.artist, seen.title].filter { !$0.isEmpty }.joined(separator: " - ")
        if what.isEmpty { return seen.bundleID }
        return seen.bundleID + " · " + String(format: L10n.t("正在播放：%@"), what)
    }

    /// **这张卡总是显示,哪怕一条信任项都没有** —— 它是「添加 App…」唯一的入口。只在有信任项时
    /// 才显示的话就是鸡生蛋:没信任过任何 App → 没有地方点「添加」→ 只能回去被动等「自动识别」撞见。
    /// (网页那组踩过同一个坑,见 `addablePlatformBrowsers` 头注。)
    ///
    /// 格子跟另外两张卡是同一种方块格,别改回一行一条的 `SettingsRow` 列表:三组讲的是同一件事
    /// ("哪些 App 算播放器"),两种排版并置会读成两类不相干的设置。bundle id 这种只在排查时才看的
    /// 细节放进点开的气泡里(跟浏览器头像同一个套路),格子面上只留图标+名字。
    private var trustedPlayersCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("其他 App"), help: L10n.t("未在上方列出的 App 也可作为播放器：添加后将显示其正在播放的歌曲，并计入收听记录"))
            SettingsRawRow {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: PlayerPicker<EmptyView>.compactColumns, spacing: 8) {
                        // 按 bundle id 排序,别让格子顺序随 Dictionary 遍历顺序每次启动乱跳。
                        ForEach(stores.trustedPlayers.keys.sorted(), id: \.self) { bundleID in
                            trustedPlayerTile(bundleID: bundleID)
                        }
                        addTrustedPlayerTile
                    }
                    .frame(maxWidth: .infinity)
                    // 空列表时只剩一个「添加」格,得有一句话交代"加进来会怎样";有信任项时那几格本身就说明了。
                    if stores.trustedPlayers.isEmpty {
                        Text(L10n.t("添加的 App 与内置播放器相同：显示其正在播放的内容，并计入收听记录。可随时移除"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // 有没有信任项都留着:这里的 App 都没有逐个适配过。
                    Text(L10n.t("此类 App 未经专门适配，兼容性无法保证，部分功能可能不可用"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, -4)
        }
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.browserPopoverNotification)) { note in
            expandedTrustedBundleID = note.userInfo?["platform"] == nil ? note.object as? String : nil
        }
        // 挂在这张卡上,跟网页版那张卡的弹窗各挂各的(同一视图挂两个 `.alert` 只有一个生效)。
        .alert(
            L10n.t("无法添加"),
            isPresented: Binding(
                get: { trustedPlayerPickerError != nil },
                set: { if !$0 { trustedPlayerPickerError = nil } })
        ) {
            Button(L10n.t("好"), role: .cancel) { trustedPlayerPickerError = nil }
        } message: {
            Text(trustedPlayerPickerError ?? "")
        }
    }

    /// 哪一格正展开详情气泡。 跟 `expandedBrowserBundleID` 不同,这里**不需要**再搭一个
    /// platformID 去消歧:一个 bundle id 在这张网格里只出现一次,不存在同一个按钮被渲染两遍。
    @State private var expandedTrustedBundleID: String?

    /// 一格已信任的 App。图标用它自己的真图标(另外两张卡同一份 `AppIconResolver`),查不到才退回印章图标。
    /// 已信任 = 这个来源确实在生效,所以一律是选中样式;不信任的 App 压根不在这里。右上角的「…」提示点开有详情。
    private func trustedPlayerTile(bundleID: String) -> some View {
        Button { expandedTrustedBundleID = bundleID } label: {
            CompactTileLabel(title: displayNameForTrusted(bundleID)) {
                Self.appIconView(bundleID: bundleID, size: 26, fallbackSymbol: "checkmark.seal")
            }
            .compactTileChrome(isSelected: true)
            .compactTileCorner {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14, height: 14)
            }
        }
        .buttonStyle(.plain)
        // bundle id 直接当 tooltip:排查时最常要看的就是它,指一下就有,不必先点开气泡。
        .help(bundleID)
        .popover(isPresented: Binding(
            get: { expandedTrustedBundleID == bundleID },
            set: { if !$0 { expandedTrustedBundleID = nil } }
        )) {
            trustedPlayerPopover(bundleID: bundleID)
        }
    }

    /// 「添加 App…」那一格。它是主动添加**唯一**的入口,不能跟着"有没有信任项"隐藏
    /// (见 `trustedPlayersCard` 头注)。没选中样式(只有一圈细线),跟旁边亮着的已信任格子一眼分得开。
    private var addTrustedPlayerTile: some View {
        Button { chooseTrustedPlayerFromApplications() } label: {
            CompactTileLabel(title: L10n.t("添加 App…"), dimmed: true) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .compactTileChrome(isSelected: false)
        }
        .buttonStyle(.plain)
        .help(L10n.t("从「应用程序」中选择，无需等待其开始播放"))
        // 手挂高亮:自动挂高亮+滚进视野的是 `SettingsRow`/`SettingsCardHeader`,这一格是自绘的,
        // 不挂的话搜到「添加 App…」只会跳到这一页、既不高亮也不滚动。
        .settingsSearchHighlight(title: L10n.t("添加 App…"))
    }

    /// 点一格弹出的详情气泡:图标+名称+bundle id,底下是「移除」。
    ///
    /// 排版和"移除放在最底下"这个位置都跟浏览器头像那个气泡(`browserPermissionPopover`)
    /// 一致 —— 两张卡在同一段里,点开长得不一样会被当成两种不同的东西。
    private func trustedPlayerPopover(bundleID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Self.appIconView(bundleID: bundleID, size: 24, fallbackSymbol: "checkmark.seal")
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayNameForTrusted(bundleID)).font(.system(size: 13))
                    // bundle id 可选中:它的用处就是被复制出去(贴进 issue、跟 features.json
                    // 里那份对一对)。提醒 `.fixedSize(vertical:)` 别删,理由同
                    // `browserPermissionPopover` 里那条:NSPopover 的尺寸协商会把多行压成一行加省略号。
                    Text(bundleID)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = BrowserPairing.pageReadingNote(forBundleID: bundleID, name: displayNameForTrusted(bundleID)) {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            HStack {
                Button(L10n.t("移除")) {
                    expandedTrustedBundleID = nil
                    untrustPlayer(bundleID)
                }
                .buttonStyle(.glassIcon())
                .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    /// 取消信任一个 App。
    ///
    /// **取消信任必须连带解除它的所有平台配对**。
    ///
    /// 「信任」和「配对」是两个存储(features.json 的 trusted_players /
    /// AppSettings 的 browserPlatformPairs)。只动前者会漂出一个**看着在工作、
    /// 其实全程被丢弃**的状态:浏览器还挂在「网页播放器」卡里、探针照常跑,
    /// 但它的播放因为不在信任列表里被整条丢掉,"发现未知播放器"那张卡还会
    /// 重新冒出来。
    ///
    /// 方向是**单向**的:取消信任 → 一并解除配对(不信任它,配对就没有
    /// 任何意义);而「移除配对」**不**取消信任 —— 信任的语义比配对宽
    /// (它还管"这个 App 的播放算不算数"),而且一个浏览器可能配了多个
    /// 平台,退出其中一个不代表不要它了。
    private func untrustPlayer(_ bundleID: String) {
        Task {
            await FeatureSettingsStore.shared.untrust(bundleID: bundleID)
            unpairBrowserEverywhere(bundleID)
        }
    }

    /// 「添加播放器…」那条路要说的话。nil = 没有待展示的失败。
    @State private var trustedPlayerPickerError: String?

    /// 从「应用程序」里挑一个 App,直接加进信任列表。
    ///
    /// 为什么要有这个主动入口:在此之前唯一的入口是**被动**的 —— 只有「自动识别」恰好撞见
    /// 某个未知 App **正在报 Now Playing**(还带 15 秒陈旧过滤)时,设置页才冒出一张发现卡。
    /// 错过那一刻就得回那个 App 里再放一首歌、再切回设置页等它出现;而用户决定"我要用它听歌"
    /// 的那一刻,往往恰恰是还没开始播的时候。
    ///
    /// 选完之后跟被动信任**完全同权**(显示 + 打卡),走的也是同一个 `trust` —— 这里只是多
    /// 一条到达它的路,没有第二套语义。
    private func chooseTrustedPlayerFromApplications() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择 Lyrimuse 应视为播放器的 App")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            trustedPlayerPickerError = L10n.t("无法读取该应用的标识，请选择其他应用")
            return
        }
        // 按界面语言取 App 名(本地化过、跟用户在「应用程序」里看到的一致),永不带 `.app`
        // —— 而不是 bundle id、文件名或 displayName(开了「显示所有扩展名」会带后缀)。
        let name = LocalizedAppName.name(bundleURL: url, uiLanguage: L10n.current)
            ?? url.deletingPathExtension().lastPathComponent
        switch TrustedPlayers.manualTrustOutcome(
            bundleID: PlayerBundleAliases.canonical(bundleID),
            trusted: stores.trustedPlayers,
            selfBundleID: Bundle.main.bundleIdentifier
        ) {
        case .itself:
            trustedPlayerPickerError = L10n.t("这是 Lyrimuse 本身")
        case .builtin(let player):
            trustedPlayerPickerError = String(
                format: L10n.t("「%@」已是内置播放器，在上方「音乐 App」中勾选即可"),
                player.displayName)
        case .alreadyTrusted:
            trustedPlayerPickerError = String(format: L10n.t("「%@」已在列表中"), name)
        case .addable:
            Task { await UnknownPlayerNotifier.trust(bundleID) }
        }
    }

    /// 已信任项的显示名:优先用当初存下来的那份(引擎也用它当 ListenBrainz 标签),
    /// 空串(当初反查不到)时现查一次,还是查不到就退回 bundle id。
    private func displayNameForTrusted(_ bundleID: String) -> String {
        if let stored = stores.trustedPlayers[bundleID], !stored.isEmpty { return stored }
        return FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID
    }

    // MARK: - 浏览器歌词同步权限(平台与浏览器配对模型)

    /// 本体在 `BrowserPairing.addableBrowsers`(引导页那一步共用)——"信任是候选的一个来源、
    /// 不是候选的前提"这条规则记在那边的头注里。
    private func addablePlatformBrowsers(platformID: String) -> [String] {
        BrowserPairing.addableBrowsers(platformID: platformID)
    }

    /// 「从应用程序里选…」那条路失败时要说的话。nil = 没有待展示的失败。
    @State private var browserPickerError: String?

    /// 让用户自己从 /Applications 里挑一个浏览器。
    ///
    /// 为什么需要这条路:`knownBrowserBundleIDs` 只默认列内置那几个,而那不是 UI 偷懒 ——
    /// 默认名单只收验证过的浏览器。Chrome Canary / Chromium / 各种 Beta 通道
    /// 其实都是 Chrome 的分支、继承了同一份脚本字典,本来就驱得动,只是没人验过它们。
    ///
    /// 本体在 `BrowserPairing.chooseFromApplications`(引导页「配对浏览器」那一步共用同一份)
    /// —— 那边的头注记着"必须真的驱得动才收下"这条判据和它的理由。这里只负责把返回的错误
    /// 文案接到这一页的 `.alert` 上。
    private func chooseBrowserFromApplications(platformID: String) {
        browserPickerError = BrowserPairing.chooseFromApplications(
            platformID: platformID,
            revealPairing: { bundleID in
                expandedBrowserBundleID = bundleID
                expandedBrowserPlatformID = platformID
            },
            automationDidResolve: { automationRefreshTick &+= 1 })
    }

    /// 把"用户自己从应用程序里挑过这个浏览器"这件事记下来,让它此后出现在「+」菜单里。
    ///
    /// 双写:AppSettings 负责持久化,`BrowserAutomationPermission` 负责让本次运行立刻认它
    /// (同 `pairBrowser` 那条注释里的模式)。只写一边的话要么关了 App 就忘,要么这次加完
    /// 头像点开还是"不支持"。
    ///
    /// **内置名单里的直接跳过**:它们本来就默认展示,再记一份是冗余状态,而
    /// `addablePlatformBrowsers` 拼菜单时又要把它们从手动那段里滤掉,两处口径容易走散。
    /// 反过来,**不在内置名单、但 `family(...)` 本来就认识的必须记**,否则选完之后仍不出现在
    /// 「+」菜单里。
    /// 本体在 `BrowserPairing`(引导页那一步也要用),这里只转发。
    private func rememberManualBrowser(_ bundleID: String, family: BrowserAutomationPermission.Family) {
        BrowserPairing.rememberManualBrowser(bundleID, family: family)
    }

    /// 本体在 `BrowserPairing.trustAndPair`(引导页「配对浏览器」那一步共用同一份)——
    /// 那个函数体里的**顺序**是硬要求(配对先写、信任后跑、引擎族要在配对之前落盘、气泡
    /// 必须让出一拍再开),完整理由都在那边的头注里。
    ///
    /// 这里只把设置页**自己的**两个 UI 反应接进去:配对完展开那个浏览器的权限气泡,以及
    /// 系统授权有结果之后强制重算同步现读的权限状态。
    private func trustAndPairBrowser(_ bundleID: String, platformID: String) {
        BrowserPairing.trustAndPair(
            bundleID, platformID: platformID,
            revealPairing: {
                expandedBrowserBundleID = bundleID
                expandedBrowserPlatformID = platformID
            },
            automationDidResolve: { automationRefreshTick &+= 1 })
    }

    /// 请求过系统授权之后要求**重查一次**浏览器实时状态(见 `refreshBrowserLiveStatus`):
    /// 系统层面的权限变化没有 @Published 可依赖,靠这个计数器的 onChange 去触发后台重查。
    /// 它的语义是"触发后台重查",不是"强制重算 body、body 里同步现读"——后者会阻塞主线程。
    @State private var automationRefreshTick = 0

    /// 一个浏览器此刻的三样实时状态。**只由 `refreshBrowserLiveStatus` 在后台查、回主线程写**,
    /// body 里的任何判定(`browserJSLikelyWorking` / `browserSetupIncomplete` /
    /// `browserPermissionPopover`)都只读这份缓存。
    struct BrowserLiveStatus: Equatable {
        /// 浏览器自己那道「允许 Apple Events 里的 JavaScript」开关(读 Chromium 的 Preferences
        /// 文件 / Safari 的 CFPreferences —— 是**磁盘 I/O**)。
        var jsSwitch: BrowserAutomationPermission.Status
        var running: Bool
        /// 系统自动化(TCC)授权。nil = 浏览器没在跑、或这次查询超时,查不出来 —— **不能**显示成
        /// 未授权,那是假阴性,见 `MusicAutomationPermission.check(bundleID:askIfNeeded:)` 头注。
        var automation: MusicAutomationPermissionStatus?
    }
    @State private var browserLiveStatus: [String: BrowserLiveStatus] = [:]
    /// 本机装了的浏览器网页应用的宿主:平台 id → 宿主 bundle id(`BrowserWebApp.installed`)。跟 `browserLiveStatus` 同一拍在后台扫。
    /// 这些宿主不用配对也会被驱动,平台格里照样摆出它们的头像,让只用网页应用的人也看得到两道门的状态。见 02 章决策 284。
    @State private var webAppHosts: [String: Set<String>] = [:]
    @State private var browserLiveStatusInFlight = false
    /// 查着的时候又来了一次刷新请求(配对表变了、自动化授权刚有结果):当前这轮查完再补一轮,不直接丢掉 ——
    /// 丢掉的话刚配对的浏览器那个气泡前几秒一直显示「无法确认状态 / 没在运行」。
    @State private var browserLiveStatusRerun = false
    /// 切回 App 之后补的那一拍延迟刷新。只留一个:连着切几次不叠加,离开这一页也收掉。
    @State private var delayedAutomationRecheck: Task<Void, Never>?

    /// 把浏览器卡片要显示的实时状态**一次性在后台查完**,回主线程写进 `browserLiveStatus`。
    ///
    /// **不要把这些查询搬回 view body**。`browserSetupIncomplete` / `browserJSLikelyWorking` /
    /// `browserPermissionPopover` 底下是 `MusicAutomationPermission.check`
    /// (`AEDeterminePermissionToAutomateTarget` → `semaphore_wait_trap`,跨进程问 tccd,单次
    /// 3–48ms、中位 4ms)和 `BrowserAutomationPermission.status`(读 Chromium Preferences 文件)。
    /// 配了 4 个浏览器时每个平台卡片各画一遍 = 每次 body 重算 4–8 次 IPC、主线程阻塞 20–380ms,
    /// 表现为"设置页切分页有延迟、不跟手"。
    ///
    /// 查和画必须拆开:查在后台、画只读缓存。什么时候重查:进入页面、每 2 秒一拍(跟页面既有
    /// 的心跳同频,在后台跑,4 个浏览器 ×4ms 无感)、切回 App、请求过授权之后
    /// (`automationRefreshTick`)、配对表变了。同一时刻最多一次在飞。
    ///
    /// 在不在跑也在后台判:浏览器开着时 `PlayerProcess` 头一回要同步问 launchservicesd,没开着时翻一遍内核进程表。
    /// 见 02 章决策 262。
    private func refreshBrowserLiveStatus() {
        guard !browserLiveStatusInFlight else {
            browserLiveStatusRerun = true
            return
        }
        // Firefox 系没有这两道门;读不到网页的浏览器只显示一句说明,状态用不上。
        let pairedIDs = Set(stores.browserPlatformPairs.values.flatMap { $0 })
            .filter { !BrowserExtensionBridge.isExtensionBrowser($0) && !BrowserAutomationPermission.blocksPageReading(bundleID: $0) }
        browserLiveStatusInFlight = true
        Task {
            var (fresh, webApps) = await Task.detached(priority: .utility) {
                () -> ([String: BrowserLiveStatus], [String: Set<String>]) in
                let webApps = BrowserWebApp.hostsByPlatform(BrowserWebApp.installed())
                var out: [String: BrowserLiveStatus] = [:]
                let table = PlayerProcess.ProcessTable()
                for id in pairedIDs.union(webApps.values.flatMap { $0 }) {
                    out[id] = BrowserLiveStatus(
                        jsSwitch: BrowserAutomationPermission.status(forBundleID: id),
                        running: MusicAutomationPermission.isRunning(bundleID: id, table: table),
                        automation: nil)
                }
                return (out, webApps)
            }.value
            // 目标没在跑时 check 查不出真实状态(会落进 procNotFound 被当成"还没问过"),
            // 干脆不问,留 nil 表示"查不到"。
            for id in fresh.keys where fresh[id]?.running == true {
                fresh[id]?.automation = await MusicAutomationPermission.status(bundleID: id, askIfNeeded: false)
            }
            browserLiveStatusInFlight = false
            if webApps != webAppHosts { webAppHosts = webApps }
            if fresh != browserLiveStatus { browserLiveStatus = fresh }
            if browserLiveStatusRerun {
                browserLiveStatusRerun = false
                refreshBrowserLiveStatus()
            }
        }
    }

    /// 显式请求某个浏览器的系统自动化授权。跟配对时那次的区别只有一个:**允许后台启动**
    /// 那个浏览器(`launchIfNeeded: true`)—— 用户是主动点的这个按钮,把目标拉起来是完成
    /// 他这个请求所必需的一步,不是顺带的副作用。
    private func requestBrowserAutomation(bundleID: String) {
        Task {
            _ = await MusicAutomationPermission.requestWithTimeout(
                bundleID: bundleID, launchIfNeeded: true)
            automationRefreshTick &+= 1
        }
    }

    /// 「+」菜单:每条只写浏览器名;里面有还没加进「其他 App」的,最下面说一次选了会一并加进去。别拼在每条后面:
    /// 浮层一行放不下,会截在名字中间。
    private func addBrowserMenuEntries(_ addable: [String], platformID: String) -> [SettingsGlassMenuEntry] {
        var entries: [SettingsGlassMenuEntry] = addable.map { bundleID in
            .action(FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID) { trustAndPairBrowser(bundleID, platformID: platformID) }
        }
        entries += [.divider, .action(L10n.t("从应用程序中选择…")) { chooseBrowserFromApplications(platformID: platformID) }]
        if addable.contains(where: { stores.trustedPlayers[$0] == nil }) {
            entries.append(.note(L10n.t("选择后同时添加到「其他 App」")))
        }
        return entries
    }

    // 配对/取消配对都走同一套"改 AppSettings(持久化)+ 同步进
    // BrowserPositionProbe.shared(让探针立刻生效)"双写,跟 romanizationScripts 那一档
    // 完全同一个模式(见 AppSettings.browserPlatformPairs 注释)——只写一边的话,要么关了
    // App 就忘,要么改了要等下次启动才生效。
    /// 本体在 `BrowserPairing.pair`,这里只转发。
    private func pairBrowser(_ bundleID: String, platformID: String) {
        BrowserPairing.pair(bundleID, platformID: platformID)
    }

    /// 把这个浏览器从**所有**平台的配对里摘掉。取消信任时用,理由见那个按钮上的提醒。
    private func unpairBrowserEverywhere(_ bundleID: String) {
        var pairs = stores.browserPlatformPairs
        var changed = false
        for (platformID, ids) in pairs where ids.contains(bundleID) {
            var next = ids
            next.remove(bundleID)
            if next.isEmpty { pairs.removeValue(forKey: platformID) } else { pairs[platformID] = next }
            changed = true
        }
        // 相等守卫:@Published 是 willSet 语义,等值赋值照样广播 objectWillChange。
        guard changed else { return }
        AppSettings.shared.browserPlatformPairs = pairs
        BrowserPositionProbe.shared.platformBrowserPairs = pairs
        forgetManualBrowserIfUnpaired(bundleID)
    }

    /// 用户手动挑进来的浏览器,**最后一个配对也被移除时一起忘掉**。
    ///
    /// 不忘的话它会**永远**留在「+」菜单里:`manualBrowserFamilies` 全仓只有一处写入
    /// (`chooseBrowserFromApplications`),删除只有这一处 —— 少了它,用户试着加过一个浏览器
    /// 就再也拿不掉了。
    ///
    /// 只在**这一次用户主动移除配对**时做,不做启动时的批量清理 —— 后者是在用户没做任何
    /// 动作的时候替他删状态,跟"卸载了的浏览器保留配对记录"那条既有原则冲突(见
    /// `browserPlatformCard` 头注)。
    ///
    /// 判据是"一个配对都不剩"而不是"移除了这个平台的配对":同一个浏览器可以配多个平台,
    /// 只撤掉其中一个的时候它显然还要留着。手动加进来的浏览器一加进来就**同步**被配对了
    /// (`chooseBrowserFromApplications` → `trustAndPairBrowser` → `pairBrowser`,后者不在
    /// await 之后),所以不存在"刚加完还没配上"这个中间态被误清的窗口。
    ///
    /// 忘掉的成本很低:再要它时「从应用程序中选择…」重新挑一次即可 —— 这份字典存的本来就是
    /// 一个**判定结果的缓存**(那个 App 的引擎族),不是用户精心配的偏好。
    /// 本体在 `BrowserPairing.forgetManualBrowserIfUnpaired`,这里只转发。
    private func forgetManualBrowserIfUnpaired(_ bundleID: String) {
        BrowserPairing.forgetManualBrowserIfUnpaired(bundleID)
    }

    /// 本体在 `BrowserPairing.unpair`(引导页那一步共用),这里只转发。
    private func unpairBrowser(_ bundleID: String, platformID: String) {
        BrowserPairing.unpair(bundleID, platformID: platformID)
    }

    /// 哪个浏览器的头像正在展开详情气泡——同一时间只有一个,点另一个头像会先收起上一个
    /// (`.popover` 各自绑定自己的 bool,靠这两个共享的可选值天然互斥)。
    ///
    /// **必须跟 `expandedBrowserPlatformID` 成对使用,单靠 bundleID 不够**:同一个浏览器
    /// 可以配对给多个平台(比如 Arc 同时挂在 YouTube Music 和 Spotify 两张卡下面),
    /// `browserAvatarButton` 会为同一个 bundleID 渲染出两个头像按钮。只判
    /// `expandedBrowserBundleID == bundleID` 的话,两张卡上的头像会同时满足呈现条件 ——
    /// SwiftUI 实际只呈现其中一个,而选中的是哪一个不受调用方控制,表现就是气泡挂错了卡。
    /// bundleID 本身不足以定位"是哪张卡上的哪个头像",必须搭配 platformID。
    @State private var expandedBrowserBundleID: String?
    @State private var expandedBrowserPlatformID: String?

    /// 跳广告开关在「网页版」卡里出现:YouTube Music 配了(且装着)浏览器,或装了它的网页应用。都没有就没有探针、也就没有广告可跳。
    /// Firefox 系浏览器同样算:跳过键放没放出来由扩展的 `ytmSkipGate` 读(`YouTubeMusicAdSkipper`)。
    private var webAdSkipShown: Bool {
        !(stores.browserPlatformPairs["youtubeMusic"] ?? [])
            .union(webAppHosts["youtubeMusic"] ?? [])
            .filter({ BrowserAutomationPermission.isInstalled(bundleID: $0) })
            .isEmpty
    }

    /// 同一个开关也管 Pear Desktop 的广告:网页版卡里没有它、又在用 Pear(勾了或自动识别,且装着)时,
    /// 放在「音乐 App」卡底部。同一页只出现一份。
    private var pearAdSkipShown: Bool {
        !webAdSkipShown
            && (stores.players.contains(.pearDesktop) || stores.players.contains(.auto))
            && InstalledPlayersCache.current().contains(.pearDesktop)
    }

    // 网页版这张卡管的是"浏览器自己加的第二道 JS 执行开关"(跟「权限与服务」里的系统级
    // Automation/TCC 授权是两码事,见 BrowserAutomationPermission 头注)。
    //
    // **展示条件是"这台机器上装了受支持的浏览器",不是"已经信任过某个浏览器"**。
    // 「+」菜单走的是 `trustAndPairBrowser`,**不要求先信任** —— 选一个没信任过的浏览器会
    // 一步自动信任+配对。也就是说这一组是"信任这件事本身的入口",不是"信任之后才用得上的
    // 配置面板"。拿"已信任"当条件会制造**鸡生蛋**:没信任过任何浏览器 → 这张卡不显示 →
    // 界面上没有任何地方能发起信任。一台只装了 Firefox 的机器仍然不显示这张卡。
    //
    // 模型是显式的"平台与浏览器配对":按 `BrowserPositionProbe.supportedPlatforms` 逐个平台
    // 一格,没配对过的浏览器完全不会触发后台探测(见 BrowserPositionProbe.kickIfNeeded)。
    @ViewBuilder
    private var webPlayersCard: some View {
        // 走 `knownBrowserBundleIDs` + 用户手动加过的那批,判据跟 `addablePlatformBrowsers`
        // 里那一道完全同源 —— 那边能列出候选,这边就该把这张卡显示出来,两处不该有分歧。
        let anySupportedInstalled = (BrowserAutomationPermission.knownBrowserBundleIDs
            + Array(stores.manualBrowserFamilies.keys))
            .contains { BrowserAutomationPermission.isInstalled(bundleID: $0)
                        && BrowserAutomationPermission.family(forBundleID: $0) != nil }
            || !BrowserExtensionBridge.browserBundleIDs().isEmpty
        let showsAdSkip = webAdSkipShown
        let platforms = BrowserPositionProbe.supportedPlatforms
        let columns = PlayerPicker<EmptyView>.compactColumnCount
        if anySupportedInstalled {
            SettingsCard(cornerRadius: 18) {
                SettingsCardHeader(title: L10n.t("网页版"), help: L10n.t("在浏览器中播放时同样可显示歌词。点按「+」配对所用浏览器，播放进度直接从网页读取，切歌后立即同步"))
                SettingsRawRow {
                    // 平台格跟「音乐 App」卡的方块格同宽;跳广告只管网页版 YouTube Music,放在同一行剩下的列里。
                    // 平台数 + 1 要不超过列数,超了就得把面板挪到下一行。
                    EqualColumnsRow(columns: columns, spacing: 8) {
                        ForEach(platforms) { platform in
                            browserPlatformCard(platform: platform)
                        }
                        if showsAdSkip {
                            YouTubeMusicAutoSkipRow(refreshTick: automationRefreshTick, asPanel: true)
                                .columnSpan(columns - platforms.count)
                        }
                    }
                }
                // 卡头下面直接是格子,收一点间距(同「音乐 App」卡)。
                .padding(.top, -4)
            }
            // 挂在整张卡上,不是挂在每个平台格上:`browserPickerError` 只有一个,每格各挂一个 `.alert`
            // 绑同一个状态,一次失败会同时触发多个弹窗。
            .alert(
                L10n.t("无法使用该应用"),
                isPresented: Binding(
                    get: { browserPickerError != nil },
                    set: { if !$0 { browserPickerError = nil } })
            ) {
                Button(L10n.t("好"), role: .cancel) { browserPickerError = nil }
            } message: {
                Text(browserPickerError ?? "")
            }
            // **回到 Lyrimuse 时重新读一次浏览器那两道门的状态**。
            //
            // 这张卡的状态都是现读的(浏览器那道 JS 开关读它自己的配置文件、系统自动化授权读 TCC),
            // 没有 `@Published` 可依赖 —— 用户按指引去浏览器菜单勾上开关再切回来,不重读的话界面不变。
            // 「App 重新变成活跃」正是这条流程的天然节拍(去浏览器操作必然要切走再切回),也同时覆盖
            // 「系统设置 → 自动化」那一道。这里只让状态重读,不跑自检(自检有子进程开销,由用户点「重新检测」)。
            .onReceive(NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification)) { _ in
                automationRefreshTick &+= 1
                // 再补一拍:Chromium 那道开关勾完不是立刻写盘(偏好走批量延迟提交),两三秒就切回来时文件里
                // 多半还是旧值。12 秒是留余量的兜底值,不是量出来的常数;要立刻确认用气泡里的「重新检测」,
                // 它直接执行一段 JavaScript、不看文件。
                delayedAutomationRecheck?.cancel()
                delayedAutomationRecheck = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    guard !Task.isCancelled else { return }
                    automationRefreshTick &+= 1
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.browserPopoverNotification)) { note in
                let platformID = note.userInfo?["platform"] as? String
                expandedBrowserBundleID = platformID == nil ? nil : note.object as? String
                expandedBrowserPlatformID = platformID
            }
            .onDisappear {
                delayedAutomationRecheck?.cancel()
                delayedAutomationRecheck = nil
            }
        }
    }

    /// 一个网页平台一格:平台图标 + 名字,下面一排配对的浏览器头像和「+」。外壳跟另外两张卡的方块格同一套。
    ///
    /// 配对了至少一个浏览器就是选中样式 —— "匹配结果"不是一个新的独立开关,而是直接复用"配了/没配"这个状态
    /// (配对本身就是显式的用户动作)。配对的浏览器无论开没开「自动识别」都会被采纳
    /// (见 MediaControlClient.fetchMultiSelectedSnapshot),所以高亮如实反映"这确实是一个会生效的来源"。
    /// 整格不是一个 `Button`(配对的是一组浏览器,不是单选一个),只有头像和「+」各自可点,所以关掉悬停底。
    private func browserPlatformCard(platform: BrowserPositionProbe.BrowserMusicPlatform) -> some View {
        // 已配对的头像也要过 `isInstalled` 这道门:配对过、后来把那个浏览器卸载了,不过滤的话会一直留
        // 一个取不到图标的虚线方框,点开还给一份无意义的权限状态。
        //
        // **只是不显示,配对记录原样留在 `browserPlatformPairs` 里** —— 装回来自动恢复,用户不用重配
        // (跟「指定的屏幕拔掉后回落到自动、插回来即恢复」同一个口径,见 05-notch.md「显示于」)。
        // 也因此**不要**顺手在这里 `unpairBrowser` 去"清理" —— 那会把用户的配置替他删掉。
        let pairedBundleIDs = (stores.browserPlatformPairs[platform.id] ?? [])
            .filter { BrowserAutomationPermission.isInstalled(bundleID: $0) }
            .sorted()
        // 装了这个平台网页应用的宿主浏览器,已经配对过的不重复摆。
        let webAppHostIDs = (webAppHosts[platform.id] ?? [])
            .subtracting(pairedBundleIDs)
            .filter { BrowserAutomationPermission.isInstalled(bundleID: $0) }
            .sorted()
        let addable = addablePlatformBrowsers(platformID: platform.id)
        let about = PlayerChoiceCard.about(webPlatform: platform.id)
        return VStack(spacing: 6) {
            CompactTileLabel(title: platform.displayName, dimmed: pairedBundleIDs.isEmpty && webAppHostIDs.isEmpty) {
                if let icon = WebPlatformIcon.image(platform.id) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 26, height: 26)
                }
            }
            // 悬停说明只挂图标和名字这一块、不挂整格:下面的头像和「+」有各自的提示,整格都挂会同时弹两个;
            // 头像的详情气泡开着时也不弹。见 14 章决策 116。
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityValue(about ?? "")
            .hoverNote(expandedBrowserPlatformID == platform.id ? nil : about)
            // 头像并排展示、不重叠 —— 负间距的"头像堆叠"看不出到底配了几个。
            HStack(spacing: 5) {
                ForEach(pairedBundleIDs, id: \.self) { bundleID in
                    browserAvatarButton(bundleID: bundleID, platformID: platform.id)
                }
                ForEach(webAppHostIDs, id: \.self) { bundleID in
                    browserAvatarButton(bundleID: bundleID, platformID: platform.id, viaWebApp: true)
                }
                // 「+」恒在,不要写成 `!addable.isEmpty` 才显示:内置候选全配完之后菜单里还有
                // 「从应用程序中选择…」这条路 —— 装的浏览器不在内置那四个里时恰恰最需要它。
                // 跟浏览器头像同为 22pt 的玻璃圆钮,不带下拉小箭头(会被当成旁边某个头像的角标)。
                SettingsGlassActionMenu(
                    systemImage: "plus",
                    height: 22,
                    help: L10n.t("配对浏览器"),
                    entries: addBrowserMenuEntries(addable, platformID: platform.id)
                )
            }
        }
        .compactTileChrome(isSelected: !pairedBundleIDs.isEmpty || !webAppHostIDs.isEmpty, highlightsOnHover: false)
    }

    /// - viaWebApp: 这个浏览器没配对、是因为装了这个平台的网页应用才摆出来的。气泡里没有「移除配对」,换成一句说明。
    private func browserAvatarButton(bundleID: String, platformID: String, viaWebApp: Bool = false) -> some View {
        Button {
            expandedBrowserBundleID = bundleID
            expandedBrowserPlatformID = platformID
        } label: {
            Self.appIconView(bundleID: bundleID, size: 18, fallbackSymbol: "app.dashed")
                // 角标是自动展开那条的**兜底**:气泡一关就再没有任何提示了,而"还差两步"
                // 这件事必须在卡片上长期看得见,否则用户关掉气泡就回到了原来那个"图标默默
                // 待在那儿、没人告诉我还要干嘛"的状态。
                .overlay(alignment: .topTrailing) {
                    if browserSetupIncomplete(bundleID: bundleID) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white, Color.orange)
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .buttonStyle(.glassIcon())
        .accessibilityLabel(displayNameForTrusted(bundleID))
        .help(BrowserPairing.pageReadingNote(forBundleID: bundleID, name: displayNameForTrusted(bundleID))
              ?? (browserSetupIncomplete(bundleID: bundleID)
              ? L10n.t("配置尚未完成，点按查看缺少的项目")
              : viaWebApp ? L10n.t("已配置，点按可查看") : L10n.t("已配置，点按可查看或移除")))
        .popover(isPresented: Binding(
            get: { expandedBrowserBundleID == bundleID && expandedBrowserPlatformID == platformID },
            set: { if !$0 { expandedBrowserBundleID = nil; expandedBrowserPlatformID = nil } }
        )) {
            if BrowserExtensionBridge.isExtensionBrowser(bundleID) {
                extensionBrowserPopover(bundleID: bundleID, platformID: platformID)
            } else {
                browserPermissionPopover(bundleID: bundleID, platformID: platformID, viaWebApp: viaWebApp)
            }
        }
    }

    /// 点头像弹出的详情气泡:图标+名称+两道门的状态+各自的下一步,底下是"移除配对"
    /// (需要时才出现)。
    ///
    /// 这个气泡要说清**两道**门,不是一道。浏览器歌词同步一共需要三样东西:①Lyrimuse
    /// 自己的信任列表(配对这个动作本身就写了)、②浏览器自己那道「允许 Apple Events 里的
    /// JavaScript」开关、③**系统的自动化(TCC)授权**。只显示②的话③对用户完全不可见 ——
    /// ③在界面上没有入口时只能等探针第一次真的发 Apple Event 时由系统被动弹出,体感就是
    /// "配对完没弹授权框,放歌的时候才弹"。
    private func browserPermissionPopover(bundleID: String, platformID: String, viaWebApp: Bool = false) -> some View {
        // 三样实时状态全部来自 `browserLiveStatus` 缓存(后台查好的),这里**不发任何 IPC、
        // 不读任何文件** —— 理由见 `refreshBrowserLiveStatus` 头注。还没查回来时按"查不到"
        // 显示,下一拍就会填上。
        let live = browserLiveStatus[bundleID]
        let status = live?.jsSwitch ?? .unknown
        // 目标没在跑时 `check` 查不出真实状态(会落进 procNotFound 被当成"还没问过"),
        // 所以用 nil 表示"查不到",**不能**显示成"未授权":那是假阴性,已经授权过的浏览器
        // 一关掉就会被说成没授权。
        let running = live?.running ?? false
        // **实时状态优先,查不到时才拿"自检通过过"当证据**。
        //
        // 自检做的是"真的让这个浏览器执行一段 JavaScript" —— 那条 Apple Event 发得出去,
        // 就**证明** TCC 自动化授权当时是通的(不通根本发不到浏览器那一步)。所以在浏览器
        // 没在运行、`check` 查不到的时候,这个既成事实比一句「查不到」有用得多 —— 否则会
        // 同时出现「✓ 已生效」和「请求系统授权」,自相矛盾。
        //
        // 但**浏览器在跑时一律以实时结果为准**,不许被这个既成事实盖过 —— 用户后来到
        // 系统设置里撤销授权是真会发生的(这个 App 是 ad-hoc 签名,下一次构建也会让授权
        // 失效),那时必须如实报 denied/notDetermined 并把按钮放出来。
        let liveAutomation: MusicAutomationPermissionStatus? = running ? live?.automation : nil
        let verifiedBefore = stores.browserJSVerifiedAt[bundleID] != nil
        let automation: MusicAutomationPermissionStatus? =
            liveAutomation ?? (verifiedBefore ? .authorized : nil)
        // 读不到网页的浏览器:两道门的状态、开关指引、检测、授权都换成一句说明,只留「移除配对」。
        let unreadableNote = BrowserPairing.pageReadingNote(forBundleID: bundleID, name: displayNameForTrusted(bundleID))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Self.appIconView(bundleID: bundleID, size: 24, fallbackSymbol: "app.dashed")
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayNameForTrusted(bundleID)).font(.system(size: 13))
                    // 每条状态说明都必须 `.fixedSize(horizontal: false, vertical: true)`,否则会被
                    // 截成一行加省略号。它们没有 `lineLimit`、按理该自己换行,离屏渲染也确实正常折行 ——
                    // 问题在 **NSPopover 的尺寸协商**:内容一高,浮层给的高度提议不够,SwiftUI 就把多行
                    // 压成一行加省略号。`fixedSize(vertical:)` 让 Text 报出折行后的真实高度并拒绝被压。
                    // 别删,也别改成 `lineLimit(1)` —— 这几句正是要读全的。
                    Text(unreadableNote ?? browserJSSwitchCaption(bundleID: bundleID, status: status))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if unreadableNote == nil {
                        Text(browserAutomationCaption(automation, live: liveAutomation != nil))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // 那道 JS 开关没确认开着时,给出**这个浏览器自己的**菜单路径 + 一个把它唤到
            // 前台的按钮。 路径逐个浏览器不一样,别写一份通用文案,见 browserManualEnableHint。
            if unreadableNote == nil, !browserJSLikelyWorking(bundleID: bundleID) {
                Text(browserManualEnableHint(bundleID: bundleID))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // **"勾完要重启浏览器"必须写出来**:这个开关是**启动时读一次**的,开和关两个
                // 方向都要重启才落实。(Chromium:在菜单里把开关关掉、配置文件当场变 false,而没
                // 重启的浏览器照样能执行 JS;Safari:勾上之后一直失败,退出重开就通了。)
                //
                // 单独一行、不并进上面那句路径:那句是"点哪",这句是"点完还要做什么",混在一起
                // 读者会以为是同一步的补充说明而略过 —— 而略过的代价正是那种"我明明开了却不 work"。
                Text(L10n.t("勾选后需退出并重新打开浏览器才能生效，此选项仅在浏览器启动时读取"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // 自检结果(点过才有)。 这是用户手动开完之后**唯一**能确认"做对了没有"的通路
                // —— Chromium 系那道开关的状态读不出来(要完全磁盘访问权限),所以上面那行状态
                // 永远是「无法确认状态」,没有这里就没有任何回显。
                if let r = browserSelfTestResults[bundleID] {
                    // 传 switchDisabled:让这行知道上面那行正在说什么,别各说各话
                    // (见 browserSelfTestCaption 的头注)。
                    Text(browserSelfTestCaption(r, switchDisabled: status == .disabled))
                        .font(.system(size: 11))
                        .foregroundStyle(r == .ok ? Color.green : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // 译名长的语言两颗并排放不下,换成上下排、跟下面那颗授权按钮一样靠右,别让按钮文字截断。
                ViewThatFits(in: .horizontal) {
                    HStack {
                        browserCheckButton(bundleID: bundleID)
                        Spacer()
                        browserOpenButton(bundleID: bundleID)
                    }
                    VStack(alignment: .trailing, spacing: 10) {
                        browserCheckButton(bundleID: bundleID)
                        browserOpenButton(bundleID: bundleID)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            // 已经配好了:不再摆一堆指引,只留结果 + 一个重新检测的入口(开关可能被用户
            // 后来关掉,得给他自己复核的通路)。
            if unreadableNote == nil, browserJSLikelyWorking(bundleID: bundleID) {
                if let r = browserSelfTestResults[bundleID] {
                    // 传 switchDisabled:让这行知道上面那行正在说什么,别各说各话
                    // (见 browserSelfTestCaption 的头注)。
                    Text(browserSelfTestCaption(r, switchDisabled: status == .disabled))
                        .font(.system(size: 11))
                        .foregroundStyle(r == .ok ? Color.green : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(L10n.t("重新检测")) { runBrowserSelfTest(bundleID: bundleID) }
                        .disabled(browserSelfTestRunning.contains(bundleID))
                    Spacer()
                }
            }
            if unreadableNote == nil, automation != .authorized {
                HStack {
                    Spacer()
                    if automation == .denied {
                        // 被拒绝之后官方没有 API 能再触发一次系统弹窗,只能引导去面板手动开。
                        Button(L10n.t("打开系统设置")) {
                            ExternalOpener.open(MusicAutomationPermission.systemSettingsURL)
                        }
                    } else {
                        Button(L10n.t("请求系统授权")) { requestBrowserAutomation(bundleID: bundleID) }
                    }
                }
            }
            Divider()
            if viaWebApp {
                Text(L10n.t("此浏览器中安装的网页 App 已自动识别，无需配对"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Button(L10n.t("移除配对")) {
                        unpairBrowser(bundleID, platformID: platformID)
                        expandedBrowserBundleID = nil
                        expandedBrowserPlatformID = nil
                    }
                    .buttonStyle(.glassIcon())
                    .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .padding(14)
        .frame(width: 300)
    }

    private func browserCheckButton(bundleID: String) -> some View {
        Button(L10n.t("检测是否已生效")) { runBrowserSelfTest(bundleID: bundleID) }
            .disabled(browserSelfTestRunning.contains(bundleID))
    }

    /// 抢焦点(`activates = true`)是对的:用户点它就是为了立刻去那个浏览器操作,跟 `ensureAppRunning` 那种后台预启动是两回事。
    private func browserOpenButton(bundleID: String) -> some View {
        Button(L10n.t("打开该浏览器")) {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
    }

    /// Firefox 系浏览器点头像的气泡:没有 JS 开关和系统授权,只讲扩展的状态;没连上过才给扩展商店的入口。
    private func extensionBrowserPopover(bundleID: String, platformID: String) -> some View {
        let status = extensionServer.status(for: bundleID)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Self.appIconView(bundleID: bundleID, size: 24, fallbackSymbol: "app.dashed")
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayNameForTrusted(bundleID)).font(.system(size: 13))
                    Text(BrowserExtensionServer.statusText(status))
                        .font(.system(size: 11))
                        .foregroundStyle(status == .connected ? Color.green : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if status == .missing {
                HStack {
                    Spacer()
                    Button(L10n.t("获取扩展…")) { BrowserExtensionServer.openAddonPage(in: bundleID) }
                }
            }
            Divider()
            HStack {
                Button(L10n.t("移除配对")) {
                    unpairBrowser(bundleID, platformID: platformID)
                    expandedBrowserBundleID = nil
                    expandedBrowserPlatformID = nil
                }
                .buttonStyle(.glassIcon())
                .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .padding(14)
        .frame(width: 300)
    }

    /// 自检结果与"正在检测"标记。 用 @State 而不是塞进某个 model:它是**这次点击的结果**,
    /// 关掉设置窗就该忘掉,不该持久化 —— 持久化就又造出一份会跟现实脱节的粘滞状态。
    @State private var browserSelfTestResults: [String: BrowserPositionProbe.SelfTestResult] = [:]
    @State private var browserSelfTestRunning: Set<String> = []

    /// 真的去试一次能不能执行 JavaScript。`selfTest` 会阻塞,
    /// 必须挪出主线程。
    private func runBrowserSelfTest(bundleID: String) {
        guard let family = BrowserAutomationPermission.family(forBundleID: bundleID) else { return }
        browserSelfTestRunning.insert(bundleID)
        browserSelfTestResults[bundleID] = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r = BrowserPositionProbe.selfTest(bundleID: bundleID, family: family)
            DispatchQueue.main.async {
                browserSelfTestRunning.remove(bundleID)
                browserSelfTestResults[bundleID] = r
                // 通过就**落盘**,让状态真正往前流转 —— 否则关掉设置窗一切归零,用户每次打开
                // 都看见「无法确认状态」、还得再检测一遍。
                //
                // 反过来,**明确的反证要把这条记录抹掉**:浏览器就开着、命令也发到它手上了,
                // 它却回绝(`blocked`)或干脆不回(`noReply`) —— 那"上次通过过"就是一句过期的话,
                // 留着它下次打开设置窗又会把"已配好"说回去(`browserJSLikelyWorking` 认这条记录),
                // 角标也跟着消失。
                // `noTab`/`failed` **不动**:那是"没法判定"(浏览器没开、脚本自身出错),不是
                // "判定为不行",不该拿它抹掉之前证明过的事实。
                var map = stores.browserJSVerifiedAt
                switch r {
                case .ok:
                    map[bundleID] = Date()
                    AppSettings.shared.browserJSVerifiedAt = map
                case .blocked, .noReply:
                    if map.removeValue(forKey: bundleID) != nil { AppSettings.shared.browserJSVerifiedAt = map }
                case .noTab, .failed:
                    break
                }
                // 成功就顺手刷一次上面那行系统授权状态 —— 自检能过说明 TCC 也是通的。
                automationRefreshTick &+= 1
            }
        }
    }

    /// - switchDisabled: 那道 JS 开关在**配置文件里**是不是关着的(= 上面
    ///   `browserJSSwitchCaption` 正在说「重启后就会失效」的那种状态)。
    ///
    /// 传它进来是为了**不让这张卡自己跟自己打架**:这两块状态各自都没错、答的却是两个
    /// 不同的问题 —— 上面那行读配置文件,说的是「**下次启动**会怎样」;这里是实测发一条
    /// JavaScript 过去,说的是「**现在**怎样」。开关关掉但浏览器还没重启时两者同时为真,
    /// 于是上面橙字说「重启后就会失效」、下面绿字说「✓ 已生效」,两句都对,读起来却是直接矛盾。
    ///
    /// 病根在「已生效」这三个字有歧义:用户读成「我刚勾的那个开关已经生效了」,而它实际
    /// 只想说「此刻驱动得动」。所以这一档换成明确带时效的措辞,让两块变成同一个故事的两半。
    /// 这跟 browserPermissionPopover 那处是同一类问题、同一个修法:**让互相矛盾的状态块
    /// 互相感知**。
    private func browserSelfTestCaption(_ r: BrowserPositionProbe.SelfTestResult,
                                        switchDisabled: Bool = false) -> String {
        switch r {
        case .ok:
            if switchDisabled {
                return L10n.t("✓ 当前可用，但仅在浏览器重启前有效：上述选项已关闭，重启后将失效")
            }
            return L10n.t("✓ 已生效，Lyrimuse 现在可以控制此浏览器")
        case .noTab: return L10n.t("此浏览器未运行，或未打开任何标签页。请打开浏览器并载入任意网页后再次检测")
        case .blocked: return L10n.t("尚未生效：浏览器拒绝了执行 JavaScript 的请求，请按上述路径确认该选项已勾选")
        case .noReply: return L10n.t("尚未生效：浏览器收到请求但未响应，可能是该选项尚未勾选（部分浏览器不报错，而是不作响应）。请按上述路径再次确认")
        case .failed(let msg): return String(format: L10n.t("检测未通过：%@"), msg)
        }
    }

    /// 浏览器自己那道 JS 开关此刻什么状态。
    ///
    /// Chromium 系读的是浏览器 profile 里的 `Preferences`,而**别的 App 读
    /// `~/Library/Application Support/<浏览器>/` 需要「完全磁盘访问权限」** —— 没给的话
    /// 这里恒为 `.unknown`。那不是坏了,是查不到,文案要如实说,别显示成"未开启"。
    private func browserJSSwitchCaption(bundleID: String, status: BrowserAutomationPermission.Status) -> String {
        switch status {
        case .enabled: return L10n.t("JavaScript 开关：已开启")
        case .disabled:
            // **文件和实测回答的是两个不同的问题,都对,不存在"以谁为准"**。文件说的是
            // 「**下次启动**会怎样」,实测说的是「**现在**怎样」—— Chromium 那道开关只在浏览器
            // 启动时读一次(见 BrowserAutomationPermission 头注),运行期间在菜单里改它,文件
            // 立刻变、运行中的浏览器**纹丝不动**(关的方向和开的方向都一样)。
            //
            // 所以两者不一致时**要给指引、不能报平安**:文件说关,意味着这个浏览器下次重启就会
            // 失效 —— 那是一次已经排好队的、必然到来的失效,正是最该提前告诉用户的事。
            // 别改成「以实测为准」,方向是反的。
            if browserJSProvenWorking(bundleID: bundleID) {
                return L10n.t("JavaScript 开关：已关闭。当前仍可使用是因为浏览器尚未重启，重启后将失效")
            }
            return L10n.t("JavaScript 开关：未开启")
        case .unknown:
            // 读不到文件时,**实测通过过**就是这里能拿到的最强证据,比"无法确认"有用得多。
            // 但措辞必须是"上次检测通过"而不是"已开启" —— 用户后来把开关关掉我们无从得知,
            // 断言当下就又成了一句会过期的谎(见 AppSettings.browserJSVerifiedAt 那段)。
            if let at = stores.browserJSVerifiedAt[bundleID] {
                return String(format: L10n.t("JavaScript 开关：上次检测通过（%@）"), SettingsDateText.relative(at))
            }
            return L10n.t("JavaScript 开关：无法确认（无法读取该浏览器的配置文件）")
        case .unsupported: return ""
        }
    }


    /// **有没有硬证据证明这个浏览器现在真的驱得动** —— 这一轮自检通过,或者以前某次通过过
    /// 并落了盘。后者是 Chromium 系在没有完全磁盘访问权限时唯一拿得到的证据。
    /// 抽出来是因为两个地方要用同一条判据:`browserJSLikelyWorking`(决定给不给指引)和
    /// `browserJSSwitchCaption`(决定那行状态怎么措辞),两边说的话必须一致。
    private func browserJSProvenWorking(bundleID: String) -> Bool {
        if browserSelfTestResults[bundleID] == .ok { return true }
        return stores.browserJSVerifiedAt[bundleID] != nil
    }

    private func browserJSLikelyWorking(bundleID: String) -> Bool {
        // 只读缓存,不读文件 —— 见 `refreshBrowserLiveStatus` 头注。还没查回来按 `.unknown`
        // 走,下面的逻辑对 unknown 本来就有处理(落回自检结果 / 落盘证据)。
        let status = browserLiveStatus[bundleID]?.jsSwitch ?? .unknown
        // **文件明确说"关"的时候一律算没配好,哪怕此刻实测还能用**。理由见
        // `browserJSSwitchCaption` 的 `.disabled` 分支:那预告了一次必然到来的失效(重启即生效),
        // 指引块挂在这个函数的 false 分支上,这时候正是最需要把菜单路径摆出来的时候。
        if status == .disabled { return false }
        // 其次看这一轮**真的试过**的结果 —— 它压过下面两条间接证据。文件里写着"开着"也不算数:
        // 同理,那说的是下次启动,不是现在。不然会出现最难受的一种界面:上面一行说「已开启」、
        // 下面一行说「检测没通过」,却一句指引都不给。
        // `noTab` 不算反证(浏览器没开着而已),落回间接证据。
        if let r = browserSelfTestResults[bundleID] {
            switch r {
            case .ok: return true
            case .blocked, .noReply, .failed: return false
            case .noTab: break
            }
        }
        if status == .enabled { return true }
        return stores.browserJSVerifiedAt[bundleID] != nil
    }

    /// **这个浏览器**打开那道开关的确切位置。
    ///
    /// 四家各不相同,而且**中英文不是同一条路径的直译**。出处(逐个从各自 App 包里的
    /// 本地化资源抠出来核对过):
    ///   - Chrome:`Google Chrome Framework.framework/.../{en,zh_CN}.lproj/locale.pak`
    ///     菜单栏标题英文 `View`、中文**「显示」**;子菜单 `Developer` / 「开发者」。
    /// Chrome **自己的帮助文案**里写的是「查看」,跟它自己的菜单栏对不上,别信它。繁体(zh_TW)
    ///     是「顯示方式 / 開發人員選項 / 允許 Apple 事件的 JavaScript」,不是简体的逐字转写。
    ///   - Edge:同样的 pak,英文 `View`、中文**「查看」**;子菜单 `Developer` / 「开发人员」。
    ///     跟 Chrome **两处都不同**,一份通用文案不可能同时对。
    ///   - Brave:`Brave Browser Framework.framework/.../{en,zh_CN,zh_TW}.lproj/locale.pak`,按字符串 ID
    ///     对(菜单栏标题 151、子菜单 162、开关 12465):简体与 Chrome 逐字相同「显示 / 开发者 /
    ///     允许 Apple 事件中的 JavaScript」,繁体是「顯示方式 / 開發人員選項 / 允許 Apple 事件的 JavaScript」。
    ///     Brave 自己帮助文案里写的「查看」同样跟它的菜单栏对不上。
    ///   - Arc:`Contents/Resources/Base.lproj/MainMenu.nib` 里是 `View` / `Developer` /
    ///     `Allow JavaScript from Apple Events`,而 `zh-CN.lproj/MainMenu.strings` 里
    ///     **没有**这几项 —— 也就是说中文系统下 Arc 这几个菜单**仍然显示英文**。
    ///   - Safari:压根不在菜单栏,在**设置**里(`DeveloperPreferences.strings`):
    ///     先在「高级」勾「显示网页开发者功能」(`Show features for web developers`),
    ///     设置里才会出现「开发」面板,里面才有「允许Apple事件中的JavaScript」(中文原文
    ///     就是不带空格的)。
    ///   - ego lite / Comet / Aside:标准 Chromium 分叉,菜单路径沿用 Chromium 基座那套
    ///     (与 Chrome 同一份 `locale.pak`),各语言照 Chrome 那条、只换 App 名。
    ///   - Whale:Chromium 系,但中文系统下界面仍是英文(两台机器实测),菜单
    ///     `View › Developer › Allow JavaScript from Apple Events`,照 Arc 办。
    ///   - Ardia:`DiaT` 系,菜单 `View › Developer › Allow JavaScript from Apple Events`,
    ///     词典只带 en 与 zh_hans(源码 `zh_hans.json`),简中系统下显示中文「显示 › 开发者 ›
    ///     允许来自 Apple 事件的 JavaScript」,其余语言显示英文。
    ///   - Vivaldi:不在菜单栏,在**设置**里「隐私与安全 › Apple 事件」,各语言标签取自
    ///     Vivaldi 语言包。
    ///
    /// 改文案前请回到各自 App 包里重新核一遍,别照记忆写。
    private func browserManualEnableHint(bundleID: String) -> String {
        switch bundleID {
        case "com.google.Chrome":
            // **别把"Chrome 自己的帮助文案写错了"那段考据加进用户文案里** —— 那是给维护者
            // 看的,写在 `browserManualEnableHint` 的头注里就够了;用户要的只是"点哪"。
            return L10n.t("在 Chrome 菜单栏中依次选择「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」")
        case "com.microsoft.edgemac":
            return L10n.t("在 Edge 菜单栏中依次选择「查看 › 开发人员 › 允许 Apple 事件中的 JavaScript」")
        case "com.brave.Browser":
            return L10n.t("在 Brave 菜单栏中依次选择「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」")
        case "company.thebrowser.Browser":
            return L10n.t("在 Arc 菜单栏中依次选择「View › Developer › Allow JavaScript from Apple Events」。Arc 的这些菜单项在中文系统下也显示为英文")
        case "com.apple.Safari":
            return L10n.t("Safari 的此选项位于设置中：先在「Safari 浏览器 › 设置 › 高级」中勾选「显示网页开发者功能」，设置中将出现「开发者」面板，再在其中勾选「允许Apple事件中的JavaScript」")
        case "com.vivaldi.Vivaldi":
            return L10n.t("Vivaldi 的此选项位于设置中：「设置 › 隐私与安全 › Apple事件 › 允许 Apple Events 的 JavaScript」")
        case "com.ardia.browser":
            return L10n.t("在 Ardia 菜单栏中依次选择「显示 › 开发者 › 允许来自 Apple 事件的 JavaScript」")
        case "com.citrolabs.ego.lite":
            return L10n.t("在 ego lite 菜单栏中依次选择「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」")
        case "ai.perplexity.comet":
            return L10n.t("在 Comet 菜单栏中依次选择「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」")
        case "com.naver.Whale":
            return L10n.t("在 Whale 菜单栏中依次选择「View › Developer › Allow JavaScript from Apple Events」。Whale 的这些菜单项在中文系统下也显示为英文")
        case "at.studio.AsideBrowser":
            return L10n.t("在 Aside 菜单栏中依次选择「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」")
        default:
            return L10n.t("在该浏览器的开发者菜单中开启「允许 Apple 事件中的 JavaScript」")
        }
    }

    /// 这个浏览器还没配置完吗 —— 决定头像上要不要挂角标。
    ///
    /// **只在"确定还没好"时才算未完成**。系统自动化授权那一档在浏览器没运行时**查不到**
    /// (见 `browserPermissionPopover` 里那段:`check` 会落进 procNotFound 被当成"还没问过"),
    /// 那种"不确定"**不算**未完成 —— 否则每次那个浏览器没开着,一个橙色感叹号就会挂在那儿,
    /// 而它什么问题都没有。宁可漏报也不误报:漏报的代价是用户点开才发现还差一步,误报的
    /// 代价是这个角标从此没人信。
    private func browserSetupIncomplete(bundleID: String) -> Bool {
        if BrowserExtensionBridge.isExtensionBrowser(bundleID) {
            return extensionServer.status(for: bundleID) == .missing
        }
        // 读不到网页的浏览器没有要补的步骤。
        if BrowserAutomationPermission.blocksPageReading(bundleID: bundleID) { return false }
        // 还没查回来先不亮角标:这个函数在每个头像的 overlay 里、每次 body 重算都会跑,第一帧
        // 亮一下再灭是最难看的那种闪烁。后台那一拍几毫秒就回来了。
        guard let live = browserLiveStatus[bundleID] else { return false }
        // 判据跟气泡里那条保持一致(`browserJSLikelyWorking`):实测通过过就算配好,
        // 否则 Chromium 系永远读不到配置文件、角标就永远挂着,那个角标也就没人信了。
        if !browserJSLikelyWorking(bundleID: bundleID) { return true }
        guard live.running else { return false }
        return live.automation != .authorized
    }


    /// 系统自动化授权那一行的说明。 nil ≠ 未授权 —— 见调用点那段。
    private func browserAutomationCaption(_ status: MusicAutomationPermissionStatus?,
                                          live: Bool = true) -> String {
        switch status {
        case .authorized:
            // 区分"此刻查到的已授权"和"上次自检时证明过" —— 后者不该冒充当下的读数。
            return live ? L10n.t("系统自动化授权：已授权")
                        : L10n.t("系统自动化授权：上次检测时已授权")
        case .denied: return L10n.t("系统自动化授权：已拒绝，需在系统设置中开启")
        case .notDetermined: return L10n.t("系统自动化授权：尚未授权")
        case nil: return L10n.t("系统自动化授权：此浏览器未运行，无法获取当前状态")
        }
    }

    /// 按 bundle id 取这个 App 的真图标,取不到才退回一个 SF Symbol。
    /// - fallbackSymbol: 取不到时画什么。浏览器那几处用 `app.dashed`(读作"这个 App 是谁
    ///   我们还不确定"),已信任那张卡用 `checkmark.seal`(那一格的语义是"信任过",不是"不确定")。
    /// 读图标的是 `InstalledAppIcon`,别改回在这里直接读:已信任格子把它放在 `CompactTileLabel` 的闭包里,
    /// 这一页观察缓存也换不上读好的图标(14 章决策 223)。
    private static func appIconView(bundleID: String, size: CGFloat,
                                    fallbackSymbol: String) -> some View {
        InstalledAppIcon(bundleID: bundleID) { Image(nsImage: $0).resizable() } fallback: {
            Image(systemName: fallbackSymbol)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
    }


    /// 「权限与服务」:所选播放器要的几项系统权限 + 歌词引擎的运行状态。
    ///
    /// 要用户处理的单独一张卡排最上面,没有就不出现;其余在第二张卡里,已授权的、播放器没在运行判断不了的各收成一行,
    /// 点开看每一家(分组见 `PermissionBoard`)。
    ///
    /// 权限行只在用得到时出现(所选播放器需要、且这台 Mac 装了;各自的判据见下面几段)。不需要时
    /// **不显示**,别改成一行"无需额外授权"的确认 —— 只为了说"这里没事"的行会稀释真正要人动手的那几行。
    /// 引擎那一行总在:在跑时在第二张卡最上面,没在跑时在第一张卡。
    private var permissionsCard: some View {
        let automationTargets = automation.visiblePlayers(for: stores.players)
        let diskTargets = fullDiskAccess.visiblePlayers(for: stores.players)
        let accessibilityTargets = accessibility.visiblePlayers(for: stores.players)
        let showsLXOpenAPI = (stores.players.contains(.lxMusic) || stores.players.contains(.auto))
            && InstalledPlayersCache.current().contains(.lxMusic)
        let showsPearAPI = (stores.players.contains(.pearDesktop) || stores.players.contains(.auto))
            && InstalledPlayersCache.current().contains(.pearDesktop)
        let showsYtmRsRemote = (stores.players.contains(.ytmRs) || stores.players.contains(.auto))
            && InstalledPlayersCache.current().contains(.ytmRs)
        let layout = permissionLayout(automation: automationTargets, disk: diskTargets, accessibility: accessibilityTargets)
        // 引擎状态还没读到时不算没在跑,不然进页时这张卡会闪一下;App 自己重启引擎造成的也不算,不然那一行会跳进
        // 「需要处理」再跳回(14 章决策 390)。
        let engineNeedsAttention = engineStateLoaded && !shownEngineState.isRunning && !playerHealth.engineExcused
        let attention: [PermissionCardRow] = (engineNeedsAttention ? [.engine] : []) + layout.attention.map { .permission($0) }
        var rest: [PermissionCardRow] = engineNeedsAttention ? [] : [.engine]
        rest += PermissionBoard.Layout.collapses(layout.granted) ? [.granted] : layout.granted.map { .permission($0) }
        rest += layout.unconfirmed.map { .permission($0) }
        rest += PermissionBoard.Layout.collapses(layout.idle) ? [.idle] : layout.idle.map { .permission($0) }
        if showsLXOpenAPI { rest.append(.lxOpenAPI) }
        if showsPearAPI { rest.append(.pearAPI) }
        if showsYtmRsRemote { rest.append(.ytmRsRemote) }
        return VStack(spacing: 14) {
            if !attention.isEmpty {
                SettingsCard(cornerRadius: 18) {
                    SettingsCardHeader(title: L10n.t("需要处理")) {
                        Text(String(format: L10n.plural("%d 项", count: attention.count), attention.count))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    permissionCardRows(attention, layout: layout, needsAttention: true)
                }
                .transition(.opacity)
            }
            if !rest.isEmpty {
                SettingsCard(cornerRadius: 18) {
                    SettingsCardHeader(title: L10n.t("权限与服务")) {
                        Text(L10n.t("仅列出所选播放器所需的权限"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    permissionCardRows(rest, layout: layout, needsAttention: false)
                }
            }
        }
        .onAppear { revealPermissions(layout) }
        .onChange(of: highlightedTitles) { _, _ in revealPermissions(layout) }
        // 权限是异步查的:搜索跳过来时那一项可能稍后才归进收起的那组。
        .onChange(of: layout) { _, latest in revealPermissions(latest) }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .onAppear {
            if !automationTargets.isEmpty { automation.refresh(automationTargets) }
            if !diskTargets.isEmpty { fullDiskAccess.refresh() }
            if !accessibilityTargets.isEmpty || AppSettings.shared.youTubeMusicAutoSkipAds { accessibility.refresh() }
            if showsLXOpenAPI { lxOpenAPIConfig = LXMusicOpenAPI.shared.currentConfig() }
            if showsPearAPI { refreshPearAPI() }
            if showsYtmRsRemote { refreshYtmRsRemote() }
            refreshEngineState()
            refreshEngineVersionCheck()
            refreshEngineFolderFindings()
            refreshEngineBackgroundItem()
        }
        // 用户可能切去系统设置手动处理自动化授权,切回来要重读一次。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !automationTargets.isEmpty { automation.refresh(automationTargets) }
        }
        // 完全磁盘访问的状态文件由引擎写、不推通知,按 mtime 读很便宜;辅助功能的授权系统也不推送。
        // 两样都跟这一页的主轮询同频。
        .settingsPolling(every: 2) {
            if !diskTargets.isEmpty { fullDiskAccess.refresh() }
            if !accessibilityTargets.isEmpty || AppSettings.shared.youTubeMusicAutoSkipAds { accessibility.refresh() }
            if showsLXOpenAPI {
                let config = LXMusicOpenAPI.shared.currentConfig()
                if config != lxOpenAPIConfig { lxOpenAPIConfig = config }
            }
            if showsYtmRsRemote { refreshYtmRsRemote() }
            if showsPearAPI { refreshPearAPI() }
            // 用户在系统设置里打开「允许在后台」时引擎状态不变、下面那条 onReceive 不触发,只能跟着这一拍重查。
            refreshEngineBackgroundItem()
        }
        // 引擎状态不能只在 onAppear 读一次。
        //
        // 引擎的 job 在 bootout→bootstrap 中途,`launchctl print` 会退出码 0 但输出里认不出 state 字段 →
        // 解析成 .unknown(见 LaunchdPrintParser)。build.sh 的重装顺序恰好制造这个窗口:先 kickstart App
        // (设置窗口恢复、onAppear 读一次)、再 reload 引擎的 job。所以要让它自愈:每拍重读、切回 App 时重读。
        // 这两件都由侧栏那条健康检查(`PlayerHealthMonitor`)做,这里只接它发布的状态。
        .onReceive(playerHealth.$engineState.compactMap { $0 }) { latest in
            if latest != engineState { engineState = latest }
            if !engineStateLoaded { engineStateLoaded = true }
            refreshEngineFolderFindings()
            refreshEngineBackgroundItem()
        }
        .onChange(of: engineNeedsAttention, initial: true) { _, shown in playerHealth.engineShownAsProblem = shown }
    }

    /// 两张卡里的一行。
    private enum PermissionCardRow: Hashable {
        case engine
        case permission(PermissionBoard.Item)
        /// 收起来的两组。
        case granted, idle
        case lxOpenAPI, pearAPI, ytmRsRemote
    }

    private func permissionLayout(automation automationTargets: [PlaybackPlayer], disk: [PlaybackPlayer],
                                  accessibility accessibilityTargets: [PlaybackPlayer]) -> PermissionBoard.Layout {
        var items: [(item: PermissionBoard.Item, group: PermissionBoard.Group)] =
            automationTargets.map { (.automation($0), automation.boardGroup($0)) }
        if !disk.isEmpty {
            items.append((.fullDiskAccess, PermissionBoard.fullDiskAccessGroup(
                grant: fullDiskAccess.grant(disk), restarting: fullDiskAccess.restartPhase != .idle)))
        }
        if !accessibilityTargets.isEmpty {
            items.append((.accessibility, accessibility.missing(accessibilityTargets).isEmpty ? .granted : .attention))
        }
        return PermissionBoard.Layout(items)
    }

    /// 设置搜索点名了收起来的某一项时把那一组展开。标题要跟 `SettingsSearchCatalog` 里这几条同步。
    private func revealPermissions(_ layout: PermissionBoard.Layout) {
        guard !highlightedTitles.isEmpty else { return }
        let reveal = layout.groupsToReveal { item in
            switch item {
            case .automation: return highlightedTitles.contains(L10n.t("自动化权限"))
            case .fullDiskAccess: return highlightedTitles.contains(L10n.t("完全磁盘访问权限"))
            case .accessibility: return highlightedTitles.contains(L10n.t("辅助功能权限"))
            }
        }
        guard (reveal.granted && !grantedExpanded) || (reveal.idle && !idleExpanded) else { return }
        withAnimation(.settingsCardReveal) {
            if reveal.granted { grantedExpanded = true }
            if reveal.idle { idleExpanded = true }
        }
    }

    /// 分隔线只画在行与行之间,卡头下面不画(同页别的卡)。
    private func permissionCardRows(_ rows: [PermissionCardRow], layout: PermissionBoard.Layout, needsAttention: Bool) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element) { index, row in
            if index > 0 { CardDivider() }
            switch row {
            case .engine: engineRows
            case let .permission(item): permissionRow(item, layout: layout, needsAttention: needsAttention)
            case .granted:
                SettingsDisclosureRow(
                    icon: "checkmark.circle.fill", iconTint: .green,
                    title: String(format: L10n.plural("已授权 %d 项", count: layout.granted.count), layout.granted.count),
                    subtitle: grantedSummary(layout.granted), isExpanded: $grantedExpanded)
                if grantedExpanded { expandedPermissionRows(layout.granted, layout: layout) }
            case .idle:
                SettingsDisclosureRow(
                    icon: "minus.circle.fill", iconTint: .secondary,
                    title: String(format: L10n.plural("%d 个播放器未打开", count: layout.idle.count), layout.idle.count),
                    subtitle: String(format: L10n.t("%@，打开后再确认权限"), automation.playerNames(automationPlayers(layout.idle))),
                    isExpanded: $idleExpanded)
                if idleExpanded { expandedPermissionRows(layout.idle, layout: layout) }
            case .lxOpenAPI: lxOpenAPIRow
            case .pearAPI: pearAPIRow
            case .ytmRsRemote: ytmRsRemoteRow
            }
        }
    }

    private func expandedPermissionRows(_ items: [PermissionBoard.Item], layout: PermissionBoard.Layout) -> some View {
        ForEach(items, id: \.self) { item in
            CardDivider()
            permissionRow(item, layout: layout, needsAttention: false)
        }
    }

    private func automationPlayers(_ items: [PermissionBoard.Item]) -> [PlaybackPlayer] {
        items.compactMap { if case let .automation(player) = $0 { return player } else { return nil } }
    }

    /// 「Apple Music 和 Spotify 自动化权限、辅助功能权限」。
    private func grantedSummary(_ items: [PermissionBoard.Item]) -> String {
        let players = automationPlayers(items)
        var parts = players.isEmpty ? [] : [String(format: L10n.t("%@ 自动化权限"), automation.playerNames(players))]
        if items.contains(.fullDiskAccess) { parts.append(L10n.t("完全磁盘访问权限")) }
        if items.contains(.accessibility) { parts.append(L10n.t("辅助功能权限")) }
        return parts.joined(separator: L10n.t("、"))
    }

    @ViewBuilder
    private func permissionRow(_ item: PermissionBoard.Item, layout: PermissionBoard.Layout, needsAttention: Bool) -> some View {
        switch item {
        case let .automation(player):
            automationRow(player, isSearchAnchor: layout.automationAnchor == item, needsAttention: needsAttention)
        case .fullDiskAccess:
            fullDiskAccessRow(fullDiskAccess.visiblePlayers(for: stores.players), needsAttention: needsAttention)
        case .accessibility:
            accessibilityRow(accessibility.visiblePlayers(for: stores.players), needsAttention: needsAttention)
        }
    }

    /// 需要「自动化」权限的播放器,一家一行。
    ///
    /// 列表来自 `Set<PlaybackPlayer>.playersNeedingAutomation`(含 auto 时按超集算)再按"这台机器上装了"
    /// 过滤,判据与理由见那个属性和 `PlayerAutomationPermissions`。本地数据源通过 AppleScript 直接问
    /// Music.app 这类播放器,这个权限是"核心路径必需、没有就看不到歌词";走系统 MediaRemote 的播放器
    /// 不需要它,不出现在这里。
    ///
    /// **别把它收窄成"只选了某一家"**:多选时命中谁就走谁那条 AppleScript 路
    /// (`MediaControlClient.adaptedSnapshot` 只看 bundle id、不看 features.players),
    /// 而 `players` 的默认值就是 `[.auto]` —— 收窄的话默认配置的人在引导里被问过、回头在设置里
    /// **找不到入口**;当时点了拒绝、或更新/重签名之后 TCC 授权失效,就再没有地方能重新授权。
    ///
    /// 「自动化权限」在设置搜索里的锚点挂在从上到下的第一家上(行标题是拼出来的,扫不到),改名要同步改
    /// `SettingsSearchCatalog` 那一条和 `revealPermissions`。
    ///
    /// 要处理的行把「没有它会怎样」直接写进副标题;别处的行只留状态,理由在「?」里。
    @ViewBuilder
    private func automationRow(_ player: PlaybackPlayer, isSearchAnchor: Bool, needsAttention: Bool) -> some View {
        let idle = automation.boardGroup(player) == .idle
        let consequence = automation.unauthorizedHelp([player])
        SettingsRow(
            icon: needsAttention ? Self.attentionIcon : idle ? "minus.circle.fill" : automation.iconName(player),
            iconTint: needsAttention ? .orange : idle ? .secondary : automation.iconColor(player),
            title: String(format: L10n.t("%@ 自动化权限"), player.displayName),
            subtitle: needsAttention ? automation.caption(player) + " · " + consequence : automation.caption(player),
            help: needsAttention ? nil : consequence
        ) {
            // 已授权的行不放按钮,同完全磁盘访问、辅助功能两行。
            if automation.isRequesting(player) {
                ProgressView().controlSize(.small)
            } else if automation.status(player) != .authorized {
                Button(automation.actionTitle(player)) { automation.handleAction(player) }
            }
        }
        .settingsSearchHighlight(title: isSearchAnchor ? L10n.t("自动化权限") : nil)
        if automation.showsWaitingNote(player) {
            CardDivider()
            SettingsNote {
                PlayerAutomationWaitingNote(timedOut: automation.hasTimedOut(player))
            }
        }
    }

    private static let attentionIcon = "exclamationmark.triangle.fill"

    /// 「完全磁盘访问」—— 勾了读私有容器的播放器(QQ 音乐 / 网易云音乐 / 酷狗音乐)且装了才出现。
    ///
    /// 列表来自 `Set<PlaybackPlayer>.playersNeedingFullDiskAccess`(含 auto 时按超集算)再按装没装过滤,
    /// 结论只认引擎发布的状态,见 `FullDiskAccessPermission`。授权是整个 App 一份、几家共用,
    /// 所以只有一行,行标题就是这项权限本身(也是它在设置搜索里的锚点);替哪几家要写在「?」里,被拒时副标题说读不到什么(`PermissionBoard.subtitle`)。
    @ViewBuilder
    private func fullDiskAccessRow(_ targets: [PlaybackPlayer], needsAttention: Bool) -> some View {
        let denied = fullDiskAccess.grant(targets) == .denied
        SettingsRow(
            icon: needsAttention ? Self.attentionIcon : fullDiskAccess.iconName(targets),
            iconTint: needsAttention ? .orange : fullDiskAccess.grant(targets) == .unknown ? .secondary : fullDiskAccess.iconColor(targets),
            title: L10n.t("完全磁盘访问权限"),
            subtitle: PermissionBoard.subtitle(status: fullDiskAccess.caption(targets),
                                               reasons: denied ? PlayerHealthMonitor.fullDiskAccessReasons(targets) : []),
            help: FullDiskAccessGuide.reason(targets)
        ) {
            EmptyView()
        }
        if fullDiskAccess.grant(targets) != .granted || fullDiskAccess.restartPhase != .idle {
            CardDivider()
            SettingsNote {
                FullDiskAccessGuide(players: targets)
            }
        }
    }

    /// 「辅助功能」—— 勾了要读界面的播放器(Amazon Music)且装了才出现。列表来自
    /// `Set<PlaybackPlayer>.playersNeedingAccessibility`(含 auto 时按超集算)再按装没装过滤,见 `AccessibilityPermission`。
    /// 一行,行标题是这项权限本身(也是设置搜索的锚点);替哪几家要写在「?」里。
    @ViewBuilder
    private func accessibilityRow(_ targets: [PlaybackPlayer], needsAttention: Bool) -> some View {
        let missing = accessibility.missing(targets)
        let reasons = PlayerHealthMonitor.accessibilityReasons(missing)
        let listedAbove = PermissionBoard.stepsPointAtListAbove(
            missing: missing.count, trusted: accessibility.trusted, reasons: reasons.count)
        SettingsRow(
            icon: needsAttention ? Self.attentionIcon : accessibility.iconName(targets),
            iconTint: needsAttention ? .orange : accessibility.iconColor(targets),
            title: L10n.t("辅助功能权限"),
            subtitle: PermissionBoard.subtitle(status: accessibility.caption(targets),
                                               reasons: reasons),
            help: AccessibilityPermissionGuide.reason(targets)
        ) {
            EmptyView()
        }
        if !missing.isEmpty {
            CardDivider()
            SettingsNote {
                AccessibilityPermissionGuide(need: .players(targets), listedAbove: listedAbove)
            }
        }
    }

    /// 洛雪音乐的开放 API(在洛雪自己的设置里打开):开了进度用它自己的、能调它的音量。不是权限、不开也照常能用,所以没开时
    /// 灰着、不算故障,侧栏不报。选了洛雪(或自动识别)、本机装了才出现。见 02 章决策 131。
    @ViewBuilder
    private var lxOpenAPIRow: some View {
        let on = lxOpenAPIConfig?.enabled == true
        SettingsRow(
            icon: on ? "checkmark.circle.fill" : "minus.circle.fill",
            iconTint: on ? .green : .secondary,
            title: L10n.t("洛雪音乐开放 API"),
            subtitle: on ? L10n.t("已开启") : L10n.t("未开启 · 开启后播放进度更准确，并可调节洛雪音乐的音量"),
            help: L10n.t("Lyrimuse 通过此接口读取洛雪音乐的播放进度并调节其音量")
        ) {
            if !on {
                Button(L10n.t("开启方法")) { showsLXOpenAPIGuide = true }
                    .popover(isPresented: $showsLXOpenAPIGuide, arrowEdge: .bottom) {
                        LXOpenAPIGuide { showsLXOpenAPIGuide = false }
                    }
            }
        }
        if on, lxOpenAPIConfig?.bindLan == true {
            CardDivider()
            SettingsNote {
                Text(L10n.t("已允许局域网访问，同一网络中的设备也可控制洛雪音乐"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func refreshPearAPI() {
        let link = PearDesktopAPI.shared.link()
        if link != pearLink { pearLink = link }
        let config = PearDesktopAPI.shared.currentConfig()
        if config != pearConfig { pearConfig = config }
    }

    /// Pear Desktop 的本机接口(在它「插件」菜单里打开):开了能认出 MV 和播客、读它的队列。不是权限、不开也照常能用,所以没开时
    /// 灰着、不算故障,侧栏不报。选了 Pear(或自动识别)、本机装了才出现。见 02 章决策 226。
    @ViewBuilder
    private var pearAPIRow: some View {
        let link = pearLink
        SettingsRow(
            icon: link == .connected ? "checkmark.circle.fill" : link == .denied ? "xmark.circle.fill" : "minus.circle.fill",
            iconTint: link == .connected ? .green : link == .denied ? .orange : .secondary,
            title: L10n.t("Pear Desktop 接口"),
            subtitle: {
                switch link {
                case .off: return L10n.t("未开启 · 开启后能认出 MV 和播客，并提前准备接下来几首的歌词")
                case .waiting: return L10n.t("请在 Pear Desktop 中点「允许」")
                case .denied: return L10n.t("已拒绝")
                case .unreachable: return L10n.t("已开启 · 暂时连不上，请确认 Pear Desktop 正在运行")
                case .connected: return L10n.t("已连接")
                }
            }(),
            help: L10n.t("Lyrimuse 通过此接口读取 Pear Desktop 当前歌曲的 ID、类型和播放队列")
        ) {
            if link == .off {
                Button(L10n.t("开启方法")) { showsPearAPIGuide = true }
                    .popover(isPresented: $showsPearAPIGuide, arrowEdge: .bottom) {
                        PearAPIGuide { showsPearAPIGuide = false }
                    }
            } else if link == .denied {
                Button(L10n.t("重新请求")) {
                    PearDesktopAPI.shared.requestAuthorizationAgain()
                    refreshPearAPI()
                }
            }
        }
        if link != .off, pearConfig?.lanReachableWithoutToken == true {
            CardDivider()
            SettingsNote {
                Text(L10n.t("已允许局域网访问且无需授权，同一网络中的设备也可控制 Pear Desktop"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func refreshYtmRsRemote() {
        let link = YtmRsRemote.shared.link()
        if link != ytmRsLink { ytmRsLink = link }
    }

    /// Aeri(旧名 ytm-rs)的遥控接口(在它「设置 › 连接」里打开 Stream Deck 那一项):开了能读写随机、循环、喜欢和音量,进度按它报的校准。
    /// 不是权限、不开也照常能用,所以没开时灰着、不算故障,侧栏不报。选了 ytm-rs(或自动识别)、本机装了才出现。见 02 章决策 354。
    @ViewBuilder
    private var ytmRsRemoteRow: some View {
        let link = ytmRsLink
        let name = PlaybackPlayer.ytmRs.displayName
        SettingsRow(
            icon: link == .connected ? "checkmark.circle.fill" : "minus.circle.fill",
            iconTint: link == .connected ? .green : .secondary,
            title: YtmRsEdition.displayName == YtmRsEdition.formerName ? L10n.t("ytm-rs 接口") : L10n.t("Aeri 接口"),
            subtitle: {
                switch link {
                case .off: return L10n.t("未开启 · 开启后可用随机、循环、喜欢和音量，播放进度更准确")
                case .unreachable: return String(format: L10n.t("已开启 · 暂时连不上，请确认 %@ 正在运行"), name)
                case .connected: return L10n.t("已连接")
                }
            }(),
            help: String(format: L10n.t("Lyrimuse 通过此接口读取 %@ 的播放状态，并控制随机、循环、喜欢和音量"), name)
        ) {
            if link == .off {
                Button(L10n.t("开启方法")) { showsYtmRsRemoteGuide = true }
                    .popover(isPresented: $showsYtmRsRemoteGuide, arrowEdge: .bottom) {
                        YtmRsRemoteGuide { showsYtmRsRemoteGuide = false }
                    }
            }
        }
    }

    // 引擎(读播放状态、抓歌词/封面写本地缓存的后台服务)用"状态图标 + 状态文字 +
    // 动作按钮"而不是简单 Toggle——需要展示"装了但没跑起来"这种中间态,纯 Toggle 表达不了。
    /// 卡片按它画。调试注入「被关」时引擎可能其实在跑,这时按没跑画,跟真被关时一样。
    private var shownEngineState: LaunchdJobState {
        engineBlockedByBackgroundItem && engineState.isRunning ? .notRegistered : engineState
    }

    @ViewBuilder
    private var engineRows: some View {
        SettingsRow(
            icon: engineStatusIconName,
            iconTint: engineStatusIconColor,
            title: L10n.t("歌词引擎"),
            // 副标题只留状态,职责说明进「?」。
            subtitle: engineStatusCaption,
            help: L10n.t("读取播放状态，获取歌词和封面")
        ) {
            // 只有「启用」,没有「停用」:这个服务停掉之后 App 就是个空壳(读不到播放状态、
            // 不解析歌词、不写缓存),界面上每一处都不再更新,而用户很难把"什么都不动了"跟
            // 自己在设置里点过的一个按钮联系起来。它没有"用户可能想关掉它"的正当场景。
            if isTogglingEngineService {
                ProgressView().controlSize(.small)
            } else if !shownEngineState.isRunning {
                Button(L10n.t("启用")) { enableEngineService() }
            }
        }
        // 启用失败时给具体指引,不是只把红叉留在原地——这里能提供的具体行动是导出
        // 诊断信息(汇总 App/采集器日志),不是空泛地说"启用失败"。
        if engineBlockedByBackgroundItem {
            SystemSettingsNote(text: L10n.t("已在「系统设置 › 通用 › 登录项与扩展」中关闭后台运行，歌词引擎无法启动")) {
                EngineServiceManager.openLoginItemsSettings()
            }
        } else if !shownEngineState.isRunning, !engineFolderFindings.isEmpty {
            CardDivider()
            SettingsNote {
                EngineFolderAccessNote(findings: engineFolderFindings)
            }
        } else if engineEnableFailed {
            CardDivider()
            SettingsNote {
                Text(L10n.t("启用失败，可能是权限或系统限制导致歌词引擎未能正常启动。导出诊断信息可查看具体原因，也便于反馈问题"))
                DiagnosticsExportButton(title: L10n.t("导出诊断…"))
            }
        }
        // 私有通道自检失败时明说。不显示成报错红字:用户无法修复它(只能等上游适配),
        // 说清受影响范围比制造焦虑有用。
        //
        // 通道坏了时还读得到的播放器按 `MediaControlClient.channelFallbackCandidates` 列(改为直接问它们,
        // 见 snapshotWhileChannelBroken),不在文案里写死:那份名单以后加了播放器,这句话跟着变。
        if case .unavailable(let message) = stores.mediaControlState {
            CardDivider()
            SettingsNote {
                Text(String(format: L10n.t("系统媒体信息通道在本机不可用：%@ 将改为直接读取播放状态（进度可能略有偏差），其他播放器暂时无法读取"),
                            MediaControlClient.channelFallbackCandidates(selected: [.auto]).map(\.displayName).joined(separator: L10n.t("、"))))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        // App 本体版本跟打包的引擎版本对不上(见
        // EngineServiceManager.bundledEngineVersion 头注)。只在真查到不一致时才显示这条,
        // 查不出来(nil)时保持沉默,不把"没法判断"说成"有问题"。
        //
        // 文案**不要**写成"建议重新安装 App" —— 版本号是编译期烧进二进制的,重装同一个安装包
        // 一万次也还是同一个版本号,用户照做只会白费力气还更困惑。如实说明:这是打包时的疏漏、
        // 不影响功能、不需要用户做任何事。
        if let mismatch = engineVersionMismatch {
            CardDivider()
            SettingsNote {
                Text(L10n.t("此版本打包时未同步歌词引擎的版本号。功能不受影响，歌词引擎的代码与 App 为同一版本，无需任何操作"))
                Text("App \(mismatch.appVersion) · \(L10n.t("歌词引擎")) \(mismatch.engineVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    // 「与播放器联动」卡:三项联动各一行,标题下面一排播放器图标芯片,点图标勾选 / 取消。
    // 列出来的 = 选中集合里的具体播放器,选了「自动识别」时再加上这台 Mac 装了的
    // (LyrimuseCore.PlayerLinkage.listed,跟「播放器」卡主网格同一口径)。按播放器逐个勾选,而不是拿一个布尔盯整个
    // 集合 —— 多选之下"跟哪个绑定"必须答得出来。
    private var linkageCandidates: [PlaybackPlayer] {
        let set = PlayerLinkage.listed(selectedPlayers: stores.players, installed: InstalledPlayersCache.current())
        return PlaybackPlayer.displayOrder.filter { set.contains($0) }
    }

    private var companionCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(
                title: L10n.t("播放器联动"),
                help: L10n.t("仅列出已勾选的播放器；开启「自动识别」时，还会列出本机已安装的播放器"))
            PlayerLinkageRow(
                icon: "arrow.up.forward.app",
                title: L10n.t("启动时打开播放器"),
                help: L10n.t("Lyrimuse 启动时同时打开勾选的播放器，已在运行的播放器不受影响，也不会抢占焦点"),
                candidates: linkageCandidates,
                chosen: stores.launchPlayersOnLyrimuseOpen
            ) { AppSettings.shared.launchPlayersOnLyrimuseOpen = $0 }
            CardDivider()
            PlayerLinkageRow(
                icon: "arrow.down.app",
                title: L10n.t("跟随播放器启动"),
                help: L10n.t("检测到播放器打开时自动启动 Lyrimuse"),
                candidates: linkageCandidates,
                chosen: stores.launchLyrimuseOnPlayers
            ) { chosen in
                FeatureSettingsStore.shared.launchLyrimuseOnPlayers = chosen
                Task { await FeatureSettingsStore.shared.save() }
            }
            CardDivider()
            PlayerLinkageRow(
                icon: "power",
                title: L10n.t("跟随播放器退出"),
                help: L10n.t("勾选的播放器全部退出 5 秒后，Lyrimuse 随之退出；期间如有播放器重新打开则取消。设置、歌词管理或歌词窗口打开时，会等其关闭后再退出"),
                candidates: linkageCandidates,
                chosen: stores.quitWithPlayers
            ) { AppSettings.shared.quitWithPlayers = $0 }
        }
    }

    private var engineStatusCaption: String {
        switch shownEngineState {
        case .running:
            return L10n.t("运行中")
        case .registeredNotRunning(let code):
            // 装上了却没有进程 —— KeepAlive 的 job 落到这个状态基本就是起不来/崩溃重启
            // 循环。带上退出码,反馈问题时这一个数字就够定位了。
            if let code {
                return String(format: L10n.t("已安装但未运行（上次退出码 %d）"), code)
            }
            return L10n.t("已安装但未运行")
        case .unknown:
            return L10n.t("状态未知")
        case .notRegistered:
            return L10n.t("未运行")
        }
    }

    private var engineStatusIconName: String {
        switch shownEngineState {
        case .running: return "checkmark.circle.fill"
        case .registeredNotRunning, .unknown: return "exclamationmark.triangle.fill"
        case .notRegistered: return "xmark.circle.fill"
        }
    }

    private var engineStatusIconColor: Color {
        switch shownEngineState {
        case .running: return .green
        case .registeredNotRunning, .unknown: return .orange
        case .notRegistered: return .red
        }
    }

    /// 同一时刻最多一次 launchctl 在飞(见 refreshEngineState)。

    /// 请侧栏那条健康检查立刻重读一次后台采集服务的状态(结果经 `playerHealth.$engineState` 回来)。
    ///
    /// `EngineServiceManager.state` 要起一个 `launchctl print` 子进程并 `waitUntilExit`,那边在后台
    /// 线程跑、同一时刻最多一次在飞;结果只在真的变了时才赋给 engineState(它驱动整张卡片)。
    private func refreshEngineState() {
        playerHealth.refresh()
    }

    /// 引擎没在跑时重查一遍 `HomeFolderAccess`,在跑就清空。跟着状态心跳查;几次 stat 放在后台,上一次没回来不再派(14 章决策 194)。
    private func refreshEngineFolderFindings() {
        guard !engineState.isRunning else {
            if !engineFolderFindings.isEmpty { engineFolderFindings = [] }
            return
        }
        guard !engineFolderCheckInFlight else { return }
        engineFolderCheckInFlight = true
        Task {
            let findings = await Task.detached(priority: .utility) { HomeFolderAccess.check() }.value
            engineFolderCheckInFlight = false
            guard !engineState.isRunning, findings != engineFolderFindings else { return }
            engineFolderFindings = findings
        }
    }
    /// 跟着状态心跳问一次引擎是不是被「允许在后台」关掉了,上一次没回来不再派。从被关变成没关、引擎又该跑却没跑
    /// (用户刚在系统设置里打开),替他再装一次。
    private func refreshEngineBackgroundItem() {
        guard !engineBackgroundItemCheckInFlight else { return }
        engineBackgroundItemCheckInFlight = true
        let running = engineState.isRunning
        Task {
            let blocked = await Task.detached(priority: .utility) {
                EngineServiceManager.isBlockedByBackgroundItemSetting(engineRunning: running)
            }.value
            engineBackgroundItemCheckInFlight = false
            guard blocked != engineBlockedByBackgroundItem else { return }
            let reopened = engineBlockedByBackgroundItem
            engineBlockedByBackgroundItem = blocked
            if reopened, !engineState.isRunning, !isTogglingEngineService, AppSettings.shared.engineServiceEnabled {
                enableEngineService()
            }
        }
    }

    /// 查一次"App 本体版本"跟"打包进这份 App 的引擎版本"是否一致(见
    /// EngineServiceManager.bundledEngineVersion 头注)。只在 .onAppear 调一次
    /// (不放进每 2 秒那条心跳),而且真的 spawn 一次子进程,丢到后台线程跑,不阻塞
    /// 设置页打开这一下的主线程。
    private func refreshEngineVersionCheck() {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        Task.detached(priority: .utility) {
            guard let engineVersion = EngineServiceManager.bundledEngineVersion(),
                  engineVersion != appVersion else {
                // nil(拿不到)或版本一致,都不该报警——见调用点注释,"没法判断"不等于
                // "有问题"。已经报过警的情况下重新查到一致(比如刚重新安装完),也要
                // 把旧警告收回去,不能一直挂着。
                await MainActor.run { engineVersionMismatch = nil }
                return
            }
            await MainActor.run {
                engineVersionMismatch = (appVersion: appVersion, engineVersion: engineVersion)
            }
        }
    }

    private func enableEngineService() {
        isTogglingEngineService = true
        engineEnableFailed = false
        Task {
            // 先写开关(didSet 派发那唯一一次 install),再等它跑完拿状态,见 EngineServiceManager.operationQueue。
            AppSettings.shared.engineServiceEnabled = true
            let state = await EngineServiceManager.waitForPendingOperations()
            engineState = state
            refreshEngineFolderFindings()
            refreshEngineBackgroundItem()
            isTogglingEngineService = false
            // 只有这一个方向了(见上面按钮处的注释),没跑起来就是失败,直接标红给指引。
            engineEnableFailed = !state.isRunning
        }
    }

}

private struct GeneralSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var features = FeatureSettingsStore.shared

    // (菜单栏图标的格子在 `UI/MenuBarIconPicker.swift`。别在这里长回来 —— 同一组格子
    //  两处各画一份,选中态/尺寸迟早对不上。)

    @State private var showExportConfigWarning = false
    @State private var showImportConfigConfirm = false
    @State private var showICloudExportWarning = false
    // iCloud 文件夹里最新的那份配置(没有就是 nil)。只在 .onAppear 查一次 —— 这是文件
    // 系统状态,App 不会主动收到"iCloud 里多了个文件"的通知。
    @State private var iCloudSnapshot: ICloudConfigStore.Snapshot?
    /// 第几次查 `iCloudSnapshot`:几次查询并发时只认最后发起的那次。
    @State private var iCloudSnapshotLoad = 0
    /// `ICloudConfigStore.isAvailable` 的结论:几次 stat 在后台查,出现时、换备份文件夹后各查一次,body 里只读这一位。
    @State private var iCloudAvailable = true
    /// 系统「登录项」里被用户关掉了(见 `LoginItemManager.needsApproval`)。
    @State private var loginItemNeedsApproval = false
    /// 系统通知授权被拒(「换歌时显示通知」开着时在那一行下面说去哪打开)。
    @State private var nowPlayingNotificationsDenied = false
    @State private var iCloudBusy = false
    @State private var iCloudMessage: String?
    /// 「设置文件」那一行的提示通道(导入失败 / 导出失败 / 清理结果)。
    ///
    /// 单独开一个,不复用 iCloudMessage:那条原来被关在 `if ICloudConfigStore.isAvailable`
    /// 里面,没开 iCloud Drive 的用户连提示通道都没有 —— 而"导出失败"恰恰跟 iCloud 无关
    /// (两处 `try?` 把错误全吞了,失败时界面上什么都不会发生)。
    @State private var configMessage: String?
    /// 「更新备份」写成功后按钮本身要不要变身成打勾的「已保存」。
    ///
    /// 反馈出现在按钮**自己**身上,不是按钮下面淡出一行小灰字 —— 后者出现在视线本来就没在看的
    /// 地方(眼睛/光标此刻都停在按钮上,不在按钮下面那一小条)。图标/文案/1 秒时长照抄"保存
    /// 修改"那颗按钮成功后变身「已保存 ✓」的写法(LyricsManagerView,同一个 App 只该有一种
    /// "保存成功"的样子);这里多一个失效令牌,让它在**别的**动作触发新一轮之前不会被那次
    /// 新的提前打断。
    @State private var iCloudJustSaved = false
    /// 上面这个"已保存"态的失效令牌——只有它读到自己发出时的这个值才把 `iCloudJustSaved`
    /// 拨回 false,避免计时器到点时把用户这期间又点了一次触发的**新一轮**"已保存"提前
    /// 掐掉(两次点击间隔小于展示时长时,新的那次应该完整展示完自己的时长)。
    @State private var iCloudJustSavedToken = 0
    @State private var pendingImportData: Data?
    /// 待导入配置包**旁边**那份歌词归档(同名、-Config- 换成 -Lyrics-)。nil = 这份备份不带
    /// 歌词(老备份,或用户只导出了设置)—— 那就一个歌词文件都不许动,绝不能当成"空歌词库"
    /// 去清掉本机现有的。
    @State private var pendingImportLyrics: Data?
    /// 上面那份里有多少个歌词文件,只用于导入前那句确认文案报数(异步 peek 出来)。
    @State private var pendingImportLyricsCount = 0
    // 这次待确认的导入来自哪个**备份目录**。从任意文件选进来的那条路径是 nil ——
    // 那可能只是下载目录里的一份临时文件,不该因此把它当成今后的备份落点。
    @State private var pendingImportFolder: URL?
    @State private var showClearConfigWarning = false

    var body: some View {
        SettingsPage(title: L10n.t("通用")) {
            // 六张卡:菜单栏图标 / Dock / 外观与语言 / 启动与通知 / 网络 / 备份与迁移(含清除全部设置)。各行说明一律写成常显副标题,
            // 这一页不放「?」。
            //
            // 不放整块仿菜单栏的编辑台:菜单栏图标每张卡自带一小段菜单栏(`MenuBarIconPicker`,06 章决策 78),够挑款式用。
            VStack(spacing: 14) {
                menuBarIconCard
                dockCard
                appearanceCard
                startupCard
                networkCard
                backupCard
            }
            .background { LastfmGlassGlow() }
        }
        .id(L10n.current)
    }

    /// 「菜单栏图标」:各款图标和「专辑封面」各一张卡,选中那张的名字在卡头右侧;下面是图标大小、图标动画。
    ///
    /// 放在「通用」而不是「菜单栏歌词」那边:这个图标恰恰是**没有**歌词可显示时才出现的,
    /// 跟下面那张 Dock 卡是同类 —— 都在说这个 App 在系统 UI 里长什么样,所以两张卡挨着。
    private var menuBarIconCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("菜单栏图标")) {
                Text(settings.menuBarIconShowsArtwork ? L10n.t("专辑封面") : settings.menuBarIconStyle.displayName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            SettingsRawRow {
                MenuBarIconPicker()
            }
            // 自绘的一行不会自动挂搜索高亮(只有 SettingsRow / SettingsCardHeader 会),手挂。
            .settingsSearchHighlight(title: L10n.t("菜单栏图标"))
            CardDivider()
            SettingsRow(icon: "arrow.up.left.and.arrow.down.right", title: L10n.t("图标大小")) {
                SettingsGlassTabPicker(
                    selection: $settings.menuBarIconSize,
                    options: MenuBarIconSize.allCases,
                    label: \.displayName,
                    compact: true
                )
            }
            CardDivider()
            // 动画紧跟在图标后面:它改的是上面那枚图标的状态。
            SettingsRow(
                icon: "figure.dance",
                title: L10n.t("图标动画"),
                subtitle: settings.menuBarIconStyle.hasAnimation
                    ? L10n.t("播放时显示动画，暂停时静止") : L10n.t("App 图标不显示动画")
            ) {
                // 选中「App 图标」时拨了也没有变化:停用,存着的值不动,换回别的款式照旧。
                SettingsSwitch(isOn: $settings.menuBarIconAnimates)
                    .disabled(!settings.menuBarIconStyle.hasAnimation)
            }
        }
    }

    /// 「Dock」:在 Dock 中显示,开着时下面跟播放进度那一行。
    private var dockCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("Dock"))
            SettingsRow(
                icon: "macwindow",
                title: L10n.t("在 Dock 中显示"),
                subtitle: L10n.t("关闭后仅保留菜单栏图标")
            ) {
                SettingsSwitch(isOn: $settings.showInDock)
            }
            if settings.showInDock {
                CardDivider()
                SettingsRow(icon: "slider.horizontal.below.rectangle", title: L10n.t("在图标上显示播放进度")) {
                    SettingsSwitch(isOn: $settings.showsDockProgress)
                }
            }
        }
    }

    /// 系统设置里关掉了某项时挂在那一行下面的提示:橙字说状态,右侧一颗「打开系统设置」。
    private func systemSettingsNote(_ text: String, open: @escaping () -> Void) -> some View {
        SystemSettingsNote(text: text, open: open)
    }

    /// 「外观与语言」:外观、语言。
    private var appearanceCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("外观与语言"))
            // 副标题点名管到哪几处:悬浮歌词、灵动岛不跟这一项(见 AppAppearanceMode 头注)。
            SettingsRow(
                icon: "circle.lefthalf.filled",
                title: L10n.t("外观"),
                subtitle: L10n.t("设置、歌词窗口、歌词管理与菜单栏面板的配色")
            ) {
                SettingsGlassTabPicker(
                    selection: $settings.appearanceMode,
                    options: AppAppearanceMode.allCases,
                    label: \.title,
                    compact: true
                )
            }
            CardDivider()
            // 下拉菜单而不是分段控件:以后再加语言,这一行的宽度也不变。
            SettingsRow(icon: "globe", title: L10n.t("语言")) {
                SettingsGlassMenuPicker(
                    selection: $settings.appLanguage,
                    options: ["system"] + UILanguage.packs,
                    label: { code in
                        // 语言名一律用该语言自己的写法(简体中文 / English / 日本語),哪种界面语言下都不翻译。
                        code == "system" ? L10n.t("跟随系统") : UILanguage.nativeName(of: code)
                    },
                    compact: true
                )
            }
        }
    }

    /// 「启动与通知」:开机启动、静默启动、换歌通知。
    private var startupCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("启动与通知"))
            SettingsRow(icon: "power", title: L10n.t("开机启动")) {
                SettingsSwitch(isOn: $settings.launchAtLoginEnabled)
            }
            if loginItemNeedsApproval {
                systemSettingsNote(L10n.t("已在「系统设置 › 通用 › 登录项」中关闭，开机启动不会生效")) {
                    LoginItemManager.shared.openSystemSettings()
                }
            }
            CardDivider()
            // 打开时会把「在 Dock 中显示」关掉(AppSettings.silentLaunch),副标题必须说出这一句:那个开关在另一张卡里。
            SettingsRow(
                icon: "rectangle.on.rectangle.slash",
                title: L10n.t("静默启动"),
                subtitle: L10n.t("启动时不打开窗口，仅保留菜单栏图标与歌词显示；开启后同时隐藏 Dock 图标")
            ) {
                SettingsSwitch(isOn: $settings.silentLaunch)
            }
            CardDivider()
            SettingsRow(
                icon: "bell.badge",
                title: L10n.t("换歌时显示通知"),
                subtitle: L10n.t("以系统通知显示封面、歌名、歌手与专辑")
            ) {
                SettingsSwitch(isOn: $settings.nowPlayingNotifications)
            }
            if settings.nowPlayingNotifications, nowPlayingNotificationsDenied {
                systemSettingsNote(L10n.t("通知已在「系统设置 › 通知」中关闭")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        ExternalOpener.open(url)
                    }
                }
            }
        }
        .onAppear {
            refreshLoginItemState()
            refreshNotificationState()
        }
        // 用户去系统设置里改完切回来,开关和提示当场跟上。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginItemState()
            refreshNotificationState()
        }
        .onChange(of: settings.nowPlayingNotifications) { _, on in
            Task {
                await NowPlayingNotifier.shared.enabledChanged(on)
                refreshNotificationState()
            }
        }
    }

    /// 「网络」:代理。只管直连失败之后经哪个代理重试(引擎 networkproxy.go),说明只写选中的那一档。
    private var networkCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("网络"))
            SettingsRow(icon: "network", title: L10n.t("代理"), subtitle: networkProxyNote) {
                SettingsGlassTabPicker(
                    selection: Binding(
                        get: { features.networkProxy },
                        set: { features.networkProxy = $0; Task { await features.save() } }
                    ),
                    options: NetworkProxyMode.allCases,
                    label: { mode in
                        switch mode {
                        case .auto: return L10n.t("自动")
                        case .manual: return L10n.t("手动")
                        case .off: return L10n.t("不使用")
                        }
                    },
                    compact: true
                )
            }
            if features.networkProxy == .manual {
                CardDivider()
                NetworkProxyServerRow(value: Binding(
                    get: { features.networkProxyServer },
                    set: { features.networkProxyServer = $0; Task { await features.save() } }
                ))
            }
        }
    }

    private var networkProxyNote: String {
        switch features.networkProxy {
        case .auto: return L10n.t("直连失败时，经系统代理或本机检测到的代理重试")
        case .manual: return L10n.t("直连失败时，经下方代理服务器重试")
        case .off: return L10n.t("始终直连")
        }
    }

    /// 「备份与迁移」卡头那颗菜单(卡级动作上提到卡头,同「歌词来源」卡头那颗「测试」)。
    ///
    /// 不放「只保留最近 N 份」这类清理项:备份不做任何清理、想攒几份就几份,写入时也不清(见 ICloudConfigStore.write
    /// 下面那段);真要省空间,用这里的「打开备份文件夹」自己删。
    ///
    /// 「打开备份文件夹」必须写清是**哪个**文件夹:「关于」里「配置文件夹」那行也是在访达中显示,
    /// 两处都没有二次确认,用户把打开的活配置目录当成备份去拷 / 删,丢的是正在用的配置。
    private var backupFolderMenuEntries: [SettingsGlassMenuEntry] {
        var entries: [SettingsGlassMenuEntry] = [.action(L10n.t("更换备份文件夹…")) { chooseBackupFolder() }]
        if ICloudConfigStore.usingCustomFolder {
            entries.append(.action(L10n.t("切换回 iCloud")) {
                ICloudConfigStore.setCustomFolder(nil)
                refreshICloudSnapshot()
                refreshICloudAvailability()
            })
        }
        entries.append(.divider)
        entries.append(.action(L10n.t("打开备份文件夹")) {
            NSWorkspace.shared.activateFileViewerSelecting([ICloudConfigStore.preparedFolderURL()])
        })
        return entries
    }

    // 导入/导出打包引擎的 config.json(账号 token 原文都在里面)+ features.json +
    // App 自己的偏好设置,合并成一份 JSON。刻意跟"导出诊断信息"反着来:那个绝不能带任何
    // token(设计给贴进公开 issue),这个就是要把 token 原样带走(设计给换新机器用)——
    // 两处的用户提示因此也刻意写成相反的语气。
    //
    // 说明文字放在**各自行下面的副标题**里,不写成一整段 Section footer:每条只讲它自己
    // 那个按钮会发生什么,尤其"会覆盖""无法撤销"这类后果要紧贴着对应的按钮。
    private var backupCard: some View {
        SettingsCard(cornerRadius: 18) {
            // 两行备份(目的地 / 文件),最下面是清除全部设置;卡级动作上提到卡头,配置文件夹在「关于」。
            //
            // 别再摊回"iCloud 备份 / 导出设置 / 导入设置 / 配置文件夹"四行平铺 —— 这四行不是
            // 同一类东西:第一行是个有状态的目的地(有快照、时间戳、来源设备、能换绑目录),二三行
            // 是围绕"文件"的一对互逆动作,第四行压根跟备份没有因果关系(它是给 dotfiles/chezmoi
            // 用户看活配置的)。四行等高平铺时唯一的层级信号只有"第一行副标题里有时间戳",读者
            // 没法看出它们不是并列关系。
            //
            // 卡名用文档里自己的说法(docs/features/14 §4「备份与迁移」)——「设置备份」既没盖住
            // dotfiles 那条路,也没盖住一起被备份的歌词库。
            SettingsCardHeader(title: L10n.t("备份与迁移")) {
                // 卡级动作(换绑目录)上提到卡头 —— 这是本仓库既有的位置(见「歌词来源」卡头那颗
                // 「测试」按钮)。别把它们藏回行尾的 ellipsis.circle 菜单:那个 ⋯ 会是整个设置页
                // **唯一**的一个,别处卡头的菜单都带文字标签。
                SettingsGlassActionMenu(title: L10n.t("备份文件夹…"), entries: backupFolderMenuEntries)
                    // 正在从 iCloud 读一份备份时不许换文件夹:读完弹的确认框导入的是旧那份,导入后还会把文件夹改回去。
                    .disabled(iCloudBusy)
            }
            // 第一行:有状态的目的地。
            //
            // 整行**不能**因为 iCloud Drive 关掉/自选目录掉线就消失(别写成
            // `if ICloudConfigStore.isAvailable { ... }`)—— 外置盘一拔整行没了,连菜单里的
            // 「改回 iCloud」也跟着没了,用户被锁死而且没有任何解释。行照常在,按钮禁用,
            // 副标题说明原因。
            SettingsRow(
                icon: ICloudConfigStore.usingCustomFolder ? "folder" : "icloud",
                title: ICloudConfigStore.usingCustomFolder
                    ? L10n.t("备份文件夹") : L10n.t("iCloud 备份"),
                subtitle: iCloudSubtitle,
                subtitleTint: backupIsStale ? .orange : nil
            ) {
                HStack(spacing: 8) {
                    if iCloudBusy { ProgressView().controlSize(.small) }
                    Button {
                        showICloudExportWarning = true
                    } label: {
                        if iCloudJustSaved {
                            Label(L10n.t("已保存"), systemImage: "checkmark")
                        } else {
                            Text(iCloudSnapshot == nil
                                ? (ICloudConfigStore.usingCustomFolder
                                    ? L10n.t("保存备份") : L10n.t("保存到 iCloud"))
                                : L10n.t("更新备份"))
                        }
                    }
                    // 只给**这一颗**按钮定宽。本仓库的风格就是按钮宽度参差
                    // (SettingsDesignSystem 里没有任何 minWidth,定宽只用在滑杆和数字
                    // 读数上),不该全局统一。但这颗的文字会**原地变化**
                    // (保存到 iCloud / 保存备份 / 更新备份 / 已保存),每变一次整行跳一下 ——
                    // 跟 ShortcutRecorder 用 max(width,150) 解决的是同一个问题。
                    .frame(minWidth: 88)
                    .disabled(!iCloudAvailable || iCloudBusy)
                    if iCloudSnapshot != nil {
                        // 这颗叫「恢复这份」不叫「导入…」:它直接恢复**副标题里说的那一份**
                        // (不开面板),而下面「设置文件」那行的「导入…」是开文件选择器;两条路的
                        // 文件面板默认目录还是同一个 iCloud 文件夹,同名会更难分辨。
                        Button(L10n.t("恢复此备份")) { importFromICloud() }
                            .disabled(!iCloudAvailable || iCloudBusy)
                    }
                }
                .buttonBorderShape(.capsule)
            }
            if let iCloudMessage {
                CardDivider()
                SettingsNote { Text(iCloudMessage) }
            }
            CardDivider()
            // 第二行:导出/导入合成一行 —— 它们是同一件事(把配置存成文件 / 从文件读回来)的
            // 两个方向,分成两行只是把一对互逆动作拆开摆,还各自挂一个点开才看得见的 ⓘ。
            //
            // 后果写进**副标题**而不是 help 气泡。本仓库的规矩写得很明确
            // (SettingsDesignSystem「两者只用其一」、SettingsView 里「副标题**常显**…藏在
            // tooltip 里等于没说」),而 HelpButton 是**点击**才弹、不是悬停。既有先例也都这么做:
            // 「导出诊断信息」把"不含 token"放副标题、「清除所有设置」把"无法撤销"放副标题。
            // 含凭证、覆盖一切并重启、配置文件夹不含凭据这三条都是最该常显的事实,不许塞进气泡。
            SettingsRow(
                icon: "doc.badge.gearshape",
                title: L10n.t("设置文件"),
                // 「歌词库是单独的第二个文件」必须常显:它是迁移时最容易漏拷的东西。
                subtitle: L10n.t("含明文凭证；导出为设置与歌词库两个文件，导入将覆盖全部设置")
            ) {
                HStack(spacing: 8) {
                    Button(L10n.t("导出…")) { showExportConfigWarning = true }
                    Button(L10n.t("从文件导入…")) { pickConfigFileToImport() }
                }
                .buttonBorderShape(.capsule)
            }
            if let configMessage {
                CardDivider()
                SettingsNote { Text(configMessage) }
            }
            // 本页唯一不可撤销的动作:跟上面的备份行隔一条通栏分隔,按钮红字。
            Divider()
                .padding(.top, 6)
            SettingsRow(
                icon: "trash",
                title: L10n.t("清除全部设置"),
                subtitle: L10n.t("仅清除本机设置，备份与导出的文件不受影响；无法撤销")
            ) {
                // 玻璃胶囊 + 红字,不加红色 tint:那会把玻璃按钮染成整颗实心红,在这张卡里太抢眼。
                Button(L10n.t("清除…"), role: .destructive) { showClearConfigWarning = true }
                    .foregroundStyle(.red)
                    .buttonBorderShape(.capsule)
            }
        }
        .onAppear {
            refreshICloudSnapshot()
            refreshICloudAvailability()
        }
        // 这个 alert 必须带 message 说清风险:存到 iCloud 才是把明文 token 推上 Apple
        // 服务器和你所有设备的那一步(write 设的 0600 权限过了同步就不作数),风险比本地
        // 导出更高,文案不能反而更轻。
        .alert(ICloudConfigStore.usingCustomFolder ? L10n.t("要保存备份吗？") : L10n.t("要保存到 iCloud 吗？"),
               isPresented: $showICloudExportWarning) {
            Button(L10n.t("取消"), role: .cancel) {}
            Button(ICloudConfigStore.usingCustomFolder ? L10n.t("保存备份") : L10n.t("保存到 iCloud")) {
                // Task 包一层:歌词归档要读几千个文件 + 压缩,不能卡在 alert 的按钮里
                // (buildArchive 内部已经把重活扔进 detached task,这里只是别同步等)。
                Task { @MainActor in
                    // 要读几千个歌词文件再压缩,可能到秒级:这段时间转圈、按钮置灰,免得以为没反应再点一次,
                    // 并发写出两对备份。
                    iCloudBusy = true
                    defer { iCloudBusy = false }
                    guard let data = ConfigPortability.buildExportData() else { return }
                    let credentialNote = ConfigPortability.lastExportOmittedCredentials
                        ? L10n.t("钥匙串当前无法读取，备份中不含账号凭证") : nil
                    let name = ConfigPortability.suggestedFilename()
                    guard ICloudConfigStore.write(data, filename: name) != nil else {
                        iCloudMessage = L10n.t("无法写入 iCloud，可使用下方的「导出…」保存为文件")
                        return
                    }
                    // 歌词库单独一份 sidecar(同名同时间戳,只把 -Config- 换成 -Lyrics-)。
                    // 失败**不算整体失败**:配置已经存好了,歌词那份下次再存就行,所以
                    // 只在下面那行小字里如实说一句。
                    var note: String?
                    if let archive = await LyricsBackupStore.buildArchive() {
                        let lyricsName = LyricsBackupArchive.sidecarName(forConfigName: name)
                        if ICloudConfigStore.write(archive, filename: lyricsName) == nil {
                            note = L10n.t("设置已保存；歌词库写入失败，可再次点按「更新备份」")
                        }
                    } else if !LyricsBackupStore.hasNoLyricsFiles() {
                        // 有歌词却没打成包:跟「导出到文件」那条路说同一句,别照样显示「已保存」。
                        note = L10n.t("设置已保存；歌词库写入失败，可再次点按「更新备份」")
                    }
                    // **这里不做任何自动清理,备份想攒多少份就多少份**。
                    //
                    // 每点一次都新写一对文件(配置 4KB + 歌词包 ~8MB),没有东西会删旧的(攒到 9 份
                    // 配置 + 8 份歌词包 ≈ 55MB)。这是刻意的:那是用户的磁盘和他的备份,「攒着」本身
                    // 就是他要的行为。
                    //
                    // 所以别再"顺手"加回来:不加定时清理、不加写入时清理、不加"超过 N 份就提醒"。
                    // 真要省空间由用户自己去备份文件夹删(卡头菜单里有「打开备份文件夹」)。
                    //
                    // 写成功的反馈由按钮自己变身「已保存」承担,写法与理由见 iCloudJustSaved 声明处注释。
                    refreshICloudSnapshot()
                    if let credentialNote { note = note.map { credentialNote + "\n" + $0 } ?? credentialNote }
                    iCloudMessage = note
                    // note 非 nil(歌词库那份没写成功)时不弹这个打勾态:那种情况
                    // 已经有一条要用户看到并处理的持久提示了(上面 iCloudMessage),
                    // 按钮再摆出一副"全成功"的样子会互相矛盾。
                    if note == nil {
                        iCloudJustSavedToken += 1
                        let token = iCloudJustSavedToken
                        withAnimation { iCloudJustSaved = true }
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1))
                            guard iCloudJustSavedToken == token else { return }
                            withAnimation { iCloudJustSaved = false }
                        }
                    }
                }
            }
        } message: {
            if ICloudConfigStore.usingCustomFolder {
                Text(String(format: L10n.t("备份中包含账号凭证与密钥的明文，将保存到「%@」"),
                            ICloudConfigStore.folderURL.lastPathComponent))
            } else {
                Text(L10n.t("备份中包含账号凭证与密钥的明文，将同步到登录同一 Apple 账户的所有设备"))
            }
        }
        .alert(L10n.t("要导出设置吗？"), isPresented: $showExportConfigWarning) {
            Button(L10n.t("取消"), role: .cancel) {}
            Button(L10n.t("继续导出")) {
                guard let data = ConfigPortability.buildExportData() else { return }
                let credentialNote = ConfigPortability.lastExportOmittedCredentials
                    ? L10n.t("钥匙串当前无法读取，备份中不含账号凭证") : nil
                let panel = NSSavePanel()
                panel.nameFieldStringValue = ConfigPortability.suggestedFilename()
                // 默认落点改成 iCloud Drive 里的 Lyrimuse 文件夹(没开 iCloud 就退回
                // 桌面)—— 换电脑是这个按钮唯一的用途,而新机器能自动找到的就是这个
                // 文件夹。用户仍然可以在面板里改到任何地方。
                panel.directoryURL = ICloudConfigStore.isAvailable
                    ? ICloudConfigStore.preparedFolderURL()
                    : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
                if panel.runModal() == .OK, let url = panel.url {
                    // 导出包里带着全部凭据(上面那句警告文案说的就是它)。
                    //
                    // 这两处**不要**写成裸 `try?`:盘满、没有写权限、目标被别的进程占着时会完全
                    // 静默,界面上什么都不会发生,用户以为导出成功了。
                    do {
                        try data.writeSecurely(to: url)
                    } catch {
                        configMessage = String(format: L10n.t("导出失败：%@"), ErrorText.describe(error))
                        return
                    }
                    configMessage = credentialNote
                    func withCredentialNote(_ message: String) -> String {
                        [credentialNote, message].compactMap { $0 }.joined(separator: "\n")
                    }
                    // 歌词库那份写在**紧邻的同名文件**旁边 —— 导入时就是靠这个位置关系
                    // 找到它的(NSSavePanel 只能给一个落点,所以是"兄弟文件"而不是两次面板)。
                    Task { @MainActor in
                        guard let archive = await LyricsBackupStore.buildArchive() else {
                            // 歌词库本来就是空的(新用户)不算失败,同样要说一句导出成功了。
                            configMessage = withCredentialNote(
                                ConfigExportReceipt.withoutLibrary(libraryIsEmpty: LyricsBackupStore.hasNoLyricsFiles()) == .settingsOnly
                                    ? L10n.t("已导出设置") : L10n.t("设置已导出；歌词库打包失败，仅导出了设置文件"))
                            return
                        }
                        let sidecarName = LyricsBackupArchive.sidecarName(forConfigName: url.lastPathComponent)
                        let sidecar = url.deletingLastPathComponent().appendingPathComponent(sidecarName)
                        do {
                            try archive.writeSecurely(to: sidecar)
                            // 必须把"旁边还有第二个文件"说出来:静默写的话,用户只会拷走自己在
                            // 面板里选中的那一个 —— 到新机器导入时找不到兄弟包,按设计"一个歌词文件
                            // 都不动",于是歌词**静默全丢**。
                            configMessage = withCredentialNote(String(format: L10n.t("已导出设置与歌词库两个文件（%@），迁移时请一并拷贝"), sidecarName))
                        } catch {
                            configMessage = withCredentialNote(L10n.t("设置已导出；歌词库写入失败，仅导出了设置文件"))
                        }
                    }
                }
            }
        } message: {
            Text(L10n.t("文件中包含账号凭证与密钥的明文，请妥善保管，请勿分享。歌词库将另存为同名的第二个文件，迁移时请一并拷贝"))
        }
        .alert(L10n.t("要导入此备份吗？"), isPresented: $showImportConfigConfirm) {
            Button(L10n.t("取消"), role: .cancel) {}
            // Task 包一层:importData 现在要等引擎重新读到新配置才返回(见那边
            // 的注释),而 restartApp() 必须排在它后面 —— 一旦 terminate,没跑完的
            // launchctl 操作就跟着进程一起没了。
            Button(L10n.t("导入并重启"), role: .destructive) {
                if let data = pendingImportData {
                    Task { @MainActor in
                        // `importData` 的返回值**必须检查**:它是 `async -> Bool`,顶层 JSON
                        // 解析失败、或认不出是设置备份(ImportPolicy.isConfigBundle)时 return false。丢掉返回值再无条件
                        // restartApp() 的话,用户选错一个 .json(面板只过滤扩展名、不校验是不是我们的
                        // 导出包)的结果就是 **App 退出重启、设置一个字没改、界面上零提示**,唯一能
                        // 得出的结论是"导入把我的设置弄坏了"。
                        //
                        // 失败就地报错、**不重启**。歌词恢复和 adoptFolder 也一并跳过:配置都没写进去,
                        // 单独铺歌词/改备份目录只会留下一个半吊子状态。
                        guard await ConfigPortability.importData(data) else {
                            configMessage = L10n.t("导入失败：该文件不是 Lyrimuse 的设置备份，或已损坏。当前设置未更改")
                            return
                        }
                        // 歌词必须排在 importData **之后**:歌词目录是
                        // features.lyricsDir(用户可自定义的绝对路径),而那个文件正是
                        // importData 刚写的 —— 先铺后导会铺到旧机器那个目录里去。
                        // 歌词铺不下去(盘满、没有写权限、包解不开)也算这一次没导全,跟下面配置那几份一起报、不重启。
                        var lyricsRestoreFailed = false
                        if let lyrics = pendingImportLyrics {
                            let restored = await LyricsBackupStore.restore(from: lyrics)
                            lyricsRestoreFailed = restored == nil || (restored?.failed ?? 0) > 0
                        }
                        // 必须排在 importData 之后:备份目录这个键在导入排除表里、
                        // 不会被导入的包覆盖,但顺序反了会先被写、再被这一句改回来。
                        if let folder = pendingImportFolder {
                            ICloudConfigStore.adoptFolder(folder)
                        }
                        // 有一份没写成(盘满、没有写权限):说清楚是哪部分,这次不重启 —— 重启了提示就没了,
                        // 用户会以为全部导入成功。其余部分已经生效,可以再导一次。
                        let failed = ConfigPortability.lastImportFailures + (lyricsRestoreFailed ? [L10n.t("歌词")] : [])
                        guard failed.isEmpty else {
                            configMessage = String(format: L10n.t("部分设置未能写入（%@），其余已导入。可再次导入，或检查配置文件夹的写入权限"),
                                                   failed.joined(separator: ", "))
                            return
                        }
                        ConfigPortability.restartApp()
                    }
                }
            }
        } message: {
            // 确认框里要**讲对象**,不能只讲后果 —— 用户得看得出正要导入的是哪一份。
            // 导出时间和机器名就在包里(ConfigPortability 写的),iCloud 那一行也一直渲染成
            // "…· 来自 DJ-Mac";同一份信息在行里有、在真正要拍下决定的确认框里反而
            // 没有,是反的。
            //
            // 这一句放在后果**之前**:先说清"你要覆盖成哪一份",再说"会覆盖掉什么"。
            // 拼成一个 Text:macOS 的确认框只显示说明里的第一个 Text。
            Text(importWarningMessage)
        }

        // 「封面」卡不在这一页:它只有「动态封面」一项,而那一项只管歌词窗口那张封面卡,
        // 归 设置 › 歌词显示 › 歌词窗口(AppearanceSettingsTab 的 .lyricsWindow 段)。
        .alert(L10n.t("要清除全部设置吗？"), isPresented: $showClearConfigWarning) {
            Button(L10n.t("取消"), role: .cancel) {}
            // clearAllConfig 要等常驻服务真的卸载完才返回,不能在它之前 terminate。
            Button(L10n.t("清除并重启"), role: .destructive) {
                Task { @MainActor in
                    guard await ConfigPortability.clearAllConfig() else {
                        configMessage = L10n.t("钥匙串当前无法读取，设置未清除")
                        return
                    }
                    ConfigPortability.restartApp()
                }
            }
        } message: {
            Text(L10n.t("将删除本机的全部账号凭证、密钥与设置，下次启动时重新显示设置引导。备份与导出的文件不受影响，没有备份时请先备份"))
        }
    }

    /// 正要导入的那份备份是"哪一份":导出时间 + 写它的那台机器。
    ///
    /// 直接从 `pendingImportData` 现读,不依赖 `iCloudSnapshot` —— 「从文件导入…」那条路
    /// 压根没有 snapshot(用户可能从 U 盘选了一个文件),而恰恰是那条路最需要这句话。
    /// 复用 `ICloudConfigStore.metadata(in:)`,不另写一份解析。
    private var pendingImportSourceDescription: String? {
        guard let data = pendingImportData else { return nil }
        let meta = ICloudConfigStore.metadata(in: data)
        switch (meta.exportedAt, meta.deviceName) {
        case let (when?, device?) where !device.isEmpty:
            return String(format: L10n.t("%1$@ 从「%2$@」导出的备份"), SettingsDateText.mediumShort(when), device)
        case let (when?, _):
            return String(format: L10n.t("%@ 导出的备份"), SettingsDateText.mediumShort(when))
        case let (nil, device?) where !device.isEmpty:
            return String(format: L10n.t("从「%@」导出的备份"), device)
        default:
            // 老版本导出的包里没有这两个字段。此时不编造,返回 nil 让这句整段不出现。
            return nil
        }
    }

    /// 导入确认框的说明:哪一份、会盖掉什么,一句一行。歌词那句只在备份里真有歌词时才写。
    private var importWarningMessage: String {
        let source = pendingImportSourceDescription.map { String(format: L10n.t("即将导入：%@"), $0) }
        let warning = pendingImportLyrics != nil
            ? String(format: L10n.plural("将覆盖当前全部设置，包括已连接的账号与播放记录的发送地址，并恢复备份中的 %@ 个歌词文件（同名文件将被覆盖）。完成后 Lyrimuse 将立即重启", count: pendingImportLyricsCount),
                     "\(pendingImportLyricsCount)")
            : L10n.t("将覆盖当前全部设置，包括已连接的账号与播放记录的发送地址。完成后 Lyrimuse 将立即重启")
        return [source, warning].compactMap { $0 }.joined(separator: "\n")
    }

    /// 上次备份距今超过这么多天,iCloud 那一行的副标题转成橙色。
    private static let staleBackupDays = 30

    /// 上次备份距今几天(按日历日算);还没有备份时为 nil。
    private var backupAgeDays: Int? {
        guard let snap = iCloudSnapshot else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: snap.exportedAt ?? snap.modifiedAt),
                                       to: calendar.startOfDay(for: Date())).day
    }

    private var backupIsStale: Bool { (backupAgeDays ?? 0) > Self.staleBackupDays }

    /// iCloud 那一行的副标题:有配置就说清是哪一份(几天前 + 时间 + 哪台机器写的),没有就说还没存过。
    private var iCloudSubtitle: String {
        guard let snap = iCloudSnapshot else {
            // 还没存过时这行是这一栏唯一的说明,所以要说清楚存了有什么用。自选了文件夹
            // 的话改成报位置 —— 那时"换 Mac 时读回来"能不能成立取决于用户挑的是不是一个
            // 会同步的目录,不该由我们替他打这个包票。
            guard ICloudConfigStore.usingCustomFolder else {
                return L10n.t("尚无备份；保存到 iCloud 后，可在新 Mac 上直接恢复")
            }
            return String(format: L10n.t("尚无备份，将保存到「%@」"), ICloudConfigStore.folderURL.lastPathComponent)
        }
        var when = SettingsDateText.mediumShort(snap.exportedAt ?? snap.modifiedAt)
        if let days = backupAgeDays, days >= 2 {
            when = String(format: L10n.t("%d 天前"), days) + " · " + when
        }
        let base: String
        if let device = snap.deviceName, !device.isEmpty {
            base = String(format: L10n.t("%1$@ · 来自 %2$@"), when, device)
        } else {
            base = when
        }
        // 自选文件夹时把落点也报出来 —— 否则用户看到一个时间戳,却不知道它指的是哪个目录
        // 里的那份(尤其是在两台机器指了不同目录的时候)。
        guard ICloudConfigStore.usingCustomFolder else { return base }
        return base + " · " + ICloudConfigStore.folderURL.lastPathComponent
    }

    /// 让用户挑一个目录当备份落点 —— Dropbox / 坚果云 / OneDrive / Syncthing / 一个 git
    /// 工作副本都行,我们只管往里写文件,同步是那个目录自己的事(见 ICloudConfigStore)。
    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择一个会自动同步的文件夹（如 Dropbox、坚果云、OneDrive），在新 Mac 上选择同一文件夹即可恢复")
        panel.directoryURL = ICloudConfigStore.preparedFolderURL()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ICloudConfigStore.setCustomFolder(url)
        // 换了目录,原来那份快照的信息就不成立了,立刻按新目录重新探测一次。
        refreshICloudSnapshot()
        iCloudMessage = nil
        refreshICloudAvailability()
    }

    /// 重查备份文件夹里最新的那份配置:列目录(iCloud、各云盘挂载点)在后台,主线程只收结果。
    private func refreshICloudSnapshot() {
        iCloudSnapshotLoad &+= 1
        let load = iCloudSnapshotLoad
        Task {
            let snapshot = await ICloudConfigStore.latestSnapshotOffMain()
            if load == iCloudSnapshotLoad { iCloudSnapshot = snapshot }
        }
    }

    private func refreshICloudAvailability() {
        Task {
            let available = await Task.detached(priority: .utility) { ICloudConfigStore.isAvailable }.value
            if available != iCloudAvailable { iCloudAvailable = available }
        }
    }

    /// 开机启动开关与系统「登录项」对账,并决定要不要摆「去系统设置里打开」那句提示。系统状态在后台问一次,两件事用同一份结论。
    private func refreshLoginItemState() {
        LoginItemManager.shared.refreshStatus {
            settings.syncLaunchAtLoginFromSystem()
            loginItemNeedsApproval = LoginItemManager.shared.needsApproval
        }
    }

    /// 通知授权被拒了没有。系统不推这个变化,所以出现时、切回 App 时、打开开关之后各查一次。
    private func refreshNotificationState() {
        Task { nowPlayingNotificationsDenied = await UnknownPlayerNotifier.authorizationStatus() == .denied }
    }

    /// 「从文件导入…」:开面板选一个配置包。内容抽成函数而不是内联在按钮闭包里,那一行
    /// 只剩一句调用,也方便在这里加校验。
    ///
    /// 面板只能按扩展名过滤(`.json`),挡不住"选了个别的 json"。所以选完**先自己验一遍**
    /// 再弹确认框 —— 只在确认后 guard 住的话,体验仍然是"点了确认才报错",甚至要走完
    /// "确认 → App 重启 → 发现什么都没变"才知道选错了。
    private func pickConfigFileToImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.prompt = L10n.t("导入")
        if ICloudConfigStore.isAvailable {
            panel.directoryURL = ICloudConfigStore.folderURL
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 同目录下的兄弟歌词包(同名、-Config- 换成 -Lyrics-)。没有就是一份老备份或用户
        // 只想恢复设置 —— 那就什么都不动,绝不能当成"空歌词库"去清掉本机现有的。
        let sidecar = url.deletingLastPathComponent().appendingPathComponent(
            LyricsBackupArchive.sidecarName(forConfigName: url.lastPathComponent))
        Task { @MainActor in
            // 两份都放到后台读:面板默认开在 iCloud 备份文件夹,对还没下载的占位文件直接读会当场下载、卡住调用线程
            // (见 ICloudConfigStore 那条实测),歌词包有好几 MB。
            let (read, lyrics) = await Task.detached(priority: .userInitiated) {
                (FileIO.read(url), FileIO.read(sidecar))
            }.value
            guard let data = read else {
                configMessage = L10n.t("该文件不是 Lyrimuse 的设置备份，未导入")
                return
            }
            // 长得像不像我们的导出包:顶层是个对象、且带 appSettings 或 config 之一。
            // 判据刻意宽松(只挡"明显不是"),严格校验仍然在 importData 里,这里只是把
            // "一眼就知道不对"的情况提前拦掉。
            let looksLikeExport: Bool = {
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return obj["appSettings"] != nil || obj["config"] != nil || obj["version"] != nil
            }()
            guard looksLikeExport else {
                configMessage = L10n.t("该文件不是 Lyrimuse 的设置备份，未导入")
                return
            }
            configMessage = nil
            pendingImportData = data
            pendingImportFolder = nil
            pendingImportLyrics = lyrics
            pendingImportLyricsCount = 0
            // 先数完再弹确认框:确认框的正文弹出之后不一定跟着状态刷新,先弹的话会一直写「0 个歌词文件」。
            // 解不开(损坏)就当这份备份没带歌词,不拿它去恢复。
            if let lyrics {
                if let files = await LyricsBackupStore.peek(lyrics)?.files {
                    pendingImportLyricsCount = files
                } else {
                    pendingImportLyrics = nil
                }
            }
            showImportConfigConfirm = true
        }
    }

    private func importFromICloud() {
        guard let snap = iCloudSnapshot else { return }
        iCloudBusy = true
        iCloudMessage = nil
        Task {
            // 忙碌态一直挂到整条流程结束(含下面那份歌词包的下载,默认最多等 20 秒):提前放掉的话这段时间没有转圈、
            // 按钮还能再点(并发起第二轮),超时后确认框还会按「不含歌词」说。
            defer { iCloudBusy = false }
            // 新机器上这份文件很可能还只是个未下载的占位符,readOutcome 会先触发下载再等它到位。
            // 分档提示:超时那档下载是**真的已经在跑**了,叫用户再点一次才有意义;而"连下载都没
            // 发起"是另一回事,不能也让他干等 —— 两种不能压成同一句话,判据见 ICloudFileReadiness。
            let outcome = await ICloudConfigStore.readOutcome(snap.url)
            let data: Data
            switch outcome {
            case .data(let d):
                data = d
            case .downloading:
                iCloudMessage = L10n.t("正在从 iCloud 下载此备份，完成后请再次点按「恢复此备份」")
                return
            case .unavailable:
                iCloudMessage = L10n.t("无法读取此备份：可能未开启 iCloud Drive，或该文件夹尚未同步")
                return
            }
            pendingImportData = data
            pendingImportFolder = snap.folderURL
            // 兄弟歌词包也要从 iCloud 拉一次(它可能同样还是个未下载的占位符)。**失败不
            // 阻断**:配置照样能导,歌词那份下次再说 —— 6 MB 的下载不该拦住"换机器"这件事。
            let sidecarURL = snap.url.deletingLastPathComponent().appendingPathComponent(
                LyricsBackupArchive.sidecarName(forConfigName: snap.url.lastPathComponent))
            pendingImportLyrics = await ICloudConfigStore.read(sidecarURL)
            pendingImportLyricsCount = 0
            // 解不开(损坏)就当这份备份没带歌词,同「从文件导入」那条路。
            if let lyrics = pendingImportLyrics {
                if let files = await LyricsBackupStore.peek(lyrics)?.files {
                    pendingImportLyricsCount = files
                } else {
                    pendingImportLyrics = nil
                }
            }
            // 等下载那几秒里换了备份文件夹:手上这份已经不是此刻要恢复的那份,不弹旧的确认框。
            guard iCloudSnapshot?.url == snap.url else { return }
            showImportConfigConfirm = true
        }
    }
}

// 「快捷键」分类:6 个悬浮歌词相关快捷键 + 1 个步长调节 + 3 个播放控制快捷键,
// 内容量比「通用」其它几块加起来还多,所以是独立分类。
private struct ShortcutsSettingsTab: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var touchBar = TouchBarAvailability.shared
    /// 任意一个快捷键改了就 +1,让卡头的「已设 N / M」重算。快捷键库每次改都发这条通知(名字是库里定死的)。
    @State private var shortcutsRevision = 0
    /// 「链接」卡展开没有。用 @State:每次打开设置都是收起的,同各段的「全部设置」抽屉。
    @State private var linksExpanded = false
    @Environment(\.settingsSearchHighlightedTitles) private var highlightedTitles

    var body: some View {
        // "至少需要搭配 ⌘/⌥/⌃ 中一个"这条限制对本页每一个录制框都成立,所以写在页面说明里
        // 而不是某一张卡上。规则本身照抄 KeyboardShortcuts 库自带 Recorder 的行为(见
        // ShortcutRecorder.swift 里 handle(_:) 的注释),不是这个项目额外加的 —— 但它只会
        // "响一声"、没有任何文字提示,必须写出来。
        SettingsPage(
            title: L10n.t("快捷键"),
            subtitle: L10n.t("可在任意 App 中触发，需包含 ⌘、⌥ 或 ⌃ 之一")
        ) {
            // 四张卡,格子和顺序都按 LyrimuseAction.shortcutLayout;卡里两列排,一屏看得完。
            VStack(spacing: 14) {
                hotkeyCard(.display)
                hotkeyCard(.window)
                hotkeyCard(.timing) {
                    CardDivider()
                    stepRow
                }
                hotkeyCard(.playback)
                linksCard
            }
            .background { LastfmGlassGlow() }
        }
        .id(L10n.current)
        .onReceive(NotificationCenter.default.publisher(
            for: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"))) { _ in
            shortcutsRevision &+= 1
        }
    }

    private func hotkeyCard(_ group: LyrimuseAction.ShortcutGroup) -> some View {
        hotkeyCard(group) { EmptyView() }
    }

    /// 一张卡。格子只有图标、名字和录制框,不加说明文字(解释性文案在这一页被明确否掉,「步长」除外);卡头的
    /// 「已设 N / M」只数这张卡此刻摆出来的格子。
    private func hotkeyCard<Extra: View>(_ group: LyrimuseAction.ShortcutGroup, @ViewBuilder extra: () -> Extra) -> some View {
        let _ = shortcutsRevision
        let actions = visibleActions(in: group)
        let set = actions.filter { KeyboardShortcuts.getShortcut(for: KeyboardShortcuts.Name($0)) != nil }.count
        let extraRows = extra()
        return SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t(group.titleKey)) {
                Text(String(format: L10n.t("已设 %d / %d"), set, actions.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HotkeyGrid(cells: actions.map { action in
                AnyView(HotkeyCell(icon: action.iconName, title: L10n.t(action.titleKey), action: action) {
                    ShortcutRecorderControl(name: KeyboardShortcuts.Name(action))
                })
            })
            extraRows
        }
    }

    /// 这张卡此刻摆出来的格子。「展开/收起触控栏歌词」只在这台 Mac 此刻有触控栏时出现,同菜单栏「快速开关」那一项;
    /// 设置搜索跟着收放(17 章决策 40)。
    private func visibleActions(in group: LyrimuseAction.ShortcutGroup) -> [LyrimuseAction] {
        let actions = LyrimuseAction.shortcutLayout.first { $0.group == group }?.actions ?? []
        return actions.filter { $0 != .toggleTouchBarLyricsHotkey || touchBar.isPresent }
    }

    // 每次调整的步长——跟菜单栏"歌词时间轴"共用同一个值,这里改了菜单里的按钮文案/
    // 快捷键的实际调整量会一起变。0.05~2s 区间对"手动校准"这个场景够用。
    //
    // 数值必须作为**独立内容**摆在 Stepper 外面,不能塞进 Stepper 的 label:
    // SettingsRow 对尾部控件统一套了 .labelsHidden(),而 Stepper 恰恰是把数值画在 label 里的——
    // 放进去会被一并藏掉,界面上只剩一对光秃秃的上下箭头。
    //
    // 用完整的 SettingsRow 而不是一格:只有"步长"两个字说不清调的是什么,配上副标题才自解释,
    // 所以它横跨两列、排在格子下面。
    private var stepRow: some View {
        SettingsRow(
            icon: "timer",
            title: L10n.t("步长"),
            subtitle: L10n.t("每按一次调整的幅度")
        ) {
            HStack(spacing: 8) {
                Text(String(format: L10n.t("%@ 秒"), AppSettings.formattedSeconds(ms: settings.lyricsOffsetStepMs)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("", value: Binding(
                    get: { Double(settings.lyricsOffsetStepMs) / 1000 },
                    set: { settings.lyricsOffsetStepMs = Int(($0 * 1000).rounded()) }
                ), in: 0.05...2.0, step: 0.05)
                .namedForAccessibility()
            }
        }
    }

    /// 「深度链接」卡:打开类的 `lyrimuse://` 链接,跟上面几张卡同一套两列格子,每格行尾拷贝(链接本身在拷贝按钮的悬停
    /// 提示里);动作类的在上面各格悬停时拷贝。设置页链接还能带页面和分段(`lyrimuse://settings/lyrics/manage`),不一一
    /// 列出,最后一格开对外文档 docs/url-scheme(.zh-CN).md。见 14 章决策 94、121、123。
    /// 平时收起,点卡头展开;设置搜索点名「深度链接」时
    /// 自己展开(被点名的就是卡头那一行,收着也看得见,展开是为了让人接着看下面的链接)。
    private var linksCard: some View {
        // 带参数的几条拷贝的是一条示例,可选值写在名字后的「?」里;x-callback 那条给的是不带 x-success 的写法,快捷指令的
        // 「打开 X-Callback URL」会自己补上回传地址。
        let links: [(icon: String, title: String, link: LyrimuseDeepLink, help: String?)] = [
            ("gearshape", L10n.t("打开设置"), .settings(path: "", checkForUpdates: false), nil),
            ("list.bullet.rectangle", L10n.t("打开歌词管理"), .lyricsManager, nil),
            ("text.quote", L10n.t("打开歌词窗口"), .lyricsWindow, nil),
            ("magnifyingglass", L10n.t("搜索歌词"), .lyricsSearch, nil),
            ("menubar.rectangle", L10n.t("打开菜单栏面板"), .menuBarPanel(quick: nil), nil),
            ("hand.wave", L10n.t("打开引导"), .onboarding, nil),
            ("arrow.down.circle", L10n.t("检查更新"), .settings(path: "/software-update", checkForUpdates: true), nil),
            ("doc.on.clipboard", L10n.t("拷贝当前歌词（含译文）"), .copyLyricWithTranslation, nil),
            ("arrowshape.turn.up.backward", L10n.t("获取正在播放"), .nowPlayingCallback(success: nil),
             L10n.t("在快捷指令中通过「打开 X-Callback URL」打开，歌名、歌手、专辑和当前歌词将作为参数返回")),
            ("shuffle", L10n.t("设置播放模式"), .setPlayMode(.shuffle),
             L10n.t("mode 可选 list、shuffle、repeat-all、repeat-one")),
            ("rectangle.3.group", L10n.t("指定显示哪些歌词"), .setSurfaces(overlay: true, notch: false, menuBar: true),
             L10n.t("overlay、notch、menubar 设为 1 表示显示、0 表示隐藏，仅需包含要更改的参数")),
            ("timer", L10n.t("设置歌词偏移"), .setLyricsOffset(ms: -300),
             L10n.t("ms 单位为毫秒，正值提前、负值延后，范围为 ±10000")),
        ]
        let cells = links.compactMap { item in
            item.link.url(scheme: LyrimuseIdentity.urlScheme).map { url in
                AnyView(HotkeyCell(icon: item.icon, title: item.title, help: item.help) { CopyLinkButton(url: url) })
            }
        } + [AnyView(HotkeyCell(icon: "book", title: L10n.t("完整说明"), help: L10n.t("所有链接、参数和设置页路径")) {
            referenceButton
        })]
        return SettingsCard(cornerRadius: 18) {
            linksHeader
            if linksExpanded {
                Divider()
                HotkeyGrid(cells: cells)
            }
        }
        // onAppear 管「从别的页搜过来、这张卡刚建出来」,onChange 管「卡已经在屏、信号后到」。
        .onAppear { expandLinksForSearch(highlightedTitles) }
        .onChange(of: highlightedTitles) { _, titles in expandLinksForSearch(titles) }
    }

    /// 「完整说明」那一格的打开按钮:按界面语言开 GitHub 上的对外文档。
    private var referenceButton: some View {
        Button {
            ExternalOpener.open(LyrimuseDeepLink.referenceURL(language: L10n.current))
        } label: {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.glassIcon())
        .foregroundStyle(.secondary)
        .help(L10n.t("在浏览器中打开"))
        .accessibilityLabel(L10n.t("在浏览器中打开"))
    }

    private func expandLinksForSearch(_ titles: Set<String>) {
        guard !linksExpanded, titles.contains(L10n.t("深度链接")) else { return }
        withAnimation(.settingsCardReveal) { linksExpanded = true }
    }

    /// 「深度链接」卡头:整行可点,三角形跟着转,同「全部设置」抽屉那一行(`OverlayAllSettingsDrawer.disclosureHeader`)。
    private var linksHeader: some View {
        Button {
            withAnimation(.settingsCardReveal) { linksExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(linksExpanded ? 90 : 0))
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("深度链接"))
                        .font(.system(size: 13))
                    Text(L10n.t("可在快捷指令、Raycast、Alfred 等工具中打开；将指针悬停在上方的快捷键上，可拷贝对应操作的链接"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .settingsSearchHighlight(title: L10n.t("深度链接"))
        .accessibilityLabel(L10n.t("深度链接"))
        .accessibilityValue(linksExpanded ? L10n.t("已展开") : L10n.t("已折叠"))
    }
}

/// 快捷键页一格:图标 + 名字(+ ?)+ 尾部控件(录制框,或深度链接卡的拷贝 / 打开按钮),一行。名字放不下折成两行
/// (字号不缩),两行还放不下才截断(悬停看全名)。
/// 自绘的格子不会自动挂设置搜索高亮(只有 SettingsRow / SettingsCardHeader 会),这里手挂。
private struct HotkeyCell<Recorder: View>: View {
    let icon: String
    let title: String
    /// 这一格的动作;给了就在指针悬停时把行首图标换成「拷贝链接」(`lyrimuse://action/…`,14 章决策 94)。
    let action: LyrimuseAction?
    let help: String?
    @ViewBuilder let recorder: () -> Recorder
    @State private var hovering = false

    init(icon: String, title: String, action: LyrimuseAction? = nil, help: String? = nil,
         @ViewBuilder recorder: @escaping () -> Recorder) {
        self.icon = icon
        self.title = title
        self.action = action
        self.help = help
        self.recorder = recorder
    }

    var body: some View {
        let link = action.flatMap { LyrimuseDeepLink.action($0, on: nil, stepSeconds: nil).url(scheme: LyrimuseIdentity.urlScheme) }
        HStack(spacing: 9) {
            // 拷贝链接借行首图标那一格:两列格子挤不下第二颗常驻按钮,另占位置会把名字压小、录制框挤出卡片。
            ZStack {
                SymbolImage(name: icon, size: 13)
                    .foregroundStyle(.secondary)
                    // 锁拉丁语区,理由同 SettingsRow 里那处注释(SF Symbols 的部分符号有 CJK 变体)。
                    .environment(\.locale, Locale(identifier: "en"))
                    .accessibilityHidden(true)
                    .opacity(hovering && link != nil ? 0 : 1)
                if let link {
                    CopyLinkButton(url: link)
                        .opacity(hovering ? 1 : 0)
                }
            }
            .frame(width: 18)
            // 名字先拿宽度(layoutPriority),放得下就不折行;最小宽度防录制框键帽多时把名字挤成一列竖字。
            // 理想宽度写成下限:`HotkeyGrid` 按格子的理想宽度判两列放不放得下。
            Text(title)
                .font(.system(size: 13))
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 104, idealWidth: 104, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .help(title)
            if let help { HelpButton(text: help) }
            Spacer(minLength: 6)
            recorder()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .settingsSearchHighlight(title: title)
        .settingsControlName(title)
    }
}

/// 拷贝一条 `lyrimuse://` 链接;拷完图标换成对勾一会儿。悬停提示带上链接本身,不拷也看得见是哪一条。
struct CopyLinkButton: View {
    let url: URL
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.glassIcon())
        .foregroundStyle(copied ? Color.green : Color.secondary)
        .help(copied ? L10n.t("已拷贝") : L10n.t("拷贝链接") + "\n" + url.absoluteString)
        .accessibilityLabel(L10n.t("拷贝链接"))
    }
}

/// 两列排的格子,行与行之间一条贯穿的发丝线,两列之间一条竖线;单数时最后一行右边空着。
/// 两列放不下(名字长的语言、窗口拖窄)时整张卡改成一列:格子压不到比名字下限 + 尾部控件更窄,硬排两列会把整个分栏撑出窗口。
/// 判据靠 `HotkeyCell` 的理想宽度等于它的最小宽度(名字列 `idealWidth` = 下限),别把那个 idealWidth 去掉。
private struct HotkeyGrid: View {
    let cells: [AnyView]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(columns: 2)
            grid(columns: 1)
        }
    }

    private func grid(columns: Int) -> some View {
        let rows = (cells.count + columns - 1) / columns
        return VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                if row > 0 { Divider() }
                HStack(spacing: 0) {
                    cells[row * columns]
                    if columns == 2 {
                        Divider()
                        if row * 2 + 1 < cells.count {
                            cells[row * 2 + 1]
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// 「关于」分类。
//
// 页头承担「身份 + 首要动作」:图标、名字、可点击拷贝的版本胶囊(反馈问题时最常被问的就是
// "什么版本、什么芯片、什么系统")、一句 tagline、「去 GitHub 点个 star」
// 大按钮(带 star 数)和下面一排(咖啡、官网、三个社群)—— 不用滚动就能到达这一页最常用的动作。
//
// 卡片按意图分四张并加 SettingsCardHeader:更新 / 反馈 / 许可与版权 / 诊断与数据。
// 每张两三行,标题行 12pt 次要色把层级拉开,跟别的页同一套规则;每一行都有副标题,不点进去
// 也知道会到哪里。 别摊回一张八行的长卡 —— 更新开关、外链、法律说明三种不相干的东西混在
// 一起、没有任何分组标签,读者只能从上往下扫。
/// 「怎么打开」那个气泡:在洛雪里要点的三步(字取自洛雪自己的界面),和一颗把洛雪拉到前台的键(它没有直达设置页的链接)。
private struct LXOpenAPIGuide: View {
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("1. 在洛雪音乐中打开「设置」，找到「开放 API」"))
                Text(L10n.t("2. 勾选「启用开放 API 服务」"))
                Text(L10n.t("3. 无需勾选「允许来自局域网的访问」"))
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Button(L10n.t("打开洛雪音乐")) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: PlaybackPlayer.lxMusic.bundleIdentifier) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                dismiss()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

/// 「开启方法」那个气泡:在 Pear Desktop 里要点的两步(菜单名取自 Pear 自己的界面),和一颗把它拉到前台的键。
private struct PearAPIGuide: View {
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("1. 在 Pear Desktop 的「插件」菜单中打开「API 服务器 [测试]」，勾选「已启用」"))
                Text(L10n.t("2. 首次连接时，在 Pear Desktop 弹出的窗口中点「允许」"))
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Button(L10n.t("打开 Pear Desktop")) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: PlaybackPlayer.pearDesktop.bundleIdentifier) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                dismiss()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

/// 「开启方法」那个气泡:在 Aeri(旧名 ytm-rs)里要点的一步(分区名取自它自己的界面),和一颗把它拉到前台的键。
private struct YtmRsRemoteGuide: View {
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(format: L10n.t("在 %@ 的「设置」中找到「连接」，打开「Stream Deck」"), PlaybackPlayer.ytmRs.displayName))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(format: L10n.t("打开 %@"), PlaybackPlayer.ytmRs.displayName)) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: PlaybackPlayer.ytmRs.bundleIdentifier) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                dismiss()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }
}

private struct AboutSettingsTab: View {
    /// 「缓存」那一行显示的大小;算完之前不显示。
    @State private var cacheSize: Int64?
    @State private var showClearCacheWarning = false
    // 只为更新开关和 star 数订阅 —— 这一页其余内容都是静态的。两个都是单例、不是 @StateObject:
    // 离开设置页再回来不该重读缓存、更不该重复发请求。
    @ObservedObject private var updater = SparkleUpdaterManager.shared
    @ObservedObject private var githubStars = GitHubStarsService.shared
    /// 这一页不读 AppSettings 的任何字段,订阅它是为了切界面语言时重跑 body、让下面的 `.id(L10n.current)`
    /// 换身份整页重建(不订阅的话切语言后这一页不刷新)。
    @ObservedObject private var settings = AppSettings.shared
    /// 版本胶囊刚被点过(版本信息已在剪贴板)的短暂反馈态,1.6 秒后自动复原。
    @State private var versionCopied = false
    /// 上面那个反馈态的失效令牌(同 iCloudJustSavedToken):1.6 秒内连点两下时,第一次的计时到点不把第二次的提前收掉。
    @State private var versionCopiedToken = 0
    /// 节日彩蛋:图标换成节日那张、祝福一句,连点图标 5 次来一阵(Settings/FestivalEasterEgg.swift)。
    @Environment(\.settingsFestival) private var festival
    @State private var iconTaps = SeasonalEasterEgg.TapStreak()
    /// 每凑够一次加一,`FestivalBurstOverlay` 看它变了就来一阵。
    @State private var festivalBursts = 0
    /// 最近这一阵是不是金色版(`SeasonalEasterEgg.isGoldenBurst`),跟 `festivalBursts` 同时改。
    @State private var festivalGolden = false
    /// 愚人节那一阵图标原地转过几圈(`SeasonalEasterEgg.burstSpinsIcon`),只增不减,转角是它乘 360°。
    @State private var iconTurns = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var versionString: String { SparkleUpdaterManager.appVersionString }

    var body: some View {
        // 页头不走 SettingsPage 的 title/subtitle/heroImage 三件套:那套只能摆"图 + 标题 + 一句话",
        // 这里还要塞版本胶囊、两颗按钮和一行小字,所以用自定义页头容器(跟账号页同一个)。
        SettingsPageCustomHeader {
            hero
        } content: {
            // 两张卡:更新与帮助 / 诊断与数据。许可与版权三项只是外部打开一个文件,放在页脚一行。
            VStack(spacing: 14) {
                helpCard
                diagnosticsCard
            }
            .background { LastfmGlassGlow() }
            legalFooter
        }
        // SwiftUI 有时不会在语言切换后重新执行某些嵌套内容的 body(取决于该内容自己的
        // 存储属性有没有变,而非父视图是否重新渲染,详见 AccountLinkingTab.swift 里
        // DestinationStatus.label 的注释)。用 .id(L10n.current) 把整页的身份跟当前语言
        // 绑死,语言一变就强制整体重新构造,不需要逐个排查哪里在跳过刷新。
        .id(L10n.current)
        // star 数:进这一页时**问一次要不要更新**,真发不发由 `GitHubStars.shouldRefresh`
        // 决定(6 小时 TTL + 失败退避)。放在 .task 而不是 App 启动时:这个数字只在这一页
        // 出现,没人看的时候不该占用户的网络。
        // 挂在 `.id(L10n.current)` **之后**:挂在前面的话切语言会重建视图身份、把这个
        // task 连同它的请求一起取消再重来,白发一次(这一页每个 .task 都要守这条)。
        .task { await githubStars.refreshIfStale() }
        .overlay {
            if let festival {
                FestivalBurstOverlay(festival: festival, trigger: festivalBursts, golden: festivalGolden).id(festival)
            }
        }
        .onReceive(SeasonalEasterEggState.shared.burstRequests) { forceGolden in
            if festival != nil { fireFestivalBurst(forceGolden: forceGolden) }
        }
    }

    /// 来一阵:粒子和祝福交给 `FestivalBurstOverlay`,约 1/50 是金色版(`forceGolden` 跳过掷骰,只给调试深链用);
    /// 愚人节另让图标原地转一圈。见 14 章决策 302、346。
    private func fireFestivalBurst(forceGolden: Bool = false) {
        let golden = forceGolden || SeasonalEasterEgg.isGoldenBurst()
        festivalGolden = golden
        festivalBursts &+= 1
        SeasonalEasterEggState.shared.bursts += 1
        if golden { SeasonalEasterEggState.shared.goldenBursts += 1 }
        guard SeasonalEasterEgg.burstSpinsIcon(festival: festival, reduceMotion: reduceMotion) else { return }
        withAnimation(.spring(response: 0.9, dampingFraction: 0.72)) { iconTurns &+= 1 }
    }

    // MARK: 页头

    private var hero: some View {
        VStack(spacing: 8) {
            // 图标本身带圆角和描边,这里只给一层软阴影让它从底色上"抬起来";不加发光 / 渐变底 ——
            // 图标的粉色已经够跳,再铺一层就腻了。节日里整张换成那个节日的,阴影用图自带的。
            LyrimuseFestivalAppIcon(side: 96, originalShadow: true)
                .rotationEffect(.degrees(Double(iconTurns) * 360))
                // 连点 5 次的彩蛋,界面上不提示。不在节日里点了什么都不做。
                .onTapGesture {
                    guard festival != nil, iconTaps.register(at: ProcessInfo.processInfo.systemUptime) else { return }
                    fireFestivalBurst()
                }
                .padding(.bottom, 6)
            // 显示名取自 LyrimuseIdentity,不写死。
            Text(LyrimuseIdentity.displayName)
                .font(.system(size: 24, weight: .bold))
            versionChip
            Text(L10n.t("Lyric × Muse：把歌词交给音乐女神"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if let festival {
                FestivalGreeting(festival: festival)
                    .font(.system(size: 12, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            starButton
                .padding(.top, 8)
            Text(L10n.t("免费开源，感谢支持"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                // 捐赠页是独立的通用小仓库 Yudaotor/donate(GitHub Pages),按界面语言打开对应那一版。
                Button {
                    ExternalOpener.open(FeedbackLinks.donatePageURL(language: L10n.current))
                } label: {
                    Label(L10n.t("请作者喝杯咖啡"), systemImage: "cup.and.saucer.fill")
                }
                .settingsProminentGlassButton(tint: .orange)
                Button {
                    ExternalOpener.open(FeedbackLinks.websiteURL(language: L10n.current))
                } label: {
                    Label(L10n.t("官网"), systemImage: "globe")
                }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
                .settingsSearchHighlight(title: L10n.t("官网"))
                // Discord、Telegram、QQ 群三颗只放标志、不带字,去向写在悬停提示和读屏标签里。品牌图本身铺满整颗圆,
                // 别套玻璃圆框(框里再放一块圆角方图是两层形状)。见 14 章决策 80、110、111、151。
                Button {
                    ExternalOpener.open(FeedbackLinks.discordInviteURL)
                } label: {
                    accountIconBadge(.discord, size: AboutBrandCircleButtonStyle.diameter,
                                     cornerRadius: AboutBrandCircleButtonStyle.diameter / 2)
                }
                .buttonStyle(AboutBrandCircleButtonStyle())
                .help(L10n.t("Discord 社区"))
                .accessibilityLabel(L10n.t("Discord 社区"))
                .accessibilityHint(L10n.t("与其他用户交流，也可在此提问或提出建议"))
                .settingsSearchHighlight(title: L10n.t("Discord 社区"))
                Button {
                    ExternalOpener.open(FeedbackLinks.telegramInviteURL)
                } label: {
                    Image(nsImage: telegramBadgeImage)
                        .resizable()
                        .frame(width: AboutBrandCircleButtonStyle.diameter, height: AboutBrandCircleButtonStyle.diameter)
                        .clipShape(Circle())
                }
                .buttonStyle(AboutBrandCircleButtonStyle())
                .help(L10n.t("Telegram 群组"))
                .accessibilityLabel(L10n.t("Telegram 群组"))
                .accessibilityHint(L10n.t("与其他用户交流，也可在此提问或提出建议"))
                .settingsSearchHighlight(title: L10n.t("Telegram 群组"))
                Button {
                    ExternalOpener.open(FeedbackLinks.qqGroupURL)
                } label: {
                    Image(nsImage: qqGroupBadgeImage)
                        .resizable()
                        .frame(width: AboutBrandCircleButtonStyle.diameter, height: AboutBrandCircleButtonStyle.diameter)
                        .clipShape(Circle())
                }
                .buttonStyle(AboutBrandCircleButtonStyle())
                .help(L10n.t("QQ 群"))
                .accessibilityLabel(L10n.t("QQ 群"))
                .accessibilityHint(L10n.t("与其他用户交流，也可在此提问或提出建议"))
                .settingsSearchHighlight(title: L10n.t("QQ 群"))
            }
            .buttonBorderShape(.capsule)
            .padding(.top, 4)
        }
        // 撑满卡片列的宽度,装饰层才铺得到两侧(否则 background 只有居中那一列文字那么宽)。
        .frame(maxWidth: .infinity)
        // 两侧的柔光和漂浮音符。纯装饰:不参与布局、不吃点击、减弱动态效果时静止,细节见
        // AboutHeroBackdrop 头注。
        .background { AboutHeroBackdrop() }
    }

    /// 「去 GitHub 点个 star」大按钮,右半是仓库此刻的 star 数;取不到就连分隔线一起不画(nil 而不是 0,见 GitHubStarsService 头注)。
    private var starButton: some View {
        Button {
            StarPromptCenter.shared.openRepository()
        } label: {
            HStack(spacing: 7) {
                GitHubMark()
                    .frame(width: 15, height: 15)
                    .accessibilityHidden(true)
                Text(L10n.t("去 GitHub 点个 star"))
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                if let stars = githubStars.starCount {
                    Rectangle()
                        .frame(width: 1, height: 14)
                        .opacity(0.22)
                        .padding(.horizontal, 2)
                    GitHubStarCount(count: stars, numberFont: .system(size: 13, weight: .semibold))
                }
            }
            .fixedSize()
        }
        .buttonStyle(GradientRimGlassButtonStyle())
    }

    /// 「版本 1.4.0 · Apple Silicon」胶囊。点一下把完整版本信息拷进剪贴板 —— 反馈问题时最常被问到的
    /// 三样(App 版本、芯片架构、系统版本)一次带齐;1.6 秒内显示「已复制版本信息」再复原。
    private var versionChip: some View {
        Button {
            copyVersionInfo()
        } label: {
            HStack(spacing: 6) {
                if versionCopied {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(L10n.t("已拷贝版本信息"))
                } else {
                    Text(String(format: L10n.t("版本 %@"), versionString))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(FeedbackLinks.architectureName)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        // 玻璃胶囊,同页头「官网」那颗。
        .buttonStyle(SettingsGlassHoverButtonStyle())
        .settingsCardBackground(cornerRadius: .greatestFiniteMagnitude)
        .help(L10n.t("点按拷贝版本信息，便于反馈问题"))
        .animation(.easeInOut(duration: 0.15), value: versionCopied)
    }

    private func copyVersionInfo() {
        let os = FeedbackLinks.macOSVersionString(ProcessInfo.processInfo.operatingSystemVersion)
        let text = "Lyrimuse \(versionString) (\(FeedbackLinks.architectureName)) · macOS \(os)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        versionCopied = true
        versionCopiedToken &+= 1
        let token = versionCopiedToken
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard versionCopiedToken == token else { return }
            versionCopied = false
        }
    }

    // MARK: 卡片

    /// 「更新与帮助」:四行都是整行可点的入口,不放「打开 / 前往」按钮。行尾「›」= 在设置里翻页(软件更新),
    /// 「↗」= 在浏览器里打开。
    ///
    /// 软件更新:检查 / 下载 / 安装的界面都在「软件更新」页(Settings/SoftwareUpdatePage.swift),这里只留一行
    /// 带当前状态的入口。
    ///
    /// 反馈问题进 issue 模板选择页,版本、系统、播放器已经填好;行尾的邮件图标给没有 GitHub 账号的人,邮箱写在悬停提示里,
    /// 按右键可拷贝地址。「使用求助」进讨论区的问答分类。反馈问题和邮件都走 `FeedbackReporter`,
    /// 菜单栏右键菜单的「反馈问题…」也是,见 14 章决策 57、59。
    private var helpCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("更新与帮助"))
            SettingsLinkRow(icon: "arrow.triangle.2.circlepath", title: L10n.t("软件更新"),
                         subtitle: updateSubtitle, opensExternally: false) {
                AppActions.shared.requestSettings(.softwareUpdate)
            }
            CardDivider()
            SettingsLinkRow(icon: "exclamationmark.bubble", title: L10n.t("反馈问题"),
                         subtitle: L10n.t("在 GitHub 新建 issue，自动附带版本、系统与播放器信息"),
                         opensExternally: true) {
                FeedbackReporter.openNewIssue()
            } accessory: {
                Button { FeedbackReporter.openEmail() } label: { Image(systemName: "envelope") }
                    .buttonStyle(.glassIcon())
                    .foregroundStyle(.secondary)
                    .help(String(format: L10n.t("无 GitHub 账号时，可发送邮件至 %@；右键点按可拷贝地址"), FeedbackLinks.feedbackEmail))
                    .accessibilityLabel(L10n.t("邮件反馈"))
                    .actionContextMenu {
                        Button(L10n.t("拷贝邮箱地址"), systemImage: "doc.on.doc") { FeedbackReporter.copyEmailAddress() }
                    }
            }
            CardDivider()
            SettingsLinkRow(icon: "questionmark.bubble", title: L10n.t("使用求助"),
                         subtitle: L10n.t("在 GitHub 讨论区的问答分类中提问"), opensExternally: true) {
                ExternalOpener.open(FeedbackLinks.helpURL)
            }
            CardDivider()
            SettingsLinkRow(icon: "list.bullet.rectangle", title: L10n.t("功能清单"),
                         subtitle: L10n.t("全部功能、所在位置及默认状态"), opensExternally: true) {
                ExternalOpener.open(FeedbackLinks.featureListURL(language: L10n.current))
            }
        }
    }

    /// 「检查更新」那一行的副标题:已经查到新版本就说新版本(文案跟菜单栏面板底栏那一格同一套);
    /// 否则说上次什么时候查过;从没查过就直说。
    private var updateSubtitle: String {
        if let update = updater.shownItem {
            // 两个 L10n.t 分开写:三目塞进 L10n.t 里,文案守卫(parity 脚本 / selftest)扫不到字面量。
            return String(format: update.downloaded ? L10n.t("%@ 已下载，点按安装") : L10n.t("有新版本 %@"),
                          update.version)
        }
        guard let date = updater.lastUpdateCheckDate else { return L10n.t("尚未检查更新") }
        let formatter = DateFormatter()
        // 跟界面语言走,不跟系统 Locale(理由见 L10n.locale 的注释)。
        formatter.locale = L10n.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return String(format: L10n.t("上次检查：%@"), formatter.string(from: date))
    }

    /// 页脚:许可与版权三项是三个外部链接(正文只在 README 维护,见 LegalNotices / LegalNoticeLinks 头注),
    /// 下面一行版权。THIRD_PARTY_LICENSES 随包分发,分发条款要求「随附」,所以入口必须留着,不能删掉。
    private var legalFooter: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                legalLink(L10n.t("版权说明")) { LegalNotices.openUsageNotice() }
                Text("·").foregroundStyle(.tertiary)
                legalLink(L10n.t("第三方许可")) { LegalNotices.openThirdPartyLicenses() }
                Text("·").foregroundStyle(.tertiary)
                legalLink(L10n.t("开源许可证")) { LegalNotices.openLicense() }
            }
            Text("© 2026 Yudaotor · GPL-3.0")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5))
        .padding(.top, 2)
    }

    /// 页脚里的一个链接。自绘的控件不会自动挂搜索高亮(只有 SettingsRow / SettingsCardHeader 会),手挂。
    private func legalLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.link)
            .settingsSearchHighlight(title: title)
    }

    /// 「诊断与数据」:各行说明全写在常显副标题里,这张卡不放「?」。
    private var diagnosticsCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("诊断与数据"))
            // 把引擎日志、App 侧日志(系统统一日志)和关键状态(权限 / 常驻服务 / 各功能是否已配置)打成一个 .zip。
            // 导出只去掉账号凭据,曲目名和本机路径照样在里面(家目录只在崩溃报告那段改写成 ~),
            // 所以副标题不能写成「已脱敏」,要说清公开发布前先检查。
            SettingsRow(
                icon: "doc.text.magnifyingglass",
                title: L10n.t("导出诊断"),
                subtitle: L10n.t("打包日志、崩溃记录与运行状态，已移除账号凭证；含曲目名与本机路径，公开前请检查")
            ) {
                DiagnosticsExportButton(title: L10n.t("导出…"))
                    .buttonBorderShape(.capsule)
            }
            CardDivider()
            // 原始日志只在访达里选中,不在 App 里做查看界面(见 15 章「不做设置页实时日志视图」)。
            // App 自己的日志走系统统一日志,不在这个文件里。
            SettingsRow(
                icon: "doc.plaintext",
                title: L10n.t("运行日志"),
                // 说明单独成键,设置搜索目录的副标题用同一个键。
                subtitle: HomeFolderAccess.displayPath(LogFiles.engine.path) + " · " + L10n.t("歌词引擎的原始日志，供自行排查")
            ) {
                Button(L10n.t("在访达中显示")) {
                    let url = LogFiles.engine
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        ExternalOpener.open(url.deletingLastPathComponent())
                    }
                }
                .buttonBorderShape(.capsule)
            }
            CardDivider()
            // 这一行**不是备份手段**:它是给拿 dotfiles / chezmoi 管机器的人直接看活配置的入口,所以不放进
            // 「备份与迁移」那张卡 —— 两个同叫「在访达中显示」的按钮挨在一起却打开两个不同目录,用户会把活配置当备份去拷 / 删。
            //
            // 副标题里「账号凭据、外观与快捷键不在此处」必须常显:凭据在登录钥匙串、另两样在 UserDefaults,只拷这个文件夹
            // 会静默丢掉。
            SettingsRow(
                icon: "folder",
                title: L10n.t("数据文件夹"),
                // 路径按实际用的那个显示(还没搬走、或用户把旧目录做成了软链接时是 ~/.config/lyrimuse)。
                subtitle: (LyrimusePaths.configDir.path as NSString).abbreviatingWithTildeInPath + " · "
                    + L10n.t("纯文本格式，不含账号凭证、外观与快捷键；完整迁移请使用「备份与迁移」")
            ) {
                Button(L10n.t("在访达中显示")) {
                    NSWorkspace.shared.activateFileViewerSelecting([ConfigPortability.configFolderURL])
                }
                .buttonBorderShape(.capsule)
            }
            CardDivider()
            // 发什么见 Core Telemetry 头注;引导欢迎页有同一个开关。
            SettingsRow(
                icon: "chart.bar",
                title: L10n.t("发送匿名使用数据"),
                subtitle: L10n.t("用于改进 Lyrimuse：版本、系统、用了哪些功能、性能和崩溃报告，不含歌名和账号")
            ) {
                SettingsSwitch(isOn: $settings.telemetryEnabled)
            }
            CardDivider()
            // 「清理缓存」跟「清除全部设置」(备份与迁移卡)、uninstall.sh --purge(删除全部数据)是三件事:这一行只删能重新获取的。
            SettingsRow(
                icon: "internaldrive",
                title: L10n.t("缓存"),
                subtitle: (cacheSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " · " } ?? "")
                    + L10n.t("可重新获取的封面与查询结果")
            ) {
                Button(L10n.t("清理…")) { showClearCacheWarning = true }
                    .buttonBorderShape(.capsule)
            }
            .task { cacheSize = await Task.detached { CacheCleaner.size() }.value }
            .alert(L10n.t("要清理缓存吗？"), isPresented: $showClearCacheWarning) {
                Button(L10n.t("取消"), role: .cancel) {}
                Button(L10n.t("清理并重启")) {
                    Task { await CacheCleaner.clearAndRestart() }
                }
            } message: {
                Text(L10n.t("将删除动态封面和联网查询的缓存并立即重启，用到时会重新获取；设置、歌词与播放记录不受影响"))
            }
        }
    }
}


/// 设置窗口的 NSWindow 收尾配置:让它能拖边框改大小、能最小化。
///
/// SwiftUI 给 Settings scene 的 styleMask 是 32771(titled | closable | fullSizeContentView),
/// 没有 .resizable 和 .miniaturizable,而且内容的最小 / 最大尺寸每变一次都会重写一遍、摘掉 .resizable,
/// scene 修饰符 .windowResizability(...) 也改不动。所以两位交给 `WindowStyleMaskKeeper` 守着,被摘就补回
/// (14 章决策 193)。缩放下限是 SwiftUI 按 SettingsView 上声明的 minWidth/minHeight 写进 contentMinSize 的,
/// 这里不另设。
///
/// 开 .miniaturizable 是因为这扇窗内容多、不是改完就关的面板;收起来后在 Dock 右侧那段点回来,
/// 不受这个 App 是否显示 Dock 图标影响。
///
/// 这里**只**动 styleMask。别顺手改 collectionBehavior(.auxiliary / .fullScreenNone)
/// 或开 isMovableByWindowBackground —— "设置窗口拖不到另一块屏"跟这个窗口无关(全屏 Space
/// 本来就不接受任何窗口拖入,换别的 App 一样进不去),那些改动解决不了任何问题,留着只会
/// 给后来的人埋假线索。
struct SettingsWindowConfigurator: NSViewRepresentable {
    /// 顺带把窗口交给它盯可见性(预览停表用)。跟 styleMask 无关,只是这里是唯一拿得到 NSWindow 的地方。
    let surface: SettingsWindowSurface
    /// 侧栏现在的默认宽度(SettingsView.sidebarWidth)。变了就把侧栏放回这个宽度,见 SettingsSidebarCollapseGuard。
    let sidebarDefaultWidth: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = WindowHookView()
        view.setSidebarDefaultWidth(sidebarDefaultWidth)
        // 视图刚建好时还没挂进窗口,在它真正挂进窗口那一刻(viewDidMoveToWindow)再配。原来是推迟到下一个
        // runloop 取一次 view.window、拿不到就放弃 —— 那一拍还没挂上的话窗口拉不大、黄灯是灰的、预览停表也不接。
        view.onWindow = { window in
            surface.attach(window)
            // 节日的堆积只许堆在这扇窗里:它弹出的浮层、sheet 继承同一份环境值。
            FestivalPileKeeper.shared.host = window
            // `Settings` 场景默认给窗口的是 `.preference` 样式 —— AppKit 对它的定义就是
            // 「标题独占一行、工具栏项整体居中」,于是详情列最左那对前进/后退键被顶到了
            // 正中(实测截图)。`.unified` 让标题回到侧栏右边、跟工具栏项同一行,
            // `.navigation` 那一组才落在详情列的最左端,也就是系统「系统设置」那对键的位置。
            //
            // 为什么必须写 NSWindow、不能用 SwiftUI 的 `.windowToolbarStyle(.unified)`:
            // 那个 Scene 修饰符对 `Settings` 场景**无效**(加上之后版面一点没变,实测过一轮
            // 装机截图)。也不是 placement 判错了 —— 同一套 NavigationSplitView + 同一个
            // `.navigation`,放进 `WindowGroup`(默认样式与 `.expanded` 都试过)本来就落在最左;
            // 离线探针窗口把五种 placement 并排摆过一遍,`.navigation` 确实是最左那一档。
            window.toolbarStyle = .unified
            // 启动流程里 SwiftUI 按默认开出来的这扇当场关掉。先透明、下一拍再关,不闪一下;
            // 关完把透明度还原,Settings 场景下次可能还用这扇窗(14 章决策 62)。
            // 关窗期间不许有窗口动画:开 / 关动画结束时会把透明度还原成动画开始时的 0,盖掉这里设回的 1,
            // 之后再开设置复用的就是一扇看不见的窗(14 章决策 141)。
            if LaunchWindowPlan.dropsSettingsWindow(launching: LaunchPhase.isLaunching,
                                                    requested: LaunchPhase.settingsRequested) {
                let animation = window.animationBehavior
                window.animationBehavior = .none
                window.alphaValue = 0
                DispatchQueue.main.async {
                    window.close()
                    window.alphaValue = 1
                    window.animationBehavior = animation
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowHookView)?.setSidebarDefaultWidth(sidebarDefaultWidth)
    }

    /// 挂进窗口时回调一次;同一个窗口只配一次(窗口关了再开会重新挂进来)。
    private final class WindowHookView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        private weak var configured: NSWindow?
        /// 侧栏收不起来(SettingsSidebarCollapseGuard)。跟着这个视图活,窗口关了一起没。
        private let sidebarGuard = SettingsSidebarCollapseGuard()
        /// 能拖边框改大小、能最小化,被 SwiftUI 摘掉就补回。
        private let styleKeeper = WindowStyleMaskKeeper(required: [.resizable, .miniaturizable])

        func setSidebarDefaultWidth(_ width: CGFloat) {
            sidebarGuard.setDefaultWidth(width)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window !== configured else { return }
            configured = window
            styleKeeper.attach(to: window)
            onWindow?(window)
            sidebarGuard.attach(to: window)
        }
    }
}

/// 设置页里几处日期文字共用的格式化器:共用实例(原来 body 每次重算都新建一个 DateFormatter),
/// 每次用之前把 locale 设成界面语言 —— 不设就跟系统语言走,界面选英文、系统是中文时出现
/// "Verified working (3天前)" 这种混排(同「上次检查」那处的做法)。
@MainActor
private enum SettingsDateText {
    private static let mediumShortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    static func mediumShort(_ date: Date) -> String {
        mediumShortFormatter.locale = L10n.locale
        return mediumShortFormatter.string(from: date)
    }

    static func relative(_ date: Date) -> String {
        relativeFormatter.locale = L10n.locale
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

/// 卡片里一行橙色说明 + 行尾「打开系统设置」:系统那边关掉了什么、这边就不生效时用。
private struct SystemSettingsNote: View {
    let text: String
    let open: () -> Void

    var body: some View {
        SettingsRawRow(insetToText: true) {
            HStack(spacing: 8) {
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(L10n.t("打开系统设置"), action: open)
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
    }
}
