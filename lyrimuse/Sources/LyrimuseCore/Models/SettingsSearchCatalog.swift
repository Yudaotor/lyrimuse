import Foundation
import LyrimuseCoreBase

// 设置搜索的目录。
//
// 设置页的每一行(以及一张卡)在这里登记一条:它在哪个分类、哪个分段、哪个「全部设置」抽屉的
// 哪一组,标题是哪个 L10n 键。侧栏顶部的搜索框按它出结果,命中后按它翻页、展开抽屉、高亮那一行。
//
// 为什么是一张**静态表**而不是运行时登记:设置行分布在六个分类、十几个分段和三个默认折叠的抽屉里,
// 没显示出来的行根本不会 onAppear,运行时登记只能搜到当前页。静态表的代价是会漂——新加一行忘了登记,
// 搜不到就等于"不存在",比没有搜索更糟。所以 selftest「设置搜索」组有守卫:扫源码里每一处
// `SettingsRow(` / `SettingsSubRow(` / `SettingsCardHeader(` 的字面量标题,逐个核对都在这张表里
// (刻意不登记的写进那边的白名单),同时核对表里每个键都在 Localizable.xcstrings 里。
//
// 为什么放 LyrimuseCore:纯数据 + 纯函数(匹配、排序),selftest 才能直接 import 来核对;本地化
// (L10n.t)、翻页(UserDefaults)、高亮(SwiftUI)都在 App 侧 Settings/SettingsSearch.swift。
//
// 字段约定:
//   - `titleKey` / `alternateTitleKeys` / `subtitleKey` / `pathKeys` 全是 **L10n 键(简体原文)**,
//     App 侧 `L10n.t` 之后跟界面上那一行的 `title` 逐字相等——高亮就是拿这个相等判的,所以这里的
//     字面量必须跟调用点的 `L10n.t("…")` 一字不差(守卫核的正是这件事)。标题随状态变的行
//     (菜单栏「文字颜色 / 未唱到的颜色」)把两种写法都列上,哪个显示着就高亮哪个。
//   - `keywords` 是**额外可搜、不显示**的词(简体),给同义词和一张卡里没有独立行的选项用
//     (「歌词来源」卡登记全部源的界面全名,搜「QQ」「咪咕音乐」都能落到那张卡;全名包含简称,搜简称也命中)。不是 L10n 键,守卫不核。
//   - `sectionKey` / `sectionValue`:这个分类有二级分段时,命中后往哪个 UserDefaults 键写哪个值
//     (设置页那边是 @AppStorage,写了立刻翻过去)。键名与取值是跨文件契约,守卫扫源码核对。
//   - `drawer`:命中的行住在哪个「全部设置」抽屉里,抽屉看到它就自己展开(那三个抽屉默认折叠、
//     状态是 @State,不展开的话高亮的行根本不在屏幕上)。

public struct SettingsSearchEntry: Hashable, Sendable, Identifiable {
    public enum Destination: Hashable, Sendable {
        /// 侧栏「核心设置」六个分类之一,值是 App 侧 `SettingsTab` 的 rawValue(= case 名)。
        case tab(String)
        /// 账号页之一,值是 App 侧 `AccountDestination` 的 case 名(那个枚举没有 rawValue,
        /// App 侧用 `String(describing:)` 对回去)。
        case account(String)
        /// 「软件更新」页:不属于六分类,App 侧是 `SettingsSidebarItem.softwareUpdate`。
        case softwareUpdate
        /// 「实验室」总览页本身(上面的开关行),App 侧是 `SettingsSidebarItem.labs`。
        case labs
        /// 「实验室 › 自定义歌词来源」列表页,App 侧是 `SettingsSidebarItem.lyricPlugins`。
        case lyricPlugins
    }

    public let destination: Destination
    public let sectionKey: String?
    public let sectionValue: String?
    public let drawer: LyricsSurface?
    public let titleKey: String
    public let alternateTitleKeys: [String]
    public let subtitleKey: String?
    public let keywords: [String]
    public let pathKeys: [String]
    /// 「歌词显示 › 歌词窗口」那一段里这一行只在哪个尺寸的预览下才有:true = 只有迷你、false = 只有完整、
    /// nil = 两种都有(或不在那一段)。命中时 App 先把预览切到那个尺寸,行才在页面上(14 章决策 56)。
    public let lyricsWindowMini: Bool?

    public init(destination: Destination, sectionKey: String? = nil, sectionValue: String? = nil,
                drawer: LyricsSurface? = nil, titleKey: String, alternateTitleKeys: [String] = [],
                subtitleKey: String? = nil, keywords: [String] = [], pathKeys: [String],
                lyricsWindowMini: Bool? = nil) {
        self.destination = destination
        self.sectionKey = sectionKey
        self.sectionValue = sectionValue
        self.drawer = drawer
        self.titleKey = titleKey
        self.alternateTitleKeys = alternateTitleKeys
        self.subtitleKey = subtitleKey
        self.keywords = keywords
        self.pathKeys = pathKeys
        self.lyricsWindowMini = lyricsWindowMini
    }

    public var id: String {
        let dest: String
        switch destination {
        case .tab(let raw): dest = "tab:\(raw)"
        case .account(let name): dest = "account:\(name)"
        case .softwareUpdate: dest = "softwareUpdate"
        case .labs: dest = "labs"
        case .lyricPlugins: dest = "lyricPlugins"
        }
        return "\(dest)|\(sectionValue ?? "")|\(pathKeys.joined(separator: "/"))|\(titleKey)"
    }

    /// 表里出现过的全部 L10n 键(守卫用来逐个核对 catalog)。
    public var localizedKeys: [String] {
        [titleKey] + alternateTitleKeys + (subtitleKey.map { [$0] } ?? []) + pathKeys
    }
}

public enum SettingsSearchCatalog {
    /// 「歌词」页分段的 @AppStorage 键(SettingsView.swift `LyricsSettingsTab`)。
    public static let lyricsSectionKey = "settings:lyricsSection"
    /// 这个键还没写过时,那一页停在哪一段(= `LyricsSettingsTab.Section` 的第一个 case)。
    /// 设置窗的前进 / 后退拿它还原「还没换过分段」那个位置 —— 跟那边对不上,表现是后退之后
    /// 停在另一个分段。selftest 按源码里的枚举首个 case 钉着它。
    public static let lyricsSectionDefault = "fetch"
    /// 「歌词」页「歌词库」那一段的取值(`LyricsSettingsTab.Section.manage`)。菜单栏面板「歌词管理」那一格的
    /// 「全部设置…」拿它翻页;selftest 按源码里的枚举钉着它。
    public static let lyricsManageSectionValue = "manage"
    /// 「歌词」页「语言」那一段的取值(`LyricsSettingsTab.Section.translation`)。菜单栏面板「显示译文」「显示读音」两格背面的
    /// 「全部设置…」拿它翻页。
    public static let lyricsLanguageSectionValue = "translation"
    /// Last.fm 账号页分段的 @AppStorage 键(AccountLinkingTab.swift)。它带 `np:` 前缀是历史原因,
    /// 这里只写不新建。
    public static let lastfmSectionKey = "np:lastfmDetailSection"
    /// 同 `lyricsSectionDefault`,对应 `LastfmSection` 的第一个 case。
    public static let lastfmSectionDefault = "stats"
    /// Discord 账号页分段(显示内容 / 隐私)的 @AppStorage 键(AccountLinkingTab.swift `DiscordSection`)。
    public static let discordSectionKey = "np:discordSection"
    /// 同 `lyricsSectionDefault`,对应 `DiscordSection` 的第一个 case。
    public static let discordSectionDefault = "display"
    /// ListenBrainz 账号页分段(统计 / 榜单 / 足迹 / 规则)的 @AppStorage 键(AccountLinkingTab.swift `ListenBrainzSection`)。
    /// 跟 Last.fm 页的 `lastfmSectionKey` 一样用 `np:`、随配置导出;旧键 `settings:listenBrainzSection` 启动时搬过来
    /// (`ConfigPortability.renamedDefaultsKeys`)。见 12 章决策 137。
    public static let listenBrainzSectionKey = "np:listenBrainzDetailSection"
    /// 同 `lyricsSectionDefault`,对应 `ListenBrainzSection` 的第一个 case。
    public static let listenBrainzSectionDefault = "stats"
    /// 「播放器」页分段(播放器 / 联动 / 权限与服务)的 @AppStorage 键(SettingsView.swift `PlayerSettingsTab`)。
    public static let playerSectionKey = "settings:playerSection"
    /// 同 `lyricsSectionDefault`,对应 `PlayerSettingsTab.Section` 的第一个 case。
    public static let playerSectionDefault = "players"

    /// 「歌词显示」页第四段「歌词窗口」的分段取值(`AppearanceSettingsTab.Section.lyricsWindow`)。
    /// 前三段的取值来自 `LyricsSurface`,这一段没有对应的形态,所以单独在这里定义一份。
    public static let lyricsWindowSectionValue = "lyricsWindow"
    /// 「歌词窗口」那一段只在迷你预览下才有的行(按标题):完整尺寸那一套外观行不传字号、长句处理、歌词布局这些绑定,
    /// 「行为」「顶部信息」两组也只在迷你装配。设置页加了这类行要来这里登记。
    public static let lyricsWindowMiniOnlyTitles: Set<String> = [
        "字号", "歌词布局", "长句处理", "悬停时显示播放控制", "悬停时淡化", "淡化时点按穿透", "截屏时隐藏", "暂停时隐藏",
        "纯音乐/无歌词时隐藏", "广告时隐藏", "全屏时隐藏", "歌名", "歌手", "专辑", "封面", "时间", "宽度", "高度", "进度条",
    ]
    /// 只在完整预览下才有的行:「封面」那一组(含「动态封面」下面的「来源」)、「布局」里的对齐方式、控件大小、歌名大小和三格间距、
    /// 「字体」里的字号缩放、读音 / 译文大小和它们各自的字体、粗细,「景深」那一组,「颜色」里的 HDR 高亮和读音 / 译文颜色,
    /// 「背景」里的 Spotify Canvas。
    public static let lyricsWindowFullOnlyTitles: Set<String> = [
        "动态封面", "来源", "动态封面缓存", "对齐方式", "控件大小", "歌名大小", "HDR 高亮", "Spotify Canvas",
        "字号缩放", "读音大小", "译文大小", "行间距", "读音间距", "译文间距", "未唱变暗", "已唱变暗", "模糊",
        "读音字体", "译文字体", "读音粗细", "译文粗细", "读音颜色", "译文颜色",
    ]

    /// 「歌词显示」页「触控栏」那一段的分段取值(`AppearanceSettingsTab.Section.touchBar`)。跟歌词窗口一样
    /// 不是一个 `LyricsSurface`(见 `touchBar(_:sub:kw:)`),单独定义一份。
    public static let touchBarSectionValue = "touchBar"

    /// 「歌词显示」页「实时活动」那一段的分段取值(`AppearanceSettingsTab.Section.liveActivity`),同样不是一个 `LyricsSurface`。
    public static let liveActivitySectionValue = "liveActivity"
    /// 「在 Dock 中显示」关着时没有这一行。
    public static let dockProgressTitleKey = "在图标上显示播放进度"
    /// 那一段总开关的标题。没有触控栏的 Mac 上设置搜索只留这一条(落到「这台 Mac 没有触控栏」那张说明卡)。
    public static let touchBarToggleTitleKey = "触控栏歌词"
    /// 「快捷键」页「展开/收起触控栏歌词」那一行的标题。那一行只在有触控栏时出现,没有触控栏时设置搜索不收这一条。
    public static let touchBarHotkeyTitleKey = LyrimuseAction.toggleTouchBarLyricsHotkey.titleKey
    /// 灵动岛「左耳」音浪那一行的「跟随音乐跳动」按钮。系统录不了音频(macOS 14.2 以下)时没有这颗按钮,设置搜索不收这一条。
    public static let notchFollowsAudioTitleKey = "跟随音乐跳动"
    /// 「跟随声音」那张卡的两行。本机识别从 macOS 26 起才有,更早的系统上没有这张卡,搜索结果里也不列。
    public static let transcriptFollowTitleKey = "播客文字稿"
    public static let songAlignTitleKey = "歌曲歌词"
    /// 「翻译来源」卡里小牛翻译那一行的关键词。非中文界面收起那一行时(`TranslationEngineList.listed`)设置搜索不认这个词,
    /// 搜到了也看不到那一行(10 章决策 113、14 章决策 344)。
    public static let niuTransKeyword = "小牛翻译"

    /// 随设置显隐的一行:`condition` 为假时它不在页面上,搜到它时落到 `gate` 那一行(一起点亮、滚过去的就是那一行)。
    /// `condition` 是名字,真假由 App 侧 `SettingsSearchRouter.rowCondition` 按此刻的设置算,写法要跟那一行自己的
    /// 显隐同步。新加随设置显隐的行要来这里登记。
    public struct RowGate: Equatable, Sendable {
        /// 条目 `pathKeys` 的前缀(哪一段)。
        public let path: [String]
        public let title: String
        public let condition: String
        public let gate: String
        public init(_ path: [String], _ title: String, _ condition: String, _ gate: String) {
            self.path = path
            self.title = title
            self.condition = condition
            self.gate = gate
        }
    }

