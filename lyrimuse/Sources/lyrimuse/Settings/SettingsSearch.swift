import AppKit
import Combine
import LyrimuseCore
import SwiftUI
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "settings-search")

// 设置搜索:侧栏顶部一个搜索框,按 Core `SettingsSearchCatalog` 出结果,
// 命中后翻到那一页、切到那一段、展开那个抽屉、把那一行高亮一下并滚进视野。
//
// 三块拼起来:
//   - `SettingsSearchIndex`:把目录条目本地化成能搜的字段(当前语言标题 + 简体键 + 其它语言包的译文 +
//     关键词 + 面包屑),按 `SettingsSearchMatcher.rankedByPage` 排序,同一页的排在一起。各语言一起索引是为了「英文界面打中文、中文界面
//     打英文」都能搜到——译文表从 bundle 里的 .lproj/Localizable.strings 读,跟 L10n.t 同一份文件。
//     这十几份表由 `SettingsSearchTranslations` 在后台读,主线程不读(见 14 章决策 217)。
//   - `SettingsSearchRouter`:命中后的"信号":高亮哪些标题、哪个抽屉该展开。SettingsView 根部把它
//     塞进 Environment,行组件(SettingsRow / SettingsSubRow / SettingsCardHeader)只读 Environment ——
//     不让一百多行各自订阅一个单例,也不让设置窗口之外(菜单栏面板)复用这些组件的地方被牵动。
//   - `SettingsSearchHighlight` + `SettingsRevealInScrollView`:行自己判"我是不是被点名的那一行",
//     是就画一层高亮并把自己滚进可见区。滚动走 AppKit 的 `NSView.scrollToVisible`(设置页的
//     ScrollView 底下就是 NSScrollView),不用给六个页面各挂 ScrollViewReader、也不用给一百多行
//     各写 `.id()`。
//
// 高亮拿**本地化后的标题字符串**相等来判,而不是给每一行发 id:调用点一行都不用改,代价是同一页上
// 两行同名会一起亮——目录按分段登记,同名行(三个面各有「对齐方式」)从不同时在屏,可接受。

// MARK: - 索引

struct SettingsSearchHit: Identifiable, Hashable {
    let entry: SettingsSearchEntry
    /// 当前语言下的标题(= 界面上那一行的 title),高亮就靠它相等。
    let title: String
    /// 标题随状态切换的行(菜单栏「文字颜色 / 未唱到的颜色」)的另外几种显示写法。
    let alternateTitles: [String]
    let subtitle: String?
    let breadcrumb: String
    /// 面包屑各段,当前语言和简体键各一份:打的词在里面的排在只有关键词沾边的前面。
    let path: [String]
    /// 除标题外还能命中的全部文本。
    let secondary: [String]

    var id: String { entry.id }
    var highlightTitles: Set<String> { Set([title] + alternateTitles) }
}

@MainActor
final class SettingsSearchIndex {
    static let shared = SettingsSearchIndex()

    private var cached: (language: String, playerName: String, hits: [SettingsSearchHit])?
    private let translations = SettingsSearchTranslations()

    /// 设置窗口一出现就调:在后台把各语言包的译文读好,第一次搜索时不用再读。
    func prefetch() { translations.start() }

    func search(_ query: String) -> [SettingsSearchHit] {
        // 这台 Mac 此刻没有触控栏时,「歌词显示 › 触控栏」那一段只有一张说明卡:留着「触控栏歌词」那一条(搜到之后
        // 落到说明卡上),那几项配置和「快捷键」页「展开/收起触控栏歌词」那一行(没有触控栏时不出现)不进结果 ——
        // 点过去找不到对应的行。系统录不了音频时灵动岛没有「跟随音乐跳动」按钮,同理不进结果(05 章决策 152)。
        let showsTouchBarRows = TouchBarAvailability.shared.isPresent
        let showsFollowsAudio = RealAudioMeter.isSupported
        // 「实时活动」那一段不出现时,它的条目也不进结果。
        let showsLiveActivity = LiveActivityController.shared.isOffered
        // 「在 Dock 中显示」关着时没有播放进度那一行。
        let showsDockProgressRow = AppSettings.shared.showInDock
        let showsFollowAudioCard = PodcastTranscriptAligner.isSupported
        // 小牛翻译那一行收起时(非中文界面、没开也没填 Key),这个关键词不再把「翻译来源」卡搜出来。
        let showsNiuTrans = FeatureSettingsStore.shared.listedTranslationEngines.contains(.niutrans)
        let all = hits().filter {
            (showsTouchBarRows
                || ($0.entry.sectionValue != SettingsSearchCatalog.touchBarSectionValue
                    && $0.entry.titleKey != SettingsSearchCatalog.touchBarHotkeyTitleKey)
                || $0.entry.titleKey == SettingsSearchCatalog.touchBarToggleTitleKey)
                && (showsLiveActivity || $0.entry.sectionValue != SettingsSearchCatalog.liveActivitySectionValue)
                && (showsDockProgressRow || $0.entry.titleKey != SettingsSearchCatalog.dockProgressTitleKey)
                && (showsFollowsAudio || $0.entry.titleKey != SettingsSearchCatalog.notchFollowsAudioTitleKey)
                && (showsFollowAudioCard || ($0.entry.titleKey != SettingsSearchCatalog.transcriptFollowTitleKey
                    && $0.entry.titleKey != SettingsSearchCatalog.songAlignTitleKey))
        }
        return SettingsSearchMatcher.rankedByPage(all, query: query, title: { $0.title }, path: { $0.path }, secondary: { hit in
            showsNiuTrans ? hit.secondary : hit.secondary.filter { $0 != SettingsSearchCatalog.niuTransKeyword }
        }, page: { $0.entry.destination })
    }

    /// 目录里标题键为 `titleKey` 的那一条(本地化好的);不止一条时取第一条。给了 `sectionValue` 只认落在那一段的。
    func hit(titleKey: String, sectionValue: String? = nil) -> SettingsSearchHit? {
        hits().first { $0.entry.titleKey == titleKey && (sectionValue == nil || $0.entry.sectionValue == sectionValue) }
    }

    private func hits() -> [SettingsSearchHit] {
        let language = L10n.current
        let playerName = YtmRsEdition.displayName
        if let cached, cached.language == language, cached.playerName == playerName { return cached.hits }
        let tables = translations.wait()
        let built = SettingsSearchCatalog.entries.map { localize($0, tables: tables) }
        cached = (language, playerName, built)
        return built
    }

    private func localize(_ entry: SettingsSearchEntry, tables: [String: [String: String]]) -> SettingsSearchHit {
        // 「Aeri 接口 / ytm-rs 接口」列现在界面上写着的那个,另一个留作备用写法。
        let shown = entry.alternateTitleKeys.first { $0 == YtmRsEdition.interfaceTitleKey } ?? entry.titleKey
        let title = L10n.t(shown)
        let alternates = ([entry.titleKey] + entry.alternateTitleKeys).filter { $0 != shown }.map(L10n.t)
        let subtitle = entry.subtitleKey.map(L10n.t)
        let path = entry.pathKeys.map(L10n.t)
        var secondary: [String] = alternates + entry.keywords + path
        secondary.append(entry.titleKey)
        secondary.append(contentsOf: entry.alternateTitleKeys)
        secondary.append(contentsOf: entry.pathKeys)
        if let subtitle { secondary.append(subtitle) }
        // 其它语言的译文:界面是中文时也能打英文搜到,反过来也成立。
        for language in UILanguage.packs where language != L10n.current {
            let table = tables[language] ?? [:]
            for key in [entry.titleKey] + entry.alternateTitleKeys {
                if let translated = table[key] { secondary.append(translated) }
            }
        }
        return SettingsSearchHit(entry: entry, title: title, alternateTitles: alternates, subtitle: subtitle,
                                 breadcrumb: path.joined(separator: " › "), path: path + entry.pathKeys, secondary: secondary)
    }

}

/// 各语言包里设置搜索用得到的译文(目录条目的标题键、别名标题键),按语言分表。十几份 Localizable.strings
/// 只在后台队列上读一次;主线程要用时还没读完就等它读完,不自己读,也不先拿缺了别的语言的结果出来。
final class SettingsSearchTranslations: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var tables: [String: [String: String]]?

    func start() {
        condition.lock()
        defer { condition.unlock() }
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .userInitiated).async {
            let read = Self.read()
            self.condition.lock()
            self.tables = read
            self.condition.broadcast()
            self.condition.unlock()
        }
    }

    func wait() -> [String: [String: String]] {
        start()
        condition.lock()
        defer { condition.unlock() }
        while tables == nil { condition.wait() }
        return tables ?? [:]
    }

    /// 每个语言包只留目录用得到的那几百个键。找语言包的方式跟 L10n.swift 一致(目录名小写);
    /// `swift build` 直接跑、资源没打进 bundle 时拿到空表,搜索退化成只搜当前语言——不报错。
    private static func read() -> [String: [String: String]] {
        let keys = Set(SettingsSearchCatalog.entries.flatMap { [$0.titleKey] + $0.alternateTitleKeys })
        var result: [String: [String: String]] = [:]
        for language in UILanguage.packs {
            var table: [String: String] = [:]
            if let dir = Bundle.main.path(forResource: language, ofType: "lproj"),
               let dict = NSDictionary(contentsOfFile: dir + "/Localizable.strings") as? [String: String] {
                for key in keys {
                    if let translated = dict[key] { table[key] = translated }
                }
            }
            result[language] = table
        }
        return result
    }
}