    public static let rowGates: [RowGate] = {
        let menuBar = ["歌词显示", "菜单栏"]
        let notch = ["歌词显示", "灵动岛"]
        let overlay = ["歌词显示", "悬浮歌词"]
        let touchBar = ["歌词显示", "触控栏"]
        let window = ["歌词显示", "歌词窗口"]
        let lastfm = ["Last.fm", "规则"]
        let listenBrainz = ["ListenBrainz", "规则"]
        var gates: [RowGate] = [
            RowGate(menuBar, "显示在", "menuBar.centerSelected", "歌词位置"),
            RowGate(menuBar, "宽度模式", "menuBar.centerIdle", "歌词位置"),
            RowGate(menuBar, "对齐方式", "menuBar.centerIdle", "歌词位置"),
            RowGate(menuBar, "副行", "menuBar.showsLyrics", "显示内容"),
            RowGate(menuBar, "无译文时", "menuBar.secondaryTranslation", "副行"),
            RowGate(menuBar, "无读音时", "menuBar.secondaryRomanization", "副行"),
            RowGate(menuBar, "已唱颜色", "menuBar.fillColorShown", "卡拉OK效果"),
            RowGate(menuBar, "文字颜色", "menuBar.colorRowsShown", "彩虹"),
            RowGate(menuBar, "已唱颜色", "menuBar.colorRowsShown", "彩虹"),
        ]
        // 灵动岛「歌词行」组:「歌词放在」选「不显示」时整组藏起;选「顶行」时只留管那一句怎么画的三项;选「耳朵」时对齐方式
        // 换成「耳朵里对齐」(`NotchLyricRowSettingsRows`)。
        for title in ["歌词颜色", "卡拉OK效果"] {
            gates.append(RowGate(notch, title, "notch.showLyrics", "歌词放在"))
        }
        gates.append(RowGate(notch, "对齐方式", "notch.lyricLineShown", "歌词放在"))
        gates.append(RowGate(notch, "耳朵里对齐", "notch.lyricsInEars", "歌词放在"))
        for title in ["副行", "无译文时", "无读音时", "高度", "显示封面", "封面位置", "悬停时淡化"] {
            gates.append(RowGate(notch, title, "notch.lyricRowShown", "歌词放在"))
        }
        // Last.fm「Scrobble 规则」:上面的「Scrobble 到 Last.fm」关着时整组换成一句提示,落到组标题上。
        for title in ["匹配模式", "歌名", "歌手", "Scrobble 时机", "Scrobble 短于 30 秒的曲目", "Scrobble 的播放器"] {
            gates.append(RowGate(lastfm, title, "lastfm.mirror", "Scrobble 规则"))
        }
        // ListenBrainz「规则」:页头的「提交收听到 ListenBrainz」关着时这几行换成一句提示,落到卡头「提交规则」。
        for title in ["匹配模式", "歌名", "歌手", "提交时机", "提交短于 30 秒的曲目", "提交收听的播放器"] {
            gates.append(RowGate(listenBrainz, title, "listenBrainz.submit", "提交规则"))
        }
        // 页头的「提交收听到 ListenBrainz」和待补交只在连着账号时出现,没连时那里是「账号信息」卡。
        gates.append(RowGate(["ListenBrainz"], "提交收听到 ListenBrainz", "listenBrainz.linked", "账号信息"))
        gates.append(RowGate(["ListenBrainz"], "待补交的收听", "listenBrainz.linked", "账号信息"))
        // Last.fm 页头的「Scrobble 到 Last.fm」和待补交只在连着账号时出现,没连时那里是欢迎卡。
        gates.append(RowGate(["Last.fm"], "Scrobble 到 Last.fm", "lastfm.linked", "账号信息"))
        gates.append(RowGate(["Last.fm"], "待补交的收听", "lastfm.linked", "账号信息"))
        // 网页歌词、OBS 的局域网链接那几行(`WebLyricsSettingsRows.showsRemoteAccess`):服务没开、没起来时落到服务自己那一行,
        // 开着但没允许局域网访问时落到「允许局域网访问」。备用链接另要这台 Mac 有 `.local` 名字和 IP 两个地址,只有一个时落到「访问链接」。
        for (path, name, service) in [(window, "web", "网页歌词"), (overlay, "obs", "OBS 输出")] {
            for title in ["访问链接", "备用链接（IP 地址）", "重置访问密钥"] {
                gates.append(RowGate(path, title, name + ".running", service))
                gates.append(RowGate(path, title, name + ".lan", "允许局域网访问"))
            }
            gates.append(RowGate(path, "备用链接（IP 地址）", name + ".ipLink", "访问链接"))
        }
        // 抽屉「内容」组里的「统计来源」只在两个账号都连着时出现,否则落到同组的「读音」。
        gates.append(RowGate(window, "统计来源", "listening.bothConnected", "读音"))
        gates += [
            RowGate(notch, "玻璃样式", "notch.glass", "风格"),
            RowGate(notch, "玻璃透明度", "notch.glass", "风格"),
            RowGate(notch, "实时刷新", "notch.liveGlass", "玻璃样式"),
            RowGate(notch, "模糊", "notch.standardGlass", "玻璃样式"),
            RowGate(notch, "变暗", "notch.standardGlass", "玻璃样式"),
            RowGate(notch, "封面位置", "notch.lyricRowArtwork", "显示封面"),
            RowGate(notch, "展开时预览下一句", "notch.lyricListOff", "多行歌词"),
            RowGate(notch, "展开时预览下一句", "notch.expandedNextLine", "副行"),
            RowGate(notch, "无译文时", "notch.secondaryTranslation", "副行"),
            RowGate(notch, "无读音时", "notch.secondaryRomanization", "副行"),
            RowGate(notch, "行数", "notch.lyricList", "多行歌词"),
            // 「跟随音乐跳动」的入口是音浪那一行开关左边的按钮,音浪关着时按钮不在(05 章决策 147)。
            RowGate(notch, "跟随音乐跳动", "notch.equalizer", "音浪"),
            RowGate(overlay, "未唱颜色", "overlay.karaoke", "卡拉OK效果"),
            RowGate(overlay, "未唱颜色", "overlay.notRainbow", "文字颜色"),
            RowGate(overlay, "描边颜色", "overlay.stroke", "文字描边"),
            RowGate(overlay, "描边粗细", "overlay.stroke", "文字描边"),
            RowGate(overlay, "玻璃浓淡", "overlay.glass", "背景"),
            RowGate(overlay, "玻璃样式", "overlay.liquidGlass", "背景"),
            RowGate(overlay, "玻璃透明度", "overlay.liquidGlass", "背景"),
            RowGate(overlay, "实时刷新", "overlay.liveGlass", "玻璃样式"),
            RowGate(overlay, "模糊", "overlay.standardGlass", "玻璃样式"),
            RowGate(overlay, "变暗", "overlay.standardGlass", "玻璃样式"),
            RowGate(overlay, "背景颜色", "overlay.backgroundColor", "背景"),
            RowGate(overlay, "悬停时不透明度", "overlay.fadeOnHover", "悬停时淡化"),
            RowGate(overlay, "播放控制触发区域", "overlay.hoverControls", "悬停时显示播放控制"),
            RowGate(["歌词显示", "实时活动"], "行数", "liveActivity.list", "样式"),
            RowGate(["歌词显示", "实时活动"], "宽度", "liveActivity.pillText", "右侧"),
            RowGate(touchBar, "封面位置", "touchBar.artwork", "显示封面"),
            RowGate(touchBar, "播放控制位置", "touchBar.controls", "显示播放控制"),
            RowGate(touchBar, "无译文时", "touchBar.secondaryTranslation", "副行"),
            RowGate(touchBar, "无读音时", "touchBar.secondaryRomanization", "副行"),
            RowGate(window, "方向", "lyricsWindow.gradient", "背景"),
            RowGate(window, "底部颜色", "lyricsWindow.gradient", "背景"),
            RowGate(window, "玻璃浓淡", "lyricsWindow.glass", "背景"),
            RowGate(window, "指定颜色", "lyricsWindow.customText", "文字颜色"),
            RowGate(window, "已唱颜色", "lyricsWindow.karaoke", "卡拉OK效果"),
            RowGate(window, "淡化时点按穿透", "lyricsWindow.miniFade", "悬停时淡化"),
            RowGate(window, "长句处理", "lyricsWindow.miniLayoutNotList", "歌词布局"),
            RowGate(window, "允许远程控制", "web.lan", "允许局域网访问"),
            RowGate(["歌词", "语言"], "翻译语言包", "translation.machine", "无译文时自动翻译"),
            RowGate(["歌词", "语言"], "Bergamot 翻译模型", "translation.machine", "无译文时自动翻译"),
            RowGate(["歌词", "语言"], "翻译来源", "translation.machine", "无译文时自动翻译"),
            RowGate(lastfm, "歌名", "lastfm.matchCustom", "匹配模式"),
            RowGate(lastfm, "歌手", "lastfm.matchCustom", "匹配模式"),
            RowGate(listenBrainz, "歌名", "listenBrainz.matchCustom", "匹配模式"),
            RowGate(listenBrainz, "歌手", "listenBrainz.matchCustom", "匹配模式"),
            RowGate(["歌词", "语言"], "日语读音", "romanization.japanese", "标注读音的语言"),
        ]
        return gates
    }()

    /// 搜到的这一行此刻不在页面上时该落到哪一行的标题(键);在页面上返回 nil。按 `rowGates` 的顺序找第一条条件为假的;
    /// 落点自己也藏着(灵动岛「展开时预览下一句」→「副行」→「收起时显示歌词」)就接着往上找,最多几层。
    public static func gateTitle(path: [String], title: String, isTrue: (String) -> Bool) -> String? {
        var current = title
        var found: String?
        for _ in 0..<4 {
            guard let rule = rowGates.first(where: {
                $0.title == current && path.starts(with: $0.path) && !isTrue($0.condition)
            }) else { break }
            found = rule.gate
            current = rule.gate
        }
        return found
    }

    /// 面包屑里不是 L10n 键的品牌名(AccountDestination.title 对这几个直接返回字面量)。守卫核
    /// 键是否在 catalog 里时跳过它们。
    public static let brandPathComponents: Set<String> = ["ListenBrainz", "Last.fm", "Discord"]

    // MARK: - 构造小工具(只在本文件用)

    private static func lyrics(_ section: String, _ title: String, alt: [String] = [], sub: String? = nil,
                               kw: [String] = [], group: String? = nil) -> SettingsSearchEntry {
        let sectionTitle: String
        switch section {
        case "fetch": sectionTitle = "来源"
        case "translation": sectionTitle = "语言"
        case "display": sectionTitle = "时间与断句"
        default: sectionTitle = "歌词库"
        }
        return SettingsSearchEntry(destination: .tab("lyrics"), sectionKey: lyricsSectionKey, sectionValue: section,
                                   titleKey: title, alternateTitleKeys: alt, subtitleKey: sub, keywords: kw,
                                   pathKeys: ["歌词", sectionTitle] + (group.map { [$0] } ?? []))
    }

    private static func player(_ section: String, _ title: String, alt: [String] = [], sub: String? = nil,
                               kw: [String] = [], group: [String] = []) -> SettingsSearchEntry {
        // 第一段跟页名同叫「播放器」,面包屑里不重复写它。
        let sectionPath: [String]
        switch section {
        case "players": sectionPath = []
        case "linkage": sectionPath = ["联动"]
        default: sectionPath = ["权限与服务"]
        }
        return SettingsSearchEntry(destination: .tab("player"), sectionKey: playerSectionKey, sectionValue: section,
                                   titleKey: title, alternateTitleKeys: alt, subtitleKey: sub, keywords: kw,
                                   pathKeys: ["播放器"] + sectionPath + group)
    }

    private static func surface(_ surface: LyricsSurface, _ title: String, alt: [String] = [], sub: String? = nil,
                                kw: [String] = [], group: String? = nil, inDrawer: Bool = true) -> SettingsSearchEntry {
        let sectionTitle: String
        switch surface {
        case .overlay: sectionTitle = "悬浮歌词"
        case .notch: sectionTitle = "灵动岛"
        case .menuBar: sectionTitle = "菜单栏"
        }
        return SettingsSearchEntry(destination: .tab("appearance"),
                                   sectionKey: LyricsSurface.appearanceSectionStorageKey,
                                   sectionValue: surface.appearanceSectionRawValue,
                                   drawer: inDrawer ? surface : nil,
                                   titleKey: title, alternateTitleKeys: alt, subtitleKey: sub, keywords: kw,
                                   pathKeys: ["歌词显示", sectionTitle] + (group.map { [$0] } ?? []))
    }