// MARK: - 路由(命中后的信号)

@MainActor
final class SettingsSearchRouter: ObservableObject {
    static let shared = SettingsSearchRouter()

    /// 正在高亮的行标题(本地化后)。行组件经 Environment 读它。
    @Published private(set) var highlightedTitles: Set<String> = []
    /// 待展开的「全部设置」抽屉;抽屉展开后调 `consumeDrawer` 清掉。
    @Published private(set) var pendingDrawer: LyricsSurface?

    private var clearHighlight: DispatchWorkItem?
    private var clearDrawer: DispatchWorkItem?

    /// 高亮停留多久。要盖住分段切换 + 抽屉展开动画(settingsCardReveal)+ 用户把目光挪过去的时间。
    static let highlightDuration: TimeInterval = 1.8

    func reveal(_ hit: SettingsSearchHit, for duration: TimeInterval = SettingsSearchRouter.highlightDuration) {
        clearHighlight?.cancel()
        clearDrawer?.cancel()
        pendingDrawer = hit.entry.drawer
        highlightedTitles = hit.highlightTitles.union(Self.gateTitles(for: hit.entry))

        let highlightWork = DispatchWorkItem { [weak self] in self?.highlightedTitles = [] }
        clearHighlight = highlightWork
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: highlightWork)

        // 抽屉没接走(比如那一段没显示出来)也别让它悬着,下次正常打开那一段就会莫名展开。
        let drawerWork = DispatchWorkItem { [weak self] in self?.pendingDrawer = nil }
        clearDrawer = drawerWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: drawerWork)
    }

    /// 同一页里点亮几行并滚过去,不翻页、不经搜索目录(那几行挂着 `.settingsSearchHighlight(title:)`)。
    func flash(titles: Set<String>) {
        clearHighlight?.cancel()
        highlightedTitles = titles
        let highlightWork = DispatchWorkItem { [weak self] in self?.highlightedTitles = [] }
        clearHighlight = highlightWork
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.highlightDuration, execute: highlightWork)
    }

    /// 从设置窗里别的地方跳到目录里的某一行:写分段 → 翻面板 → 高亮,同搜索命中那一套(SettingsView.openSettingsSearchHit,
    /// 那边是私有的;翻面板走 AppActions.requestSettings,窗口开着时当场生效)。只处理落在某个设置分类里的条目。
    /// `alsoHighlighting`:同一张卡里一起点亮的别的行(标题键)。同名的行不止一处时用 `sectionValue` 指定哪一段。
    /// 找不到这一条返回 false,什么都不做。
    @discardableResult
    func revealEntry(titleKey: String, sectionValue: String? = nil, alsoHighlighting extra: [String] = []) -> Bool {
        guard let hit = SettingsSearchIndex.shared.hit(titleKey: titleKey, sectionValue: sectionValue) else {
            logger.notice("reveal entry not found title=\(titleKey, privacy: .public) section=\(sectionValue ?? "-", privacy: .public)")
            return false
        }
        let entry = hit.entry
        if let key = entry.sectionKey, let value = entry.sectionValue {
            UserDefaults.standard.set(value, forKey: key)
        }
        guard case .tab(let raw) = entry.destination, let tab = SettingsTab(rawValue: raw) else { return false }
        AppActions.shared.requestSettings(.tab(tab))
        // 高亮等翻页之后的下一轮主线程再设:跟翻页挤在同一次按钮动作里,新页面上的行不画高亮底色。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reveal(hit)
            highlightedTitles.formUnion(extra.map(L10n.t))
        }
        return true
    }

    /// 搜到的行此刻因为某项设置没显示时,把决定它出不出现的那一行也点亮(滚过去的就是那一行)。哪一行看哪个条件在 Core
    /// `SettingsSearchCatalog.rowGates`,条件真假在 `rowCondition`。
    static func gateTitles(for entry: SettingsSearchEntry) -> Set<String> {
        SettingsSearchCatalog.gateTitle(path: entry.pathKeys, title: entry.titleKey) { rowCondition($0, entry: entry) }
            .map { [L10n.t($0)] } ?? []
    }

    /// `rowGates` 里各条件此刻的真假(假 = 那一行不在页面上)。每一条的写法跟那一行自己的显隐同步:菜单栏
    /// `MenuBarLayoutRows` / `MenuBarWidthModeRow` / `MenuBarColorRows`,灵动岛 `NotchLyricRowSettingsRows` / `NotchEarSettingsRows`,悬浮歌词
    /// `OverlayStyleSettingsRows`,触控栏 `TouchBarSettingsRows`,歌词窗口 `lyricsWindowRows` / `WebLyricsSettingsCard`,
    /// Last.fm「Scrobble 规则」。歌词窗口两种尺寸各存一份:按跳过去之后预览显示的那一种算。认不出的名字当真(不加门)。
    static func rowCondition(_ name: String, entry: SettingsSearchEntry) -> Bool {
        let s = AppSettings.shared
        let features = FeatureSettingsStore.shared
        let mini = entry.lyricsWindowMini ?? UserDefaults.standard.bool(forKey: LyricsWindowPreviewStage.showsMiniStorageKey)
        let windowBackground = mini ? s.lyricsWindowMiniBackgroundMode : s.lyricsWindowBackgroundMode
        switch name {
        case "menuBar.centerSelected": return s.menuBarLyricsPlacement == .screenCenter
        case "menuBar.centerIdle": return !MenuBarPlacementRow.centerInUse(s)
        case "menuBar.showsLyrics": return s.menuBarLyricsContent == .lyrics
        case "menuBar.secondaryTranslation": return s.menuBarSecondaryChoice == .translation
        case "menuBar.secondaryRomanization": return s.menuBarSecondaryChoice == .romanization
        case "menuBar.fillColorShown": return s.menuBarLyricsKaraoke || s.menuBarLyricsIconPosition != .off
        case "menuBar.colorRowsShown": return !s.menuBarLyricsRainbow || s.menuBarLyricsIconPosition != .off
        case "notch.glass": return s.notchUsesGlass
        case "notch.liveGlass": return s.notchUsesGlass && s.notchGlassStyle != .frosted
        case "notch.standardGlass": return s.notchUsesGlass && s.notchGlassStyle == .regular
        case "notch.showLyrics": return s.notchLyricsLocation != .hidden
        case "notch.lyricLineShown": return s.notchLyricsLocation == .lyricRow || s.notchLyricsLocation == .topRow
        case "notch.lyricsInEars": return s.notchLyricsLocation == .ears
        case "notch.lyricRowShown": return s.notchLyricsLocation == .lyricRow
        case "notch.lyricRowArtwork": return s.notchLyricRowShowsArtwork
        case "notch.expandedNextLine": return !s.notchSecondaryLine.hidesExpandedNextLinePreview
        case "notch.secondaryTranslation": return s.notchSecondaryLine == .translation
        case "notch.secondaryRomanization": return s.notchSecondaryLine == .romanization
        case "notch.lyricList": return s.notchExpandedLyricList
        case "notch.lyricListOff": return !s.notchExpandedLyricList
        case "notch.equalizer": return s.notchShowsEqualizer && RealAudioMeter.isSupported
        case "overlay.karaoke": return s.overlayLyricsKaraoke
        case "overlay.notRainbow": return !s.overlayRainbow
        case "overlay.stroke": return s.textStrokeEnabled
        case "overlay.glass": return s.overlayBackgroundStyle == .frostedGlass
        case "overlay.liquidGlass": return s.overlayBackgroundStyle == .liquidGlass
        case "overlay.standardGlass": return s.overlayBackgroundStyle == .liquidGlass && s.overlayGlassStyle == .regular
        case "overlay.liveGlass": return s.overlayBackgroundStyle == .liquidGlass && s.overlayGlassStyle != .frosted
        case "overlay.backgroundColor": return s.overlayBackgroundStyle != .liquidGlass
        case "overlay.fadeOnHover": return s.overlayFadeOnHover
        case "overlay.hoverControls": return s.overlayShowHoverControls
        case "liveActivity.list": return s.liveActivityCardStyle == .list
        case "liveActivity.pillText": return s.liveActivityPill.hasText
        case "touchBar.artwork": return s.touchBarShowsArtwork
        case "touchBar.controls": return s.touchBarShowsControls
        case "touchBar.secondaryTranslation": return s.touchBarSecondaryLine == .translation
        case "touchBar.secondaryRomanization": return s.touchBarSecondaryLine == .romanization
        case "lyricsWindow.gradient": return windowBackground == .gradient
        case "lyricsWindow.glass": return windowBackground == .glass
        case "lyricsWindow.customText":
            return (mini ? s.lyricsWindowMiniTextColorMode : s.lyricsWindowTextColorMode).usesCustomColor
        case "lyricsWindow.karaoke": return mini ? s.lyricsWindowMiniLyricsKaraoke : s.lyricsWindowLyricsKaraoke
        case "lyricsWindow.miniFade": return s.lyricsWindowMiniFadeOnHover
        case "lyricsWindow.miniLayoutNotList": return s.lyricsWindowMiniLyricsLayout != .list
        case "web.lan": return s.webLyricsAllowLAN
        case "obs.lan": return s.obsLyricsAllowLAN
        case "web.running":
            return WebLyricsSettingsRows(enabled: s.webLyricsEnabled, failed: WebLyricsServer.screen.failedToStart,
                                         allowsLAN: s.webLyricsAllowLAN).offersCopy
        case "obs.running":
            return WebLyricsSettingsRows(enabled: s.obsLyricsEnabled, failed: WebLyricsServer.obs.failedToStart,
                                         allowsLAN: s.obsLyricsAllowLAN).offersCopy
        case "web.ipLink": return WebLyricsLANLinks(WebLyricsServer.screen).ip != nil
        case "obs.ipLink": return WebLyricsLANLinks(WebLyricsServer.obs).ip != nil
        case "translation.machine": return features.lyricsMachineTranslation
        case "lastfm.mirror": return features.lastfmMirrorScrobble
        case "lastfm.matchCustom": return features.lastfmMatchMode == .custom
        case "listenBrainz.submit": return features.listenBrainzSubmit
        case "listenBrainz.matchCustom": return features.listenBrainzWriteMode == .custom
        case "listenBrainz.linked": return !ConfigStore.shared.listenbrainzToken.isEmpty
        case "lastfm.linked": return !ConfigStore.shared.lastfmScrobbleSessionKey.isEmpty
        case "listening.bothConnected": return ListeningStatsHub.shared.bothConnected
        case "romanization.japanese": return s.romanizationScripts.contains(.japanese)
        default: return true
        }
    }

    func consumeDrawer(_ surface: LyricsSurface) {
        guard pendingDrawer == surface else { return }
        pendingDrawer = nil
        clearDrawer?.cancel()
    }
}