    /// 「歌词显示 › 歌词窗口」那一段。跟 `surface` 分开是因为这一段**不是**一个 `LyricsSurface`
    /// (歌词窗口没有常驻开关,进不了那个枚举),分段取值只能直接写字面量;selftest 拿
    /// `AppearanceSettingsTab.Section` 的源码枚举核它。这一段的「全部设置」抽屉不靠 `drawer`
    /// 字段展开(那个字段是 `LyricsSurface` 类型),靠行高亮信号,见 `LyricsWindowAllSettingsDrawer`。
    /// 只在一种尺寸下才有的行按两份名单标上 `lyricsWindowMini`。
    private static func lyricsWindow(_ title: String, alt: [String] = [], sub: String? = nil, kw: [String] = [],
                                     group: String? = nil) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("appearance"),
                            sectionKey: LyricsSurface.appearanceSectionStorageKey,
                            sectionValue: lyricsWindowSectionValue,
                            titleKey: title, alternateTitleKeys: alt, subtitleKey: sub, keywords: kw,
                            pathKeys: ["歌词显示", "歌词窗口"] + (group.map { [$0] } ?? []),
                            lyricsWindowMini: lyricsWindowMiniOnlyTitles.contains(title) ? true
                                : lyricsWindowFullOnlyTitles.contains(title) ? false : nil)
    }

    /// 「歌词显示 › 触控栏」那一段。跟 `lyricsWindow` 同理不是一个 `LyricsSurface`:触控栏有常驻开关、也按宽度断句
    /// (`LineBreakSurface.touchBar`),但进不了菜单栏面板那排磁贴。这一段的「全部设置」抽屉同歌词窗口那一段,搜索命中时
    /// 靠行高亮展开,`drawer` 留空。
    private static func touchBar(_ title: String, sub: String? = nil, kw: [String] = [],
                                 group: String? = nil) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("appearance"),
                            sectionKey: LyricsSurface.appearanceSectionStorageKey,
                            sectionValue: touchBarSectionValue,
                            titleKey: title, subtitleKey: sub, keywords: kw,
                            pathKeys: ["歌词显示", "触控栏"] + (group.map { [$0] } ?? []))
    }

    /// 「歌词显示 › 实时活动」那一段,同样不是一个 `LyricsSurface`。
    private static func liveActivity(_ title: String, sub: String? = nil, kw: [String] = [], group: String? = nil) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("appearance"),
                            sectionKey: LyricsSurface.appearanceSectionStorageKey,
                            sectionValue: liveActivitySectionValue,
                            titleKey: title, subtitleKey: sub, keywords: kw,
                            pathKeys: ["歌词显示", "实时活动"] + (group.map { [$0] } ?? []))
    }

    /// 「快捷键」页:「深度链接」卡、各个动作(格子、顺序、标题、关键词都取 `LyrimuseAction`)、「歌词时间轴」卡底下的「步长」。
    private static var shortcutEntries: [SettingsSearchEntry] {
        var entries = [shortcut("深度链接", sub: "可在快捷指令、Raycast、Alfred 等工具中打开；将指针悬停在上方的快捷键上，可拷贝对应操作的链接",
                                kw: ["深链", "URL", "URL Scheme", "x-callback", "文档", "lyrimuse://", "Raycast", "Alfred", "Stream Deck",
                                     "自动化", "拷贝链接"])]
        for (group, actions) in LyrimuseAction.shortcutLayout {
            entries += actions.map { shortcut($0.titleKey, kw: $0.searchKeywords) }
            if group == .timing {
                entries.append(shortcut("步长", sub: "每按一次调整的幅度", kw: ["偏移", "幅度"]))
            }
        }
        return entries
    }

    private static func shortcut(_ title: String, sub: String? = nil, kw: [String] = []) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("shortcuts"), titleKey: title, subtitleKey: sub,
                            keywords: kw + ["快捷键", "hotkey"], pathKeys: ["快捷键"])
    }

    private static func general(_ title: String, alt: [String] = [], sub: String? = nil, kw: [String] = [],
                                group: String? = nil) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("general"), titleKey: title, alternateTitleKeys: alt, subtitleKey: sub,
                            keywords: kw, pathKeys: ["通用"] + (group.map { [$0] } ?? []))
    }

    private static func about(_ title: String, sub: String? = nil, kw: [String] = [], group: String?) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .tab("about"), titleKey: title, subtitleKey: sub, keywords: kw,
                            pathKeys: ["关于"] + (group.map { [$0] } ?? []))
    }

    private static func softwareUpdate(_ title: String, sub: String? = nil, kw: [String] = [],
                                       group: String?) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .softwareUpdate, titleKey: title, subtitleKey: sub, keywords: kw,
                            pathKeys: ["软件更新"] + (group.map { [$0] } ?? []))
    }

    private static func labs(_ title: String, sub: String? = nil, kw: [String] = []) -> SettingsSearchEntry {
        SettingsSearchEntry(destination: .labs, titleKey: title, subtitleKey: sub, keywords: kw, pathKeys: ["实验室"])
    }

    private static func account(_ name: String, path: [String], sectionValue: String? = nil, _ title: String,
                                alt: [String] = [], sub: String? = nil, kw: [String] = []) -> SettingsSearchEntry {
        let key = sectionValue == nil ? nil
            : (name == "discord" ? discordSectionKey : name == "listenBrainz" ? listenBrainzSectionKey : lastfmSectionKey)
        return SettingsSearchEntry(destination: .account(name), sectionKey: key, sectionValue: sectionValue,
                                   titleKey: title, alternateTitleKeys: alt, subtitleKey: sub, keywords: kw, pathKeys: path)
    }

    // MARK: - 目录本体

    public static let entries: [SettingsSearchEntry] = [
        // ---- 歌词 › 来源 ----
        lyrics("fetch", "歌词来源", kw: ["歌词源", "网易云音乐", "QQ音乐", "酷狗音乐", "LRCLIB", "AMLL",
                                      "LyricFind", "酷我音乐", "咪咕音乐", "Deezer", "Apple Music", "汽水音乐",
                                      "测试", "顺序"]),
        lyrics("fetch", "匹配算法", kw: ["智能", "顺序优先", "打分"]),
        lyrics("fetch", "优先用歌曲文件自带的歌词", sub: "播放本机文件时，先用同名 .lrc 或文件里内嵌的歌词",
               kw: ["本地歌词", "lrc", "内嵌歌词", "本机文件", "同名"]),
        lyrics("fetch", "算法更新后重新选择", sub: "在后台重新评估，可能换用更合适的版本",
               kw: ["重打分", "自动升级"]),
        lyrics("fetch", "同曲条目共用歌词", sub: "同一录音在不同播放器和专辑版本下共用一份，手动修改一并同步",
               kw: ["同曲条目", "同一首歌", "歌词同步", "共享歌词", "歌曲实体"]),
        lyrics("fetch", "锁定手选歌词", sub: "手动选定的歌词不会被自动匹配替换", kw: ["手动选定", "锁定"]),
        lyrics("fetch", "预解析待播曲目", sub: "提前获取待播歌曲的歌词",
               kw: ["预解析", "提前解析", "待播", "专辑", "队列", "播放列表", "下一首"]),
        // ---- 歌词 › 语言 ----
        lyrics("translation", "译文语言", kw: ["翻译", "语言"]),
        lyrics("translation", "无译文时自动翻译", alt: ["系统兜底翻译"], sub: "按设定的顺序依次翻译",
               kw: ["机翻", "Google", "MyMemory", "翻译"]),
        lyrics("translation", "翻译来源", sub: "从上到下依次尝试",
               kw: ["Apple 翻译", "Google", "MyMemory", "Bergamot", "DeepL", "Microsoft Translator", "Azure", "微软翻译", niuTransKeyword,
                    "API Key", "密钥", "自己的翻译服务", "只用本机翻译", "顺序", "优先级", "离线", "本机", "隐私", "联网", "机翻", "翻译",
                    "大模型", "AI 翻译", "LLM", "OpenAI", "ChatGPT", "Gemini", "Claude", "Anthropic", "DeepSeek", "OpenRouter", "Groq",
                    "Qwen", "通义千问", "Kimi", "Moonshot", "月之暗面", "智谱", "Zhipu", "GLM", "Z.ai", "SiliconFlow", "硅基流动",
                    "Doubao", "豆包", "火山方舟", "BytePlus", "ModelArk", "Ollama", "LM Studio", "模型", "本机模型"]),
        lyrics("translation", "翻译语言包", sub: "本机翻译所需的系统语言包", kw: ["下载", "语言包", "Apple 翻译"]),
        lyrics("translation", "Bergamot 翻译模型", sub: "使用 Firefox 的翻译模型，需按语言下载",
               kw: ["下载", "模型", "离线", "Firefox", "Mozilla", "语言包"]),
        lyrics("translation", "繁简转换", kw: ["繁体", "简体", "OpenCC"]),
        lyrics("translation", "标注读音的语言", alt: ["标注的语言"],
               kw: ["日语", "韩语", "普通话", "粤语", "中文", "拼音", "粤拼", "读音", "罗马音", "罗马字", "注音", "发音",
                    "闽南语", "台语", "台語", "Hokkien", "Taiwanese", "台罗",
                    "汉字与韩文", "汉字", "韩文", "谚文", "Hangul", "CJK",
                    "俄语", "希腊语", "泰语", "印地语", "阿拉伯语", "其他文字"]),
        lyrics("translation", "日语读音", sub: "标注罗马字，或只给汉字标注平假名", kw: ["假名", "平假名", "振假名", "furigana", "罗马字", "罗马音", "汉字读音", "注音"]),
        lyrics("translation", "注音位置", sub: "读音标在文字上方或下方",
               kw: ["上方", "下方", "假名", "振假名", "furigana", "ruby", "拼音", "读音", "罗马音", "注音"]),
        // ---- 歌词 › 时间与断句 ----
        lyrics("display", "长句拆分", sub: "单行无法完整显示时，拆分为多段依次显示", kw: ["长句", "拆分", "断句", "换行", "折行", "滚动", "跑马灯", "宽度", "悬浮歌词", "灵动岛", "菜单栏", "触控栏"]),
        lyrics("display", "短句合并", sub: "相邻短句可容纳于一行时合并显示", kw: ["短句", "合并", "断句", "频繁", "闪", "宽度", "悬浮歌词", "灵动岛", "菜单栏", "触控栏"]),
        lyrics("display", "时间轴偏移", sub: "正值使歌词提前，负值使歌词延后",
               kw: ["全局", "歌词偏移", "提前", "延后", "校准", "同步", "延迟",
                    "歌词太快", "歌词太慢", "歌词快了", "歌词慢了", "歌词不同步", "歌词对不上",
                    "out of sync", "too early", "too late"]),
        lyrics("display", transcriptFollowTitleKey, sub: "Spotify 单集插入广告时，听声音校准文字稿",
               kw: ["跟随声音", "文字稿", "播客", "单集", "Spotify", "广告", "对时", "校准", "转录", "podcast", "transcript"]),
        lyrics("display", songAlignTitleKey, sub: "歌词与歌曲时长不符，或播放 MV、电台时，听声音校准歌词",
               kw: ["跟随声音", "听声音对齐", "自动对齐", "校准", "对时", "MV", "电台", "版本", "歌词不同步", "歌词对不上", "歌词不准", "align", "sync", "listen"]),
        // ---- 歌词 › 歌词库 ----
        lyrics("manage", "歌词库", kw: ["歌词管理", "统计", "缓存"]),
        lyrics("manage", "自动匹配缺失歌词", sub: "仅搜索无歌词或仅有纯文本歌词的歌曲", kw: ["重新扫描", "重搜", "补空", "没有歌词", "暂无", "缺失"]),
        lyrics("manage", "重新匹配整个歌词库", sub: "包括已有歌词的歌曲，手动修改、已校准和纯音乐除外", kw: ["重新扫描", "重搜", "全量", "扫库", "升级", "跟进算法"]),
        lyrics("manage", "扫描间隔", sub: "每首歌曲之间的间隔秒数；建议不少于 2 秒，以免被限流",
               kw: ["速度", "间隔", "限流", "风控", "并发", "快", "慢"]),
        lyrics("manage", "歌词文件夹", sub: "更改位置后，已有文件不会随之移动", kw: ["lyrics", "自定义位置", "目录", "lrc"]),
        lyrics("manage", "逐字歌词格式", kw: ["TTML", "QRC", "KRC", "YRC", "增强 LRC", "enhanced lrc", "逐字", "格式", "副本"]),
        lyrics("manage", "导入歌词文件夹", sub: "将文件夹中的歌词文件对应到歌词库中的歌曲，导入前可预览",
               kw: ["导入", "批量导入", "import", "lrc", "TTML", "QRC", "KRC", "本地歌词", "歌词文件"]),
        lyrics("manage", "文件夹导入方式", kw: ["导入", "批量导入", "替换", "锁定", "手动调整", "只补", "覆盖", "固定"]),
        lyrics("manage", "监视文件夹", sub: "自动导入新增或修改的歌词文件，已有歌词的不变",
               kw: ["导入", "自动导入", "监视", "监听", "同步", "watch"]),
        lyrics("manage", "导入库", sub: "查看和删除导入的歌词", kw: ["导入", "导入的歌词", "删除导入"]),

        // ---- 播放器 ----
        player("players", "音乐 App", alt: ["选择播放器"],
               kw: ["Apple Music", "QQ音乐", "网易云音乐", "酷狗音乐", "Spotify", "自动识别", "多选"]),
        player("players", "选择要识别的版本",
               kw: ["版本", "播放器版本", "Mac 版", "iPad 版", "概念版", "QQ音乐", "网易云音乐", "酷狗音乐", "Pine Player", "Audirvana"],
               group: ["音乐 App"]),
        player("players", "网页版", alt: ["网页播放器"], kw: ["YouTube Music", "Spotify", "浏览器", "Chrome", "Safari", "Edge", "Arc", "配对"]),
        player("players", "自动跳过 YouTube Music 广告", sub: "可跳过的广告出现时自动跳过", kw: ["广告", "跳过", "YouTube Music", "辅助功能"],
               group: ["网页版"]),
        player("players", "其他 App", alt: ["已信任的播放器"], kw: ["信任列表", "其它播放器"]),
        player("players", "添加 App…", alt: ["添加播放器…"], sub: "从「应用程序」中选择，无需等待其开始播放",
               kw: ["信任列表", "添加为播放器", "手动添加", "第三方播放器", "应用程序"]),
        player("players", "新播放器提醒", sub: "系统通知已关闭", kw: ["通知", "未知播放器"]),
        // 一条通用条目,不按播放器各登记一条:那张卡的行标题是播放器名(运行期从
        // `playersNeedingAutomation` 来),登记成字面量就等于在第三个地方再抄一份播放器清单。
        // 关键词把两家的名字都收进来,搜「Spotify 权限」同样命中。
        player("permissions", "自动化权限", kw: ["权限", "AppleScript", "自动化", "Apple Music", "Spotify"]),
        player("permissions", "完全磁盘访问权限", kw: ["权限", "磁盘", "隐私", "歌词缓存", "播放队列", "QQ音乐", "网易云音乐", "酷狗音乐"]),
        player("permissions", "辅助功能权限", kw: ["权限", "辅助功能", "隐私", "播放进度", "Amazon Music"]),
        player("permissions", "洛雪音乐开放 API", kw: ["洛雪", "LX Music", "开放 API", "Open API", "音量", "播放进度"]),
        player("permissions", "Pear Desktop 接口", kw: ["Pear", "YouTube Music", "API", "MV", "播客", "播放队列"]),
        player("permissions", "Aeri 接口", alt: ["ytm-rs 接口"], kw: ["Aeri", "ytm-rs", "YouTube Music", "Stream Deck", "随机", "循环", "喜欢", "音量", "播放进度"]),
        player("permissions", "歌词引擎", kw: ["lyrimuse-engine", "collector", "launchd", "服务", "运行状态", "后台采集服务", "后台服务", "采集"]),
        player("linkage", "播放器联动", kw: ["启动", "退出", "联动"]),
        player("linkage", "启动时打开播放器", kw: ["联动", "启动播放器", "打开 Lyrimuse 时启动"]),
        player("linkage", "跟随播放器启动", kw: ["联动", "自动启动"]),
        player("linkage", "跟随播放器退出", kw: ["联动", "自动退出"]),

        // ---- 歌词显示 › 悬浮歌词 ----
        surface(.overlay, "悬浮歌词", kw: ["开关", "桌面悬浮歌词", "悬浮窗", "总开关"], inDrawer: false),
        // 「OBS」那一组:编辑台工具栏「OBS」浮层和「全部设置」抽屉「OBS」组(19 章)。
        surface(.overlay, "OBS", kw: ["直播", "推流", "浏览器源", "录屏"]),
        surface(.overlay, "OBS 输出", sub: "作为浏览器源叠加到直播画面，宽高设为 OBS 画布尺寸",
                kw: ["OBS", "直播", "推流", "浏览器源", "录屏", "开关"], group: "OBS"),
        surface(.overlay, "浏览器源地址", kw: ["OBS", "链接", "预览", "直播", "localhost"], group: "OBS"),
        surface(.overlay, "歌名卡", sub: "左上角显示歌名、歌手和封面",
                kw: ["OBS", "歌名", "歌手", "封面", "正在播放", "直播", "换歌"], group: "OBS"),
        surface(.overlay, "允许局域网访问", sub: "同一网络中的设备可通过带密钥的链接访问",
                kw: ["局域网", "LAN", "OBS", "推流", "另一台电脑", "双机"], group: "OBS"),
        surface(.overlay, "访问链接", kw: ["OBS", ".local", "拷贝", "链接"], group: "OBS"),
        surface(.overlay, "备用链接（IP 地址）", kw: ["IP", "OBS"], group: "OBS"),
        surface(.overlay, "重置访问密钥", sub: "已分享的链接将失效", kw: ["密钥", "重新生成", "OBS"], group: "OBS"),
        surface(.overlay, "端口", sub: "更改后需同步修改 OBS 中的地址", kw: ["port", "3940", "占用", "OBS"], group: "OBS"),
        surface(.overlay, "主题", kw: ["配色主题", "配色", "预设", "默认", "墨字白边", "卡拉OK", "夜幕卡片", "毛玻璃", "磨砂玻璃", "纸白卡片", "霓虹", "彩虹"]),
        surface(.overlay, "我的主题", kw: ["自存", "保存主题", "改名", "覆盖"], group: "主题"),
        surface(.overlay, "字体", kw: ["字体族", "font"], group: "字体"),
        surface(.overlay, "粗细", kw: ["字重", "weight"], group: "字体"),
        surface(.overlay, "字号", kw: ["大小", "font size"], group: "字体"),
        surface(.overlay, "读音大小", kw: ["副行", "大小", "罗马音", "注音", "font size"], group: "字体"),
        surface(.overlay, "译文大小", kw: ["副行", "大小", "翻译", "font size"], group: "字体"),
        surface(.overlay, "下一句大小", kw: ["副行", "大小", "下一行", "预览", "font size"], group: "字体"),
        surface(.overlay, "卡拉OK效果", kw: ["逐字", "染色", "karaoke"], group: "颜色"),
        surface(.overlay, "文字颜色", alt: ["已唱颜色"], kw: ["字色", "颜色", "跟随封面", "彩虹", "渐变"], group: "颜色"),
        surface(.overlay, "文字描边", kw: ["描边", "outline"], group: "颜色"),
        surface(.overlay, "描边颜色", kw: ["描边"], group: "颜色"),
        surface(.overlay, "描边粗细", kw: ["描边", "粗细", "粗", "细", "outline", "width"], group: "颜色"),
        surface(.overlay, "文字不透明度", kw: ["透明度", "透明", "不透明度", "淡", "遮挡", "opacity", "transparency"], group: "颜色"),
        surface(.overlay, "未唱颜色", kw: ["卡拉OK", "未唱", "未唱颜色", "逐字", "karaoke", "跟随封面"], group: "颜色"),
        surface(.overlay, "译文颜色", kw: ["翻译", "副行", "文字颜色", "跟随正文"], group: "颜色"),
        surface(.overlay, "背景颜色", kw: ["背景", "透明"], group: "颜色"),
        surface(.overlay, "背景", kw: ["纯色", "透明", "液态玻璃", "毛玻璃背景", "模糊", "玻璃", "blur", "glass"], group: "颜色"),
        surface(.overlay, "玻璃样式", kw: ["玻璃模糊", "液态玻璃", "浓淡", "强度", "清透", "标准", "磨砂", "重置玻璃", "玻璃重置", "恢复默认玻璃", "blur", "glass", "frosted", "reset glass"], group: "颜色"),
        surface(.overlay, "实时刷新", kw: ["液态玻璃", "背景刷新", "动态模糊", "实时模糊", "live", "refresh"], group: "颜色"),
        surface(.overlay, "玻璃透明度", kw: ["液态玻璃", "背景透明度", "磨砂", "opacity", "transparency"], group: "颜色"),
        surface(.overlay, "模糊", kw: ["液态玻璃", "模糊程度", "标准", "blur"], group: "颜色"),
        surface(.overlay, "变暗", kw: ["液态玻璃", "明暗", "亮度", "标准", "dim"], group: "颜色"),
        surface(.overlay, "玻璃浓淡", kw: ["模糊", "玻璃", "毛玻璃", "浓淡", "blur", "强度", "薄", "厚", "材质"], group: "颜色"),
        surface(.overlay, "播放控制跟随主题", kw: ["工具栏", "控制条", "按钮", "配色", "歌词主题", "悬停", "toolbar", "controls", "theme"], group: "颜色"),
        surface(.overlay, "读音", kw: ["罗马音", "罗马字", "注音", "拼音", "粤拼", "发音", "显示读音"], group: "内容"),
        surface(.overlay, "译文", kw: ["翻译", "显示译文"], group: "内容"),
        surface(.overlay, "下一句", kw: ["双行显示", "双行歌词", "两行", "副行"], group: "内容"),
        surface(.overlay, "下一句排法", kw: ["交错", "跟随", "交替", "上下交替", "双行交替", "左右交替", "千千静听", "KTV", "桌面歌词"], group: "内容"),
        surface(.overlay, "对齐方式", kw: ["居中", "左对齐", "右对齐"], group: "排版"),
        surface(.overlay, "长句处理", kw: ["换行", "滚动", "跑马灯", "折行", "长句", "太长"], group: "排版"),
        surface(.overlay, "换句动画", kw: ["动画", "过渡", "换行动画", "上移", "LyricsX"], group: "排版"),
        surface(.overlay, "读音间距", kw: ["间距", "行距", "行间距", "距离", "罗马音", "注音", "紧凑"], group: "排版"),
        surface(.overlay, "译文间距", kw: ["间距", "行距", "行间距", "距离", "翻译", "紧凑"], group: "排版"),
        surface(.overlay, "下一句间距", kw: ["间距", "行距", "行间距", "距离", "下一行", "预览", "紧凑"], group: "排版"),
        surface(.overlay, "宽度", kw: ["窗口宽度", "pt"]),
        surface(.overlay, "锁定位置", kw: ["锁定", "拖动"], group: "行为"),
        surface(.overlay, "长按拖动", kw: ["拖动", "长按"], group: "行为"),
        surface(.overlay, "悬停时淡化", kw: ["鼠标", "指针", "淡出", "让开"], group: "行为"),
        surface(.overlay, "悬停时不透明度", kw: ["鼠标", "指针", "淡化", "淡出", "透明", "透明度", "让开", "opacity"], group: "行为"),
        surface(.overlay, "悬停时显示播放控制", kw: ["鼠标", "指针", "悬停", "控制", "控制条", "按钮", "菜单", "工具栏"], group: "行为"),
        surface(.overlay, "播放控制触发区域", kw: ["鼠标", "指针", "悬停", "控制条", "按钮", "工具栏", "仅按钮", "范围"], group: "行为"),
        surface(.overlay, "截屏时隐藏", kw: ["截图", "录屏", "会议", "共享屏幕", "防截屏"], group: "行为"),
        surface(.overlay, "暂停时隐藏", kw: ["自动隐藏", "暂停", "没在播放"], group: "行为"),
        surface(.overlay, "纯音乐/无歌词时隐藏", kw: ["自动隐藏", "纯音乐", "无歌词", "没有歌词", "伴奏", "instrumental"], group: "行为"),
        surface(.overlay, "广告时隐藏", kw: ["自动隐藏", "广告", "插播", "Spotify", "YouTube Music", "ad"], group: "行为"),
        surface(.overlay, "全屏时隐藏", kw: ["全屏", "隐藏", "自动隐藏", "遮挡", "看视频", "玩游戏", "fullscreen"], group: "行为"),
        surface(.overlay, "无歌词时显示歌名", kw: ["歌名", "歌手", "兜底", "没有歌词", "纯音乐", "暂无歌词"], group: "行为"),
        // 「位置」自成一组(工具栏第二行第三颗 / 抽屉「位置」组),标题就是组名,不带 group。
        surface(.overlay, "位置", kw: ["自由", "顶部居中", "底部居中", "Dock", "预设", "对齐"]),
        surface(.overlay, "显示在", kw: ["屏幕", "所在屏幕", "多屏", "外接屏", "显示器", "跟随", "跟随当前窗口", "固定"], group: "位置"),
        surface(.overlay, "恢复默认", sub: "仅恢复主题、字体、颜色和悬停时不透明度", kw: ["重置"]),

        // ---- 歌词显示 › 灵动岛 ----
        surface(.notch, "灵动岛歌词", kw: ["开关", "刘海", "总开关"], inDrawer: false),
        surface(.notch, "预设", kw: ["风格预设", "样式", "外观", "一键", "默认", "极简", "简约", "贴顶", "完整", "居中控制", "收藏", "无刘海", "主题"]),
        surface(.notch, "我的预设", kw: ["自存", "保存预设", "自定义", "改名", "覆盖"], group: "预设"),
        surface(.notch, "风格", kw: ["纯黑", "液态玻璃", "毛玻璃", "磨砂玻璃", "深色渐变", "跟随封面", "背景", "强调色"]),
        surface(.notch, "灵动岛高度", kw: ["总高度", "尺寸", "pt"], group: "风格"),
        surface(.notch, "封面内移", kw: ["封面", "边距", "位置"], group: "风格"),
        surface(.notch, "音浪内移", kw: ["音波", "边距", "位置"], group: "风格"),
        surface(.notch, "展开背景", kw: ["展开态", "背景", "纯黑", "毛玻璃", "深色渐变", "跟随封面", "渐变"], group: "风格"),
        surface(.notch, "玻璃样式", kw: ["玻璃模糊", "液态玻璃", "毛玻璃", "浓淡", "强度", "清透", "标准", "磨砂", "重置玻璃", "玻璃重置", "恢复默认玻璃", "blur", "glass", "frosted", "reset glass"], group: "风格"),
        surface(.notch, "实时刷新", kw: ["液态玻璃", "背景刷新", "动态模糊", "实时模糊", "live", "refresh"], group: "风格"),
        surface(.notch, "玻璃透明度", kw: ["液态玻璃", "背景透明度", "磨砂", "opacity", "transparency"], group: "风格"),
        surface(.notch, "模糊", kw: ["液态玻璃", "模糊程度", "标准", "blur"], group: "风格"),
        surface(.notch, "变暗", kw: ["液态玻璃", "明暗", "亮度", "标准", "dim"], group: "风格"),
        surface(.notch, "圆角", kw: ["弧度", "圆弧", "收起", "跟随刘海", "pt"], group: "风格"),
        surface(.notch, "展开圆角", kw: ["弧度", "圆弧", "展开态", "跟随刘海", "pt"], group: "风格"),
        surface(.notch, "进度线", kw: ["进度条", "播放进度", "底边", "细线"], group: "风格"),
        surface(.notch, "左耳", kw: ["模块", "歌名", "歌手", "专辑", "封面", "播放控制", "已播时长", "剩余时长", "收听次数", "播放器"]),
        surface(.notch, "右耳", kw: ["模块", "歌名", "歌手", "专辑", "封面", "播放控制", "已播时长", "剩余时长", "收听次数", "播放器"]),
        surface(.notch, "音浪", kw: ["频谱", "音条", "律动"], group: "左耳"),
        surface(.notch, notchFollowsAudioTitleKey,
                sub: "按播放器正在播放的声音跳动，需允许 Lyrimuse 录制系统音频；只读取音量，不保存声音",
                kw: ["音浪", "频谱", "真实音频", "节奏", "鼓点", "系统录音"], group: "左耳"),
        surface(.notch, "宽度", kw: ["稳态宽", "pt"]),
        surface(.notch, "展开宽度", kw: ["展开态", "pt"]),
        surface(.notch, "隐藏歌词", kw: ["显示歌词", "恢复歌词"], group: "歌词行"),
        surface(.notch, "歌词放在", kw: ["显示歌词", "收起时显示歌词", "下方", "两耳", "中间", "跨过刘海", "歌词行", "状态条", "顶行",
                                         "两耳之间", "耳朵", "左右耳", "轮流"],
                group: "歌词行"),
        surface(.notch, "耳朵里对齐", kw: ["对齐", "歌词对齐", "靠中间", "靠两侧", "贴刘海", "外侧", "左耳", "右耳"], group: "歌词行"),
        surface(.notch, "对齐方式", kw: ["居中", "左对齐", "右对齐"], group: "歌词行"),
        surface(.notch, "歌词颜色", kw: ["颜色", "彩虹", "渐变", "强调色", "自定义", "自定义颜色", "取色"], group: "歌词行"),
        surface(.notch, "副行", kw: ["下一句", "译文", "读音", "罗马音", "两行"], group: "歌词行"),
        surface(.notch, "无译文时", kw: ["没有译文", "没有翻译", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "歌词行"),
        surface(.notch, "无读音时", kw: ["没有读音", "罗马音", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "歌词行"),
        surface(.notch, "展开时预览下一句", kw: ["下一句", "预览"], group: "歌词行"),
        surface(.notch, "高度", kw: ["行高", "歌词行高度", "调高", "调矮", "遮挡", "pt"], group: "歌词行"),
        surface(.notch, "卡拉OK效果", kw: ["逐字", "染色", "karaoke"], group: "歌词行"),
        surface(.notch, "显示封面", kw: ["封面缩略图", "专辑图"], group: "歌词行"),
        surface(.notch, "封面位置", kw: ["左侧", "右侧", "封面"], group: "歌词行"),
        surface(.notch, "悬停时淡化", kw: ["透明", "淡出", "让开", "穿透", "点击穿透", "挡住", "遮挡", "鼠标", "指针", "不展开"],
                group: "歌词行"),
        surface(.notch, "字体", kw: ["字体族", "font"], group: "字体"),
        surface(.notch, "粗细", kw: ["字重", "weight"], group: "字体"),
        surface(.notch, "字号", kw: ["大小", "font size"], group: "字体"),
        surface(.notch, "合并到顶行", kw: ["布局", "封面", "歌名", "歌手", "快捷操作"], group: "展开时"),
        surface(.notch, "隐藏歌词按钮", kw: ["显示歌词", "快捷操作"], group: "展开时"),
        surface(.notch, "关闭灵动岛按钮", kw: ["灵动岛歌词", "快捷操作"], group: "展开时"),
        surface(.notch, "多行歌词", kw: ["多行", "歌词列表", "几行", "展开", "逐字"], group: "展开时"),
        surface(.notch, "行数", kw: ["多行歌词", "几行", "3 行", "5 行", "7 行"], group: "展开时"),
        surface(.notch, "显示播放控制", kw: ["播放", "暂停", "上一首", "下一首", "三键"], group: "展开时"),
        surface(.notch, "显示歌词偏移", kw: ["偏移", "校准", "时间轴"], group: "展开时"),
        surface(.notch, "快捷操作", kw: ["搜索歌词", "设置", "关闭", "图标键"], group: "展开时"),
        surface(.notch, "曲目信息", kw: ["封面", "歌名", "歌手", "专辑", "头部"], group: "展开时"),
        surface(.notch, "屏幕", kw: ["显示在", "自动", "全部屏幕", "所有屏幕", "指定屏幕", "显示器", "多屏", "跟随", "跟随当前窗口"],
                group: "行为"),
        surface(.notch, "暂停时收起", kw: ["暂停", "收起", "缩回", "暂停缩回"], group: "行为"),
        surface(.notch, "截屏时隐藏", kw: ["截图", "录屏", "会议", "共享屏幕", "防截屏"], group: "行为"),
        surface(.notch, "暂停时隐藏", kw: ["自动隐藏", "暂停", "没在播放"], group: "行为"),
        surface(.notch, "纯音乐/无歌词时收起歌词行", kw: ["自动隐藏", "收起", "纯音乐", "无歌词", "没有歌词", "伴奏", "instrumental"], group: "行为"),
        surface(.notch, "广告时收起", kw: ["自动隐藏", "收起", "缩回", "广告", "插播", "Spotify", "YouTube Music", "ad"], group: "行为"),
        surface(.notch, "全屏时隐藏", kw: ["全屏", "隐藏", "自动隐藏", "遮挡", "看视频", "收起歌词", "fullscreen"], group: "行为"),
        surface(.notch, "锁屏时显示", kw: ["锁屏", "锁定", "锁屏歌词", "锁屏显示", "lock screen"], group: "行为"),
        surface(.notch, "收听里程碑", kw: ["里程碑", "第 100 次", "累计", "报喜", "纪念", "Last.fm", "ListenBrainz"], group: "行为"),
        surface(.notch, "换歌时显示歌名", kw: ["换歌", "切歌", "歌名", "歌手", "刘海", "滑出", "掉下来", "换歌翻牌"], group: "行为"),
        surface(.notch, "按音量键时提示", kw: ["音量", "音量键", "音量提示", "重复", "两个音量", "系统提示", "HUD", "volume"], group: "行为"),
        surface(.notch, "触控板手势", kw: ["手势", "滑动", "切歌", "音量", "双指", "trackpad", "swipe"], group: "行为"),
        surface(.notch, "恢复默认", sub: "不含宽度和「灵动岛歌词」开关", kw: ["重置"]),

        // ---- 歌词显示 › 菜单栏 ----
        surface(.menuBar, "菜单栏歌词", kw: ["开关", "跑马灯", "总开关"], inDrawer: false),
        surface(.menuBar, "显示内容", kw: ["歌名", "歌手", "只显示歌名", "歌曲名"], group: "内容"),
        surface(.menuBar, "歌词位置", kw: ["菜单栏正中", "图标旁", "中间", "居中", "刘海"], group: "布局"),
        surface(.menuBar, "显示在", kw: ["屏幕", "全部屏幕", "所有屏幕", "自动", "指定屏幕", "显示器", "外接屏", "多屏"], group: "布局"),
        surface(.menuBar, "宽度模式", kw: ["固定", "自适应", "宽度"], group: "布局"),
        surface(.menuBar, "对齐方式", kw: ["居中", "左对齐", "右对齐"], group: "布局"),
        surface(.menuBar, "副行", kw: ["下一句", "译文", "读音", "罗马音", "双排", "两行"], group: "内容"),
        surface(.menuBar, "无译文时", kw: ["没有译文", "没有翻译", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "内容"),
        surface(.menuBar, "无读音时", kw: ["没有读音", "罗马音", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "内容"),
        surface(.menuBar, "歌词旁的图标", kw: ["进度图标", "图标"], group: "内容"),
        surface(.menuBar, "卡拉OK效果", kw: ["逐字", "染色", "karaoke"], group: "颜色"),
        surface(.menuBar, "彩虹", kw: ["彩虹", "渐变", "流动", "颜色", "rainbow"], group: "颜色"),
        surface(.menuBar, "文字颜色", alt: ["未唱颜色"], kw: ["字色", "颜色", "跟随系统"], group: "颜色"),
        surface(.menuBar, "已唱颜色", kw: ["染色", "高亮色"], group: "颜色"),
        surface(.menuBar, "字体", kw: ["字体族", "font"], group: "字体"),
        surface(.menuBar, "粗细", kw: ["字重", "weight"], group: "字体"),
        surface(.menuBar, "字号", kw: ["大小", "font size"], group: "字体"),
        // 行名按宽度模式叫「宽度」或「最大宽度」(`MenuBarWidthRow.title`)。
        surface(.menuBar, "最大宽度", alt: ["宽度"], kw: ["宽度", "pt"], group: "宽度"),
        surface(.menuBar, "悬停时显示播放控制", kw: ["悬停", "播放控制", "鼠标"], group: "行为"),
        surface(.menuBar, "无歌词时显示歌名", kw: ["歌名", "兜底", "没有歌词"], group: "行为"),
        surface(.menuBar, "暂停时保留歌词", kw: ["暂停", "保留", "收起", "图标"], group: "行为"),
        surface(.menuBar, "面板", kw: ["面板格子", "格子", "左键面板", "控制中心", "排列", "换位", "尺寸", "按钮", "正在播放卡"]),
        surface(.menuBar, "底栏", kw: ["面板底栏", "设置", "版本号", "Last.fm", "ListenBrainz", "Discord", "退出"], group: "面板"),
        surface(.menuBar, "恢复默认", sub: "不含宽度和「菜单栏歌词」开关", kw: ["重置"]),


        // ---- 歌词显示 › 实时活动 ----
        liveActivity("实时活动", sub: "歌词显示在系统灵动岛中，未配备灵动岛的 Mac 显示在菜单栏中",
                     kw: ["灵动岛", "菜单栏", "Live Activity", "Live Activities", "Dynamic Island", "系统", "开关"]),
        liveActivity("样式", kw: ["卡片", "默认", "歌词列表", "大字歌词", "多行歌词", "外观"]),
        liveActivity("卡片内容", kw: ["卡片", "恢复默认", "重置", "自定义"]),
        liveActivity("行数", kw: ["歌词列表", "多行歌词", "几行"], group: "卡片内容"),
        liveActivity("副行", kw: ["下一句", "译文", "读音", "罗马音", "两行", "双行"], group: "卡片内容"),
        liveActivity("封面", kw: ["专辑图"], group: "卡片内容"),
        liveActivity("歌名和歌手", kw: ["歌名", "歌手"], group: "卡片内容"),
        liveActivity("歌词", kw: ["歌词"], group: "卡片内容"),
        liveActivity("封面配色", kw: ["颜色", "背景", "跟随封面", "渐变"], group: "卡片内容"),
        liveActivity("进度条", kw: ["播放进度"], group: "卡片内容"),
        liveActivity("时间", kw: ["播放时间", "时长"], group: "卡片内容"),
        liveActivity("菜单栏胶囊", kw: ["胶囊", "预设", "原生", "封面和歌词", "音浪和歌词", "歌词和副行", "加宽", "恢复默认", "重置"]),
        liveActivity("左侧", kw: ["胶囊", "封面", "音浪", "歌词", "歌名和歌手", "剩余时间", "已放时间"], group: "菜单栏胶囊"),
        liveActivity("右侧", kw: ["胶囊", "封面", "音浪", "歌词", "歌名和歌手", "剩余时间", "已放时间"], group: "菜单栏胶囊"),
        liveActivity("宽度", kw: ["胶囊", "变窄", "变宽", "长度"], group: "菜单栏胶囊"),

        // ---- 歌词显示 › 触控栏 ----
        touchBar(touchBarToggleTitleKey, kw: ["Touch Bar", "触控栏", "功能栏", "Control Strip", "开关"]),
        touchBar("副行", kw: ["下一句", "译文", "读音", "罗马音", "两行", "双行"], group: "内容"),
        touchBar("无译文时", kw: ["没有译文", "没有翻译", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "内容"),
        touchBar("无读音时", kw: ["没有读音", "罗马音", "副行", "下一句", "只显示歌词", "单行", "一行"], group: "内容"),
        touchBar("字号", kw: ["大小", "font size"], group: "内容"),
        touchBar("对齐方式", kw: ["左对齐", "居中", "右对齐", "自动", "靠左", "靠右", "对唱"], group: "布局"),
        touchBar("卡拉OK效果", kw: ["逐字", "染色", "karaoke"], group: "颜色"),
        touchBar("文字颜色", sub: "白色、跟随封面、自定义颜色或彩虹", kw: ["歌词颜色", "颜色", "主色", "封面颜色", "跟随封面", "自定义", "白色", "彩虹", "渐变"], group: "颜色"),
        touchBar("暗部亮度", sub: "未唱部分与副行的亮度", kw: ["亮度", "透明度", "未唱", "副行", "太暗", "brightness"], group: "颜色"),
        touchBar("系统功能栏", sub: "触控栏右侧的亮度、音量等系统按键，可在「系统设置 › 键盘 › 触控栏设置…」中增减或调整顺序",
                 kw: ["功能栏", "Control Strip", "触控栏设置", "自定义功能栏", "系统设置", "亮度", "音量", "Siri"],
                 group: "布局"),
        touchBar("显示封面", kw: ["封面缩略图", "专辑图", "位置", "左边", "右边"], group: "布局"),
        touchBar("封面位置", kw: ["位置", "左边", "右边", "封面"], group: "布局"),
        touchBar("显示播放控制", sub: "上一首、播放/暂停、下一首和设置按钮",
                 kw: ["播放", "暂停", "上一首", "下一首", "三键", "设置", "位置", "左边", "右边"], group: "布局"),
        touchBar("播放控制位置", kw: ["位置", "左边", "右边", "三键", "播放控制"], group: "布局"),
        touchBar("显示「更多」按钮", sub: "点按后切换到播放进度、歌词校准、喜欢、随机/循环和音量；当前播放器不支持的项不显示",
                 kw: ["更多", "⋯", "进度", "跳转", "校准", "偏移", "喜欢", "随机", "循环", "音量"], group: "布局"),
        touchBar("展开时隐藏功能栏", sub: "歌词占满整条触控栏；需要调节亮度、音量等时，请先收起歌词",
                 kw: ["功能栏", "Control Strip", "全宽", "占满", "亮度", "音量"], group: "布局"),
        touchBar("隐藏收起键", sub: "歌词左端不显示收起键，可在「更多」页左端或用快捷键收起",
                 kw: ["收起键", "✕", "关闭按钮", "叉", "左端", "收起", "快捷键"], group: "布局"),
        touchBar("开始播放时自动展开", kw: ["自动", "展开", "播放", "弹出", "行为"], group: "行为"),
        touchBar("暂停时自动收起", kw: ["自动", "收起", "暂停", "隐藏", "行为"], group: "行为"),
        touchBar("暂停多久后收起", kw: ["等待", "延时", "延迟", "时长", "秒", "分钟", "太快", "暂停", "收起"], group: "行为"),
        touchBar("纯音乐/无歌词时收起", kw: ["自动", "收起", "纯音乐", "无歌词", "没有歌词", "隐藏", "行为"], group: "行为"),
        touchBar("输入时收起", kw: ["自动", "收起", "打字", "输入", "输入法", "候选", "输入建议", "选字", "行为"], group: "行为"),
        touchBar("在指定 App 中收起", kw: ["自动", "收起", "应用", "程序", "名单", "排除", "视频", "IINA", "前台", "隐藏", "行为"], group: "行为"),
        touchBar("恢复默认", sub: "不含「触控栏歌词」开关", kw: ["重置"]),

        // ---- 歌词显示 › 歌词窗口 ----
        // 预览下面那张卡「歌词窗口 [打开]」。搜「打开歌词窗口」另有快捷键那一条,各跳各的。
        lyricsWindow("歌词窗口", kw: ["打开", "打开歌词窗口", "窗口"]),
        // 「全部设置」抽屉「内容」组里的一行,两种尺寸都有;停播页、播放记录、菜单栏「今日收听」读哪个账号。
        lyricsWindow("统计来源", kw: ["Last.fm", "ListenBrainz", "数据来源", "停播页", "播放记录", "今日收听", "收听次数", "你的常听", "自动", "喜欢"], group: "内容"),
        // 「网页歌词」那一组:编辑台工具栏「网页歌词」浮层和「全部设置」抽屉「网页歌词」组(19 章),两种尺寸都有。
        // 开关那一行跟组同名,不再挂组名,路径停在「歌词窗口」。
        lyricsWindow("网页歌词", sub: "在浏览器中显示歌词窗口",
                     kw: ["网页", "浏览器", "副屏", "手机", "平板", "iPad", "web", "局域网", "二维码", "开关"]),
        lyricsWindow("本机地址", kw: ["网页", "浏览器", "打开", "localhost"], group: "网页歌词"),
        lyricsWindow("允许局域网访问", sub: "同一网络中的设备可通过带密钥的链接访问",
                     kw: ["局域网", "Wi-Fi", "LAN", "二维码", "手机", "平板", "其他设备"], group: "网页歌词"),
        lyricsWindow("允许远程控制", sub: "可在其他设备上控制播放、跳转歌词",
                     kw: ["控制", "遥控", "播放", "暂停", "切歌", "按钮", "手机"], group: "网页歌词"),
        lyricsWindow("访问链接", kw: ["二维码", "网页", ".local", "拷贝", "链接"], group: "网页歌词"),
        lyricsWindow("备用链接（IP 地址）", kw: ["IP", "安卓", "Android", "打不开"], group: "网页歌词"),
        lyricsWindow("重置访问密钥", sub: "已分享的链接将失效", kw: ["密钥", "重新生成", "失效", "安全", "链接"], group: "网页歌词"),
        lyricsWindow("端口", sub: "更改后需重新扫码连接", kw: ["port", "3939", "占用", "网页"], group: "网页歌词"),
        lyricsWindow("背景", sub: "歌词窗口的背景：跟随封面、纯色、渐变或毛玻璃",
                     kw: ["背景", "跟随封面", "纯色", "渐变", "颜色", "不透明度", "透明"],
                     group: "背景"),
        lyricsWindow("方向", kw: ["渐变", "背景", "从上到下", "从左到右", "横向", "竖向"], group: "背景"),
        lyricsWindow("Spotify Canvas", sub: "用这首歌在 Spotify 上的循环短片当背景；仅限在 Spotify 中放过的歌曲",
                     kw: ["Canvas", "Spotify", "短片", "视频", "动态背景", "背景", "完整"], group: "背景"),
        lyricsWindow("玻璃浓淡", sub: "毛玻璃的材质浓淡（五档）",
                     kw: ["毛玻璃", "玻璃", "模糊", "透明", "材质", "背景", "浓淡"], group: "背景"),
        lyricsWindow("字号", sub: "迷你尺寸的歌词字号上限",
                     kw: ["字体大小", "大小", "迷你"], group: "字体"),
        // 跟悬浮歌词那条「长句处理」同名、不同段,各自跳到自己那一段。
        lyricsWindow("长句处理", sub: "迷你尺寸中一行显示不下时换行或滚动",
                     kw: ["换行", "滚动", "跑马灯", "折行", "长句", "太长", "迷你"], group: "布局"),
        lyricsWindow("歌词布局", sub: "迷你尺寸仅显示当前句、显示当前句与下一句，或与完整尺寸相同整页滚动",
                     kw: ["单行", "双行", "多行", "一行", "两行", "当前句", "下一句", "列表", "行数", "简洁", "迷你", "布局"],
                     group: "布局"),
        // 迷你窗右上角那颗开关的兜底入口。
        lyricsWindow("悬停时显示播放控制", kw: ["播放控制", "控制条", "播控", "悬停", "鼠标", "迷你"], group: "行为"),
        // 跟悬浮歌词、灵动岛那两条「悬停时淡化」同名、不同段,各自跳到自己那一段。
        lyricsWindow("悬停时淡化", kw: ["透明", "半透明", "淡出", "让开", "悬停", "鼠标", "指针", "迷你"], group: "行为"),
        lyricsWindow("淡化时点按穿透", sub: "淡化时点按将穿透到下层窗口；按住 ⌥ 可恢复不透明并进行操作",
                     kw: ["穿透", "点击穿透", "透明", "点不到", "下面的窗口", "option", "迷你"], group: "行为"),
        // 跟悬浮歌词、灵动岛那两条同名、不同段,各自跳到自己那一段。
        lyricsWindow("截屏时隐藏", kw: ["截图", "录屏", "会议", "共享屏幕", "防截屏", "迷你"], group: "行为"),
        lyricsWindow("暂停时隐藏", kw: ["自动隐藏", "暂停", "没在播放", "迷你"], group: "行为"),
        lyricsWindow("纯音乐/无歌词时隐藏", kw: ["自动隐藏", "纯音乐", "无歌词", "没有歌词", "伴奏", "instrumental", "迷你"],
                     group: "行为"),
        lyricsWindow("广告时隐藏", kw: ["自动隐藏", "广告", "插播", "Spotify", "YouTube Music", "ad", "迷你"], group: "行为"),
        lyricsWindow("全屏时隐藏", kw: ["全屏", "隐藏", "自动隐藏", "遮挡", "看视频", "fullscreen", "迷你"], group: "行为"),
        lyricsWindow("卡拉OK效果", kw: ["逐字", "染色", "karaoke", "迷你", "完整"], group: "颜色"),
        // 开着卡拉OK效果时这一行叫「未唱颜色」。
        lyricsWindow("文字颜色", alt: ["未唱颜色"], sub: "歌词窗口的文字颜色；「自动」根据背景亮度在浅色与深色之间切换",
                     kw: ["颜色", "字体颜色", "文字", "浅色", "深色", "自定义", "自动"], group: "颜色"),
        lyricsWindow("指定颜色", kw: ["文字颜色", "自定义", "颜色"], group: "颜色"),
        // 跟悬浮歌词那条「字体」同名、不同段:搜「字体」会同时列出两处,各自跳到自己那一段。
        lyricsWindow("字体", sub: "歌词窗口的歌词字体（正文、译文、读音）",
                     kw: ["字体", "字型", "font", "歌词窗口"], group: "字体"),
        lyricsWindow("粗细", kw: ["字重", "weight", "迷你", "完整"], group: "字体"),
        // 下面九条是完整尺寸歌词列表的排版与景深(`LyricsWindowListTuning`),网页歌词同样生效。
        lyricsWindow("字号缩放", sub: "在随窗口大小自动调整的字号上放大或缩小，网页歌词同样生效",
                     kw: ["字号", "字体大小", "大小", "放大", "缩小", "倍率", "font size", "完整"], group: "字体"),
        // 跟悬浮歌词那几条同名、不同段,各自跳到自己那一段。
        lyricsWindow("读音大小", kw: ["罗马音", "注音", "副行", "完整"], group: "字体"),
        lyricsWindow("译文大小", kw: ["翻译", "副行", "完整"], group: "字体"),
        // 读音行、译文行各自的字体、粗细、颜色(`LyricsWindowSubLineStyle`),每项都能跟随正文,网页歌词同样生效。
        lyricsWindow("读音字体", kw: ["罗马音", "注音", "副行", "字型", "font", "完整"], group: "字体"),
        lyricsWindow("译文字体", kw: ["翻译", "副行", "字型", "font", "完整"], group: "字体"),
        lyricsWindow("读音粗细", kw: ["罗马音", "注音", "副行", "字重", "weight", "完整"], group: "字体"),
        lyricsWindow("译文粗细", kw: ["翻译", "副行", "字重", "weight", "完整"], group: "字体"),
        lyricsWindow("行间距", kw: ["行距", "间距", "松", "紧", "line spacing", "完整"], group: "布局"),
        lyricsWindow("读音间距", kw: ["罗马音", "注音", "间距", "完整"], group: "布局"),
        lyricsWindow("译文间距", kw: ["翻译", "间距", "完整"], group: "布局"),
        lyricsWindow("未唱变暗", sub: "还没唱到的行比当前行暗多少",
                     kw: ["景深", "不透明度", "透明度", "暗", "亮度", "非当前行", "完整"], group: "景深"),
        lyricsWindow("已唱变暗", sub: "唱过的行比当前行暗多少",
                     kw: ["景深", "不透明度", "透明度", "暗", "亮度", "非当前行", "完整"], group: "景深"),
        lyricsWindow("模糊", sub: "非当前行的模糊程度，设为 0% 不模糊",
                     kw: ["景深", "高斯模糊", "虚化", "清晰", "blur", "非当前行", "完整"], group: "景深"),
        lyricsWindow("已唱颜色", kw: ["卡拉OK", "填色", "逐字", "跟随封面", "颜色", "迷你", "完整"], group: "颜色"),
        lyricsWindow("HDR 高亮", kw: ["HDR", "EDR", "高亮", "提亮", "亮度", "已唱", "完整"], group: "颜色"),
        lyricsWindow("读音颜色", kw: ["罗马音", "注音", "副行", "文字颜色", "完整"], group: "颜色"),
        lyricsWindow("译文颜色", kw: ["翻译", "副行", "文字颜色", "完整"], group: "颜色"),
        // 跟灵动岛、菜单栏、触控栏那几条同名、不同段,各自跳到自己那一段。
        lyricsWindow("对齐方式", sub: "完整尺寸歌词的对齐；「自动」按对唱声部对齐",
                     kw: ["对齐", "左对齐", "居中", "右对齐", "靠左", "靠右", "对唱", "alignment"], group: "布局"),
        lyricsWindow("控件大小", sub: "放大播放控制和其他按钮，网页歌词同样生效",
                     kw: ["按钮", "放大", "缩放", "播放控制", "触屏", "投屏", "手机", "完整", "control size"], group: "布局"),
        lyricsWindow("歌名大小", sub: "放大歌名和歌手，网页歌词同样生效",
                     kw: ["歌名", "歌手", "专辑", "标题", "曲目信息", "放大", "缩放", "完整", "title size"], group: "布局"),
        lyricsWindow("读音", kw: ["罗马音", "罗马字", "注音", "拼音", "粤拼", "发音", "显示读音"], group: "内容"),
        lyricsWindow("译文", kw: ["翻译", "显示译文"], group: "内容"),
        lyricsWindow("进度条", sub: "关闭后，仅在悬停显示播放控制时出现",
                     kw: ["进度", "底部", "播放进度", "隐藏进度条", "迷你", "progress"], group: "内容"),
        lyricsWindow("歌名", sub: "迷你尺寸顶部显示歌名、歌手和专辑",
                     kw: ["顶部信息", "标题", "迷你"], group: "顶部信息"),
        lyricsWindow("歌手", kw: ["顶部信息", "艺人", "迷你"], group: "顶部信息"),
        lyricsWindow("专辑", kw: ["顶部信息", "迷你"], group: "顶部信息"),
        lyricsWindow("封面", sub: "迷你尺寸顶部信息左侧的封面缩略图",
                     kw: ["顶部信息", "迷你", "专辑封面", "小图"], group: "顶部信息"),
        lyricsWindow("时间", sub: "迷你尺寸顶部显示已播放时间与歌曲时长",
                     kw: ["顶部信息", "迷你", "时长", "进度", "剩余", "已播"], group: "顶部信息"),
        lyricsWindow("宽度", sub: "迷你尺寸顶部信息占窗口宽度的百分比",
                     kw: ["顶部信息", "宽度", "百分比", "省略号", "截断", "太窄", "迷你"], group: "顶部信息"),
        lyricsWindow("高度", sub: "迷你尺寸顶部信息占窗口高度的百分比，字号与封面随之缩放",
                     kw: ["顶部信息", "高度", "百分比", "大小", "放大", "缩小", "封面", "迷你"], group: "顶部信息"),
        // 作用范围那句跟着预览停在哪个尺寸变,目录里不放副标题。
        lyricsWindow("恢复默认", kw: ["重置", "默认", "还原", "迷你", "完整"]),
        // 渐变档才出现的第二个颜色。「顶部颜色」跟「颜色」是同一行标题的两种形态(三元),
        // 扫描器只认得出这一条,登记它就够 —— 搜「颜色」由上面那条的 kw 兜住。
        lyricsWindow("底部颜色", kw: ["渐变", "颜色", "背景"], group: "背景"),
        lyricsWindow("动态封面", sub: "仅部分专辑提供；低电量或「减弱动态效果」时自动暂停",
                     kw: ["封面", "动画", "motion", "artwork", "会动", "视频"], group: "封面"),
        lyricsWindow("来源", kw: ["动态封面", "Apple Music", "其他平台", "QQ 音乐", "网易云", "酷狗", "多选"], group: "封面"),
        lyricsWindow("动态封面缓存", sub: "已下载的动态封面占用的磁盘空间；清除后再次显示时会重新下载",
                     kw: ["缓存", "磁盘", "空间", "占用", "清除", "清理", "存储", "动态封面"], group: "封面"),

        // ---- 快捷键 ----(按 LyrimuseAction.shortcutLayout 生成,见 shortcutEntries)
    ] + shortcutEntries + [

        // ---- 通用 ----
        general("菜单栏图标", kw: ["图标", "状态栏", "12 款", "图标样式", "风格"], group: "菜单栏图标"),
        general("App 图标", kw: ["图标", "彩色", "程序坞图标", "Dock 图标", "软件图标"], group: "菜单栏图标"),
        general("专辑封面", kw: ["封面", "图标", "用封面当图标", "图标换成专辑封面"], group: "菜单栏图标"),
        general("图标大小", kw: ["图标", "大小", "尺寸", "放大", "缩小"], group: "菜单栏图标"),
        general("图标动画", kw: ["动画", "图标", "律动"], group: "菜单栏图标"),
        general("在 Dock 中显示", kw: ["Dock", "程序坞", "图标"], group: "Dock"),
        general(dockProgressTitleKey, kw: ["Dock", "程序坞", "图标", "进度条", "播放进度"], group: "Dock"),
        general("外观", sub: "设置、歌词窗口、歌词管理与菜单栏面板的配色",
                kw: ["深色", "浅色", "自动", "深色模式", "浅色模式", "暗色", "夜间", "主题", "dark", "light"], group: "外观与语言"),
        general("语言", kw: ["简体中文", "繁體中文", "English", "跟随系统", "界面语言"], group: "外观与语言"),
        general("开机启动", kw: ["登录项", "登录时打开", "自动启动", "启动"], group: "启动与通知"),
        general("静默启动", kw: ["静默", "后台启动", "不打开窗口", "最小化", "启动", "菜单栏", "silent"], group: "启动与通知"),
        general("换歌时显示通知", kw: ["通知", "切歌", "换歌", "正在播放", "横幅", "系统通知"], group: "启动与通知"),
        general("代理", kw: ["代理", "网络", "Clash", "VPN", "系统代理", "代理服务器", "端口", "proxy", "socks"], group: "网络"),
        general("iCloud 备份", alt: ["备份文件夹"], kw: ["备份", "迁移", "搬家", "同步", "文件夹"], group: "备份与迁移"),
        general("设置文件", sub: "含明文凭证；导出为设置与歌词库两个文件，导入将覆盖全部设置", kw: ["导出", "导入", "备份", "JSON"], group: "备份与迁移"),
        general("清除全部设置", sub: "仅清除本机设置，备份与导出的文件不受影响；无法撤销", kw: ["重置", "恢复出厂", "删除", "清除所有设置"],
                group: "备份与迁移"),

        // ---- 关于 ----
        // 「软件更新」页。「软件更新」同时也是「关于 › 更新与帮助」卡里那一行入口的标题,目的地都是这一页。
        labs("自动写入歌曲文件", sub: "播放本地歌曲时，把确定的歌词写进文件",
             kw: ["写回", "内嵌歌词", "USLT", "标签", "歌词写入文件"]),
        labs("覆盖其他软件写入的歌词", sub: "替换前先备份原有歌词",
             kw: ["写回", "覆盖", "替换", "内嵌歌词", "备份", "歌词写入文件"]),
        // 实验室页上是一行入口,搜到了直接落在它进去的那一页。
        SettingsSearchEntry(destination: .lyricPlugins, titleKey: "自定义歌词来源", subtitleKey: "通过自行添加的脚本获取歌词",
                            keywords: ["插件", "脚本", "歌词源", "自定义来源", "添加来源", "plugin", "JavaScript"], pathKeys: ["实验室"]),
        SettingsSearchEntry(destination: .lyricPlugins, titleKey: "自动检查更新", subtitleKey: "每天检查一次，发现新版本后由你决定是否更新",
                            keywords: ["插件", "脚本", "自定义来源", "更新", "新版本", "plugin", "update"], pathKeys: ["实验室", "自定义歌词来源"]),
        softwareUpdate("软件更新", kw: ["更新", "Sparkle", "版本", "检查更新", "升级"], group: nil),
        softwareUpdate("自动检查", sub: "每天检查一次新版本", kw: ["更新", "自动"], group: "更新设置"),
        softwareUpdate("自动下载并安装", sub: "在后台下载，空闲时自动安装", kw: ["更新", "自动"], group: "更新设置"),
        softwareUpdate("测试版更新", sub: "预发布版本，可能不稳定", kw: ["beta", "测试版", "预发布"], group: "更新设置"),
        softwareUpdate("更新源", kw: ["镜像", "国内", "下载慢", "Cloudflare", "GitHub", "mirror", "China", "update source"], group: "更新设置"),
        about("反馈问题", sub: "在 GitHub 新建 issue，自动附带版本、系统与播放器信息", kw: ["issue", "bug", "反馈", "建议", "github", "邮件", "邮箱", "email"], group: "更新与帮助"),
        about("使用求助", sub: "在 GitHub 讨论区的问答分类中提问", kw: ["discussion", "求助", "提问", "问答", "help"], group: "更新与帮助"),
        about("功能清单", sub: "全部功能、所在位置及默认状态", kw: ["全部功能", "功能列表", "功能介绍", "默认", "设置项", "features"], group: "更新与帮助"),
        about("官网", kw: ["官网", "网站", "主页", "官方网站", "website", "homepage"], group: nil),
        about("Discord 社区", sub: "与其他用户交流，也可在此提问或提出建议", kw: ["discord", "社区", "社群", "交流", "聊天", "community"], group: nil),
        about("Telegram 群组", sub: "与其他用户交流，也可在此提问或提出建议", kw: ["telegram", "电报", "群组", "社群", "交流", "聊天", "community"], group: nil),
        about("QQ 群", sub: "与其他用户交流，也可在此提问或提出建议", kw: ["qq", "QQ群", "群聊", "社群", "交流", "聊天", "community"], group: nil),
        about("版权说明", kw: ["版权", "歌词版权"], group: nil),
        about("第三方许可", sub: "开源组件与词典", kw: ["许可证", "开源", "license"], group: nil),
        about("开源许可证", sub: "GPL-3.0", kw: ["GPL", "许可证", "license"], group: nil),
        about("导出诊断", sub: "打包日志、崩溃记录与运行状态，已移除账号凭证；含曲目名与本机路径，公开前请检查", kw: ["诊断", "日志", "排查", "反馈"], group: "诊断与数据"),
        about("运行日志", sub: "歌词引擎的原始日志，供自行排查", kw: ["日志", "log", "排查", "访达"], group: "诊断与数据"),
        about("数据文件夹", sub: "纯文本格式，不含账号凭证、外观与快捷键；完整迁移请使用「备份与迁移」",
              kw: ["config", "data", "配置", "数据", "文件夹", "路径", "Application Support"], group: "诊断与数据"),
        about("发送匿名使用数据", sub: "用于改进 Lyrimuse：版本、系统、用了哪些功能、性能和崩溃报告，不含歌名和账号",
              kw: ["遥测", "telemetry", "analytics", "统计", "隐私", "privacy", "匿名"], group: "诊断与数据"),
        about("缓存", sub: "可重新获取的封面与查询结果", kw: ["cache", "清理", "空间", "磁盘", "Caches"], group: "诊断与数据"),

        // ---- 账号 ----
        account("listenBrainz", path: ["ListenBrainz"], "账号信息", kw: ["ListenBrainz", "token", "令牌", "用户名", "连接"]),
        account("listenBrainz", path: ["ListenBrainz"], "提交收听到 ListenBrainz", kw: ["ListenBrainz", "scrobble", "提交", "暂停", "关闭"]),
        // 「补交」作别名标题:各语言的叫法(英文 Backfill)都搜得到,两个账号这一条写法相同。
        account("listenBrainz", path: ["ListenBrainz"], "待补交的收听", alt: ["补交"],
                kw: ["ListenBrainz", "补交", "补提交", "回填", "本机", "历史", "收听日志", "补交本机记录", "删除",
                     "pending", "unsent", "offline"]),
        account("listenBrainz", path: ["ListenBrainz", "统计"], sectionValue: "stats", "最近收听",
                kw: ["ListenBrainz", "统计", "今天", "近 7 天", "累计", "最近记录", "正在播放", "第 N 次", "喜欢", "删除", "翻页", "收起"]),
        account("listenBrainz", path: ["ListenBrainz", "统计"], sectionValue: "stats", "收听历史",
                sub: "同步进度显示在页头，统计卡右键可重新读取",
                kw: ["ListenBrainz", "第 N 次", "收听次数", "同步", "导出", "重新同步", "重新读取", "右键"]),
        account("listenBrainz", path: ["ListenBrainz", "榜单"], sectionValue: "chart", "收听最多",
                kw: ["ListenBrainz", "榜单", "排行", "Top", "歌曲", "专辑", "歌手", "排名变化"]),
        account("listenBrainz", path: ["ListenBrainz", "足迹"], sectionValue: "footprint", "收听足迹",
                kw: ["ListenBrainz", "足迹", "热力图", "收听热力图", "里程碑", "连续"]),
        account("listenBrainz", path: ["ListenBrainz", "足迹"], sectionValue: "footprint", "收听时段",
                kw: ["ListenBrainz", "足迹", "时段", "几点", "一天中"]),
        account("listenBrainz", path: ["ListenBrainz", "足迹"], sectionValue: "footprint", "歌手地区分布",
                kw: ["ListenBrainz", "足迹", "地区", "国家", "歌手"]),
        account("listenBrainz", path: ["ListenBrainz", "足迹"], sectionValue: "footprint", "那年今日",
                kw: ["ListenBrainz", "足迹", "去年今天", "回顾"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "提交规则", kw: ["ListenBrainz", "scrobble", "提交", "记录", "规则"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "匹配模式",
                kw: ["ListenBrainz", "MusicBrainz", "MBID", "写法", "匹配", "专辑", "Single", "EP", "合唱", "歌手", "歌名", "繁简"]),
        // 「匹配模式」选了「自定义」才出现的两行,同 Last.fm 页。
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "歌名",
                kw: ["ListenBrainz", "歌名", "曲名", "繁简", "改写", "匹配", "编目", "自定义"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "歌手",
                kw: ["ListenBrainz", "歌手", "合唱", "第一位", "改写", "匹配", "编目", "自定义"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "提交时机",
                kw: ["ListenBrainz", "scrobble", "50%", "曲终"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "提交短于 30 秒的曲目",
                kw: ["ListenBrainz", "scrobble", "短曲"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "提交收听的播放器",
                kw: ["ListenBrainz", "scrobble", "播放器", "排除", "不提交", "浏览器", "Spotify", "重复"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "从 Last.fm 同步",
                kw: ["ListenBrainz", "Last.fm", "同步", "导入", "iPhone", "历史", "重复", "Pro", "迁移", "30 天", "import", "migrate"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "自动同步",
                kw: ["ListenBrainz", "Last.fm", "同步", "自动", "每小时", "iPhone", "桥接", "Pro"]),
        account("listenBrainz", path: ["ListenBrainz", "规则"], sectionValue: "settings", "从文件导入",
                kw: ["ListenBrainz", "Last.fm", "导入", "文件", "导出", "JSON", "CSV", "历史", "补交", "迁移", "搬家", "旧记录",
                     "lastfm.ghan.nl", "ghan", "lastfmstats", "lastfmstats.com"]),
        account("lastfm", path: ["Last.fm"], "账号信息", kw: ["Last.fm", "账号", "用户名", "连接", "断开", "API Key", "Pro"]),
        account("lastfm", path: ["Last.fm"], "Scrobble 到 Last.fm", kw: ["Last.fm", "scrobble", "提交", "暂停", "关闭"]),
        account("lastfm", path: ["Last.fm"], "待补交的收听", alt: ["补交"],
                kw: ["Last.fm", "scrobble", "补交", "补提交", "回填", "本机", "两周", "删除",
                     "pending", "unsent", "offline"]),
        account("lastfm", path: ["Last.fm", "统计"], sectionValue: "stats", "最近记录",
                kw: ["Last.fm", "统计", "今天", "近 7 天", "累计", "最近收听", "正在播放", "第 N 次", "喜欢"]),
        account("lastfm", path: ["Last.fm", "榜单"], sectionValue: "chart", "收听最多",
                kw: ["Last.fm", "榜单", "排行", "Top", "歌曲", "专辑", "歌手", "排名变化"]),
        account("lastfm", path: ["Last.fm", "足迹"], sectionValue: "onThisDay", "收听足迹",
                kw: ["Last.fm", "足迹", "热力图", "收听热力图", "里程碑", "连续"]),
        account("lastfm", path: ["Last.fm", "足迹"], sectionValue: "onThisDay", "收听时段",
                kw: ["Last.fm", "足迹", "时段", "几点", "一天中"]),
        account("lastfm", path: ["Last.fm", "足迹"], sectionValue: "onThisDay", "歌手地区分布",
                kw: ["Last.fm", "足迹", "地区", "国家", "歌手"]),
        account("lastfm", path: ["Last.fm", "足迹"], sectionValue: "onThisDay", "那年今日",
                kw: ["Last.fm", "足迹", "去年今天", "回顾"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "Scrobble 规则", kw: ["Last.fm", "scrobble", "记录", "规则"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "匹配模式", kw: ["Last.fm", "scrobble", "合唱", "歌手", "歌名", "曲名", "繁简", "匹配"]),
        // 「匹配模式」选了「自定义」才出现的两个维度。照样登记:用户搜「繁简」「合唱」时
        // 该找得到它们,找到了再去把档位切到自定义 —— 搜不到才是坏体验。标题本身只剩字段名,
        // 所以关键词要把「改写 / 合唱 / 第一位」这些用户嘴里的说法都收进来。
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "歌名", kw: ["Last.fm", "scrobble", "歌名", "曲名", "繁简", "改写", "匹配", "编目", "自定义"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "歌手", kw: ["Last.fm", "scrobble", "歌手", "合唱", "第一位", "改写", "匹配", "编目", "自定义"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "Scrobble 时机", kw: ["Last.fm", "scrobble", "50%", "曲终"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "Scrobble 短于 30 秒的曲目", kw: ["Last.fm", "scrobble", "短曲"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "Scrobble 的播放器", kw: ["Last.fm", "scrobble", "播放器", "排除", "不上送", "浏览器"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "从 ListenBrainz 同步",
                kw: ["Last.fm", "ListenBrainz", "同步", "导入", "Spotify", "来源", "重复", "import", "migrate"]),
        account("lastfm", path: ["Last.fm", "规则"], sectionValue: "settings", "自动同步",
                kw: ["Last.fm", "ListenBrainz", "同步", "自动", "每小时", "Spotify", "来源"]),
        account("stateRelay", path: ["网页推送"], "连接信息", kw: ["中继", "网页", "relay", "worker", "推送"]),
        account("bark", path: ["推送提醒"], "推送渠道", kw: ["推送", "渠道", "通知", "添加渠道", "发送测试", "webhook", "Bark", "Telegram", "钉钉", "飞书",
                                                        "企业微信", "Discord", "Slack", "Server酱", "ntfy", "通用 Webhook",
                                                        "启用", "停用", "预览", "报告内容", "推送内容", "完整", "精简", "概况",
                                                        "模板", "自定义", "占位符", "文案", "格式"]),
        account("bark", path: ["推送提醒"], "推送时间", kw: ["推送时间", "几点", "时间", "定时", "时区", "发送时间", "推送", "免打扰", "静默"]),
        account("bark", path: ["推送提醒"], "听歌报告", kw: ["推送", "通知", "提醒", "日报", "周报", "月报", "年报",
                                                        "推到", "全部渠道", "选择渠道"]),
        account("bark", path: ["推送提醒"], "数据来源", kw: ["数据源", "Last.fm", "ListenBrainz", "听歌报告"]),
        account("bark", path: ["推送提醒"], "每类列出", kw: ["条数", "前几名", "Top", "排行", "歌手", "专辑", "歌曲", "听歌报告"]),
        account("bark", path: ["推送提醒"], "每周听歌小结", kw: ["周报", "推送", "Bark"]),
        account("bark", path: ["推送提醒"], "每日听歌报告", kw: ["日报", "推送", "Bark"]),
        account("bark", path: ["推送提醒"], "每月听歌小结", kw: ["月报", "推送", "Bark", "专辑"]),
        account("bark", path: ["推送提醒"], "年度听歌小结", kw: ["年报", "年度", "推送", "Bark", "专辑"]),
        account("bark", path: ["推送提醒"], "推送记录", kw: ["推送", "记录", "失败", "重发", "送达", "历史"]),
        account("discord", path: ["Discord"], "在 Discord 上显示", kw: ["Discord", "正在听", "状态", "资料卡", "Rich Presence"]),
        account("discord", path: ["Discord"], sectionValue: "display", "显示内容", kw: ["Discord", "状态", "角标", "暂停"]),
        account("discord", path: ["Discord"], sectionValue: "display", "「正在收听」后面显示",
                kw: ["Discord", "正在听", "正在收听", "资料卡", "播放器", "歌名", "歌手"]),
        account("discord", path: ["Discord"], sectionValue: "display", "用户名下方显示", kw: ["Discord", "好友列表", "成员列表", "状态", "歌名", "歌手", "播放器"]),
        account("discord", path: ["Discord"], sectionValue: "display", "封面角标", kw: ["Discord", "角标", "小图", "图标", "Lyrimuse", "播放器", "官网"]),
        account("discord", path: ["Discord"], sectionValue: "display", "暂停后", kw: ["Discord", "暂停", "保留", "清掉", "进度条"]),
        account("discord", path: ["Discord"], sectionValue: "display", "歌曲信息",
                kw: ["Discord", "歌名", "歌手", "专辑", "歌词", "当前歌词", "第一行", "第二行", "第三行", "顺序", "合并", "资料卡"]),
        account("discord", path: ["Discord"], sectionValue: "display", "状态文字", kw: ["Discord", "正在收听", "用户名", "好友列表"]),
        account("discord", path: ["Discord"], sectionValue: "display", "封面与进度", kw: ["Discord", "封面", "角标", "进度条", "暂停"]),
        account("discord", path: ["Discord"], sectionValue: "display", "为歌手和专辑添加前缀", kw: ["Discord", "演唱", "专辑", "前缀", "by", "on"]),
        account("discord", path: ["Discord"], sectionValue: "buttons", "按钮", kw: ["Discord", "按钮", "链接", "button"]),
        account("discord", path: ["Discord"], sectionValue: "buttons", "自定义按钮", kw: ["Discord", "按钮", "自定义", "链接", "button"]),
        account("discord", path: ["Discord"], sectionValue: "buttons", "「在播放器上收听」", kw: ["Discord", "按钮", "收听", "歌曲页", "链接"]),
        account("discord", path: ["Discord"], sectionValue: "buttons", "「获取 Lyrimuse」", kw: ["Discord", "按钮", "官网", "Lyrimuse"]),
        account("discord", path: ["Discord"], sectionValue: "privacy", "隐私", kw: ["Discord", "隐藏", "播放器", "不显示"]),
        account("discord", path: ["Discord"], sectionValue: "privacy", "暂时隐藏", kw: ["Discord", "隐藏", "暂时", "隐私", "不显示"]),
        account("discord", path: ["Discord"], sectionValue: "privacy", "隐藏歌曲信息", kw: ["Discord", "隐私", "隐藏歌名", "不显示", "匿名"]),
        account("discord", path: ["Discord"], sectionValue: "display", "显示进度条", kw: ["Discord", "进度条", "时间", "隐私"]),
        account("discord", path: ["Discord"], sectionValue: "privacy", "显示哪些播放器", kw: ["Discord", "播放器", "排除", "浏览器"]),
    ]
}

/// 匹配与排序:纯函数,App 侧把本地化后的字段喂进来。
public enum SettingsSearchMatcher {
    /// 比较用的形式:转成 NFC(下面按 Unicode 标量比较,先统一组合形式)、小写,再去掉全部标点和空白,
    /// 打「lastfm」「last fm」都能搜到「Last.fm」,打「fontsize」能搜到「Font Size」(见 14 章决策 226)。CJK 没有大小写,小写对它是恒等。
    /// 只去标点(`punctuationCharacters`)和空白,不去符号和组合附加符:泰文、印地语、越南语的元音和声调记号是组合符,去了就搜不准。
    /// 土耳其语的 i 两对(İ / i、I / ı)按语言无关的规则小写会对不上:「İ」成了 i + U+0307、「I」成了 i;
    /// 这里把 i + U+0307 和 ı 都折成 i,打「ileri」「isik」都能搜到「İleri」「Işık」。
    /// 印地语输入时常省掉 nukta(U+093C)、拿 anusvara(U+0902)代 chandrabindu(U+0901):去掉 nukta、把 chandrabindu 折成 anusvara,
    /// 打「फॉन्ट」「दिखाएं」也能搜到「फ़ॉन्ट」「दिखाएँ」。
    public static func normalize(_ text: String) -> String {
        let folded = text.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "i\u{307}", with: "i", options: .literal)
            .replacingOccurrences(of: "\u{131}", with: "i", options: .literal)
            .replacingOccurrences(of: "\u{93C}", with: "", options: .literal)
            .replacingOccurrences(of: "\u{901}", with: "\u{902}", options: .literal)
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: folded.unicodeScalars.lazy.filter { !ignoredScalars.contains($0) })
        return String(kept)
    }

    private static let ignoredScalars = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)

    /// 命中等级:0 = 标题以查询开头,1 = 标题包含,2 = 只在副标题/关键词/面包屑里;nil = 不命中。
    /// 查询先按空白拆成多个词再各自归一化,**每个词**都得在标题或次要字段里出现,等级取最好的那个词决定的标题命中;
    /// 只剩标点的词丢掉,全是标点的查询不命中。
    /// 按 Unicode 标量比较(`.literal`),不按字形簇:泰文打到一半(「เนื」还没打声调符号)也要能命中「เนื้อเพลง」。
    public static func rank(query: String, title: String, secondary: [String]) -> Int? {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map { normalize(String($0)) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        let t = normalize(title)
        let others = secondary.map(normalize)
        var best = 3
        func has(_ text: String, _ term: String, anchored: Bool = false) -> Bool {
            text.range(of: term, options: anchored ? [.literal, .anchored] : .literal) != nil
        }
        for term in terms {
            if has(t, term, anchored: true) { best = min(best, 0); continue }
            if has(t, term) { best = min(best, 1); continue }
            if others.contains(where: { has($0, term) }) { best = min(best, 2); continue }
            return nil
        }
        return best == 3 ? nil : best
    }

    /// 按等级稳定排序(同级保持目录顺序),不命中的剔掉。
    public static func ranked<T>(_ items: [T], query: String, title: (T) -> String, secondary: (T) -> [String]) -> [T] {
        let scored: [(Int, Int, T)] = items.enumerated().compactMap { index, item in
            rank(query: query, title: title(item), secondary: secondary(item)).map { ($0, index, item) }
        }
        return scored.sorted { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }.map { $0.2 }
    }

    /// 侧栏结果列表的排法:同一页的排在一起,页与页按各自最靠前的那一条排,一样靠前时页名(`path`
    /// 的第一段)对得上的先排,搜「Last.fm」时 Last.fm 页不落在「从 Last.fm 同步」那一页后面;页内按等级,同级保持目录顺序。
    /// 等级比 `rank` 细一档:标题没命中时,所在的页、分段、组名对得上的排在只有关键词、副标题、别的语言译文沾边的前面。
    public static func rankedByPage<T, Page: Hashable>(_ items: [T], query: String, title: (T) -> String, path: (T) -> [String],
                                                       secondary: (T) -> [String], page: (T) -> Page) -> [T] {
        var pages: [Page: Int] = [:]
        var groups: [[(level: Int, index: Int, item: T)]] = []
        for (index, item) in items.enumerated() {
            guard var level = rank(query: query, title: title(item), secondary: secondary(item)) else { continue }
            if level == 2, rank(query: query, title: title(item), secondary: path(item)) == nil { level = 3 }
            let key = page(item)
            if pages[key] == nil {
                pages[key] = groups.count
                groups.append([])
            }
            groups[pages[key]!].append((level, index, item))
        }
        func before(_ a: (level: Int, index: Int, item: T), _ b: (level: Int, index: Int, item: T)) -> Bool {
            a.level != b.level ? a.level < b.level : a.index < b.index
        }
        let ordered = groups.map { group -> (best: (level: Int, index: Int, item: T), named: Bool, items: [T]) in
            let sorted = group.sorted(by: before)
            return (sorted[0], rank(query: query, title: path(sorted[0].item).first ?? "", secondary: []) != nil, sorted.map(\.item))
        }
        return ordered.sorted { a, b in
            if a.best.level != b.best.level { return a.best.level < b.best.level }
            return a.named != b.named ? a.named : a.best.index < b.best.index
        }.flatMap(\.items)
    }
}