// MARK: - Environment

private struct SettingsSearchHighlightedTitlesKey: EnvironmentKey {
    static let defaultValue: Set<String> = []
}

private struct SettingsSearchPendingDrawerKey: EnvironmentKey {
    static let defaultValue: LyricsSurface? = nil
}

extension EnvironmentValues {
    /// 搜索命中后要高亮的行标题。只有设置窗口根部注入;别处默认空集,组件什么都不画。
    var settingsSearchHighlightedTitles: Set<String> {
        get { self[SettingsSearchHighlightedTitlesKey.self] }
        set { self[SettingsSearchHighlightedTitlesKey.self] = newValue }
    }

    /// 搜索命中后要展开的「全部设置」抽屉。
    var settingsSearchPendingDrawer: LyricsSurface? {
        get { self[SettingsSearchPendingDrawerKey.self] }
        set { self[SettingsSearchPendingDrawerKey.self] = newValue }
    }
}

// MARK: - 行高亮 + 滚进视野

/// 挂在 SettingsRow / SettingsSubRow / SettingsCardHeader 上:标题在被点名集合里就画一层高亮,
/// 同时把自己滚进可见区。`title` 为 nil(没标题的子行)时什么都不做。
struct SettingsSearchHighlight: ViewModifier {
    let title: String?
    @Environment(\.settingsSearchHighlightedTitles) private var highlightedTitles

    private var isHighlighted: Bool {
        guard let title, !title.isEmpty else { return false }
        return highlightedTitles.contains(title)
    }

    func body(content: Content) -> some View {
        content
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .padding(.horizontal, 4)
                        .transition(.opacity)
                    SettingsRevealInScrollView()
                }
            }
            // 只绑 isHighlighted:淡入淡出只跟高亮本身走,行里别的布局变化(开关联动长出一行)
            // 不会被顺带动起来。
            .animation(.easeOut(duration: 0.3), value: isHighlighted)
    }
}

extension View {
    func settingsSearchHighlight(title: String?) -> some View {
        modifier(SettingsSearchHighlight(title: title))
    }
}

/// 一进视图树就把宿主行滚进最近的 NSScrollView 可见区。做两次:立刻一次(行已经在屏就位),
/// 再过一个抽屉展开动画的时长一次(行是随抽屉长出来的,第一次时它的最终位置还没定)。
private struct SettingsRevealInScrollView: NSViewRepresentable {
    func makeNSView(context: Context) -> RevealView { RevealView() }
    func updateNSView(_ nsView: RevealView, context: Context) { nsView.scheduleReveal() }

    final class RevealView: NSView {
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleReveal()
        }

        func scheduleReveal() {
            guard !scheduled, window != nil else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in self?.reveal() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.reveal() }
        }

        private func reveal() {
            guard window != nil, enclosingScrollView != nil else { return }
            // 上下各留一截,别让目标行贴着可见区边缘。
            scrollToVisible(bounds.insetBy(dx: 0, dy: -72))
        }
    }
}

// MARK: - 搜索框与结果行

/// 侧栏顶部的搜索框。⌘F 聚焦;Esc 先清空、再按一次让出焦点;回车打开第一条结果。
///
/// 焦点状态由 SettingsView 持有再传进来(`FocusState<Bool>.Binding`),因为让出焦点的时机在它那边:
/// 用户点了侧栏别的分类、或打开了一条结果,光标就不该继续在这里闪(实测提出)。
/// 窗口刚打开时它是键视图环里第一个文本框,AppKit 会默认把第一响应者给它——`onAppear` 里下一个
/// 运行环让掉,跟系统设置一致:搜索框没人碰就不闪光标。
struct SettingsSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // 占位词从「搜索设置」缩成「搜索」,跟系统设置一致 —— 框就在设置窗口里,"设置"两字是废话。
            TextField(L10n.t("搜索"), text: $text)
                .namedForAccessibility(L10n.t("搜索"))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onSubmit(onSubmit)
                .onExitCommand {
                    if text.isEmpty { focused.wrappedValue = false } else { text = "" }
                }
                .onAppear {
                    // 初始第一响应者是窗口显示时同步指派的,这里晚一拍再让掉才生效。
                    DispatchQueue.main.async { focused.wrappedValue = false }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.glassIcon())
                .accessibilityLabel(L10n.t("清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        // 尺寸跟系统设置的搜索框取齐:26pt 高、圆角 8。
        .frame(height: 26)
        // 材质走设计系统的入口(液态玻璃 API 只准出现在 SettingsDesignSystem,contracts 组守着)。
        .settingsSearchFieldBackground()
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background {
            // ⌘F 的落点。设置窗口是 accessory App 的 Settings scene,没有「编辑 → 查找」菜单可挂,
            // 用一个不可见的按钮接快捷键。
            Button("") { focused.wrappedValue = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// 搜索结果前面那一页的图标,跟侧栏、实验室总览里那一行是同一个。「软件更新」平时没有自己的侧栏行,用它的上一级「关于」。
private struct SettingsSearchPageIcon: View {
    let destination: SettingsSearchEntry.Destination

    var body: some View {
        switch destination {
        case .tab(let raw): tabIcon(SettingsTab(rawValue: raw))
        case .softwareUpdate: tabIcon(.about)
        case .labs: labsIconBadge()
        case .lyricPlugins: lyricPluginFeatureIcon(size: 20)
        case .account(let name):
            if let account = AccountDestination.allCases.first(where: { String(describing: $0) == name }) {
                accountIconBadge(account)
            }
        }
    }

    @ViewBuilder private func tabIcon(_ tab: SettingsTab?) -> some View {
        if let tab { iconBadge(tab.icon, tint: tab.tint, top: tab.tintTop) }
    }
}

/// 侧栏里的一条搜索结果:那一页的图标、标题、面包屑。整行可点。侧栏窄,长标题先折成两行,再放不下才截断。
struct SettingsSearchResultRow: View {
    let hit: SettingsSearchHit
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                SettingsSearchPageIcon(destination: hit.entry.destination)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(hit.title)
                        .font(.system(size: 13))
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Text(hit.breadcrumb)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(cornerRadius: 6, fillInset: 3))
        .accessibilityLabel(hit.title)
        .accessibilityValue(hit.breadcrumb)
    }
}
