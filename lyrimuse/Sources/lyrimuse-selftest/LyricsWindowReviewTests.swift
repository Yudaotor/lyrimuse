import AppKit
import Foundation
import LyrimuseCore
import SwiftUI

// 歌词窗口(含迷你):浮层锚点、迷你窗装得下、滚动条位置、没词可调时放什么、旁白焦点框、纯文本渐隐,以及几句文案和按钮。
// 排版那几项离屏排一遍量位置,不看源码怎么写。

/// 离屏排版里的一块占位:固定尺寸,排完按名字找得到它落在哪。
struct Slab: NSViewRepresentable {
    let name: String
    let width: CGFloat?
    let height: CGFloat

    init(_ name: String, _ width: CGFloat?, _ height: CGFloat) {
        self.name = name
        self.width = width
        self.height = height
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: width ?? proposal.width ?? 10, height: height)
    }
}

/// 把一个视图按给定窗口大小离屏排一遍,交回各块占位的位置(左上原点)。
@MainActor
func slabFrames<V: View>(_ size: CGSize, _ view: V) -> [String: CGRect] {
    let host = NSHostingView(rootView: GeometryReader { _ in view.frame(maxWidth: .infinity, maxHeight: .infinity) })
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    var out: [String: CGRect] = [:]
    func walk(_ v: NSView) {
        if let id = v.identifier?.rawValue, id.hasPrefix("slab-") {
            let r = v.convert(v.bounds, to: host)
            out[String(id.dropFirst(5))] = host.isFlipped ? r : CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
        }
        v.subviews.forEach(walk)
    }
    walk(host)
    return out
}

/// 迷你窗的内容区:窗口去掉标题栏那 32pt。
private func miniContent(_ window: CGSize) -> CGSize { CGSize(width: window.width, height: window.height - 32) }

/// 迷你窗照真实尺寸搭一份:控制条四块的宽是装机版量出来的(走带 97、音量 108、时间轴 140 含「歌词」26、设置 34),顶部信息高 42。
@MainActor
private func miniFrames(_ size: CGSize, lyricsHeight: CGFloat, volume: Bool, middle: CGFloat = 114, label: CGFloat = 26,
                        deckReserve: CGFloat = 56) -> [String: CGRect] {
    slabFrames(size, MiniWindowScaffold(deckReserve: deckReserve, deckBottomInset: 18, barHeight: 3, minLyricsHeight: 34) {
        Slab("slab-header", 120, 42)
    } lyrics: {
        Slab("slab-lyrics", 200, lyricsHeight)
    } bar: {
        Slab("slab-bar", nil, 3)
    } deck: {
        MiniDeckRow { density in
            HStack(spacing: 8) {
                Slab("slab-transport", 97, 34)
                if volume, density.showsVolume { Slab("slab-volume", 108, 34) }
                Slab("slab-middle", middle + (density.showsOffsetLabel ? label : 0), 34)
                Slab("slab-settings", 34, 34)
            }
        }
        .frame(height: 34)
    })
}

/// 一种界面语言的字符串表。
struct ReviewLanguage {
    let name: String
    let table: [String: String]
    func text(_ key: String) -> String { table[key] ?? key }
}

/// 装进包的全部界面语言。`sources` 是 `lyrimuse/Sources`。
func reviewLanguages(_ sources: URL) -> [ReviewLanguage] {
    let root = sources.appendingPathComponent("lyrimuse/Resources")
    let packs = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasSuffix(".lproj") }.sorted()
    let out = packs.compactMap { pack -> ReviewLanguage? in
        guard let table = NSDictionary(contentsOf: root.appendingPathComponent("\(pack)/Localizable.strings")) as? [String: String] else { return nil }
        return ReviewLanguage(name: String(pack.dropLast(6)), table: table)
    }
    expectEqual(out.count >= 16, true, "界面语言的字符串表读得到(现 \(out.count) 种)")
    return out
}

@MainActor
func runLyricsWindowReviewTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    let window = source("lyrimuse/UI/LyricsWindowView.swift")
    let layer = source("lyrimuse/UI/LyricsLayerList.swift")

    // MARK: 「…」菜单和它点出来的面板(07 章决策 251)
    do {
        let a = CGRect(x: 338, y: 393, width: 26, height: 26)
        let b = CGRect(x: 352, y: 393, width: 26, height: 26)
        let anchor = PanelButtonAnchor()
        expectEqual(anchor.rect(buttonShown: true, live: a), a, "面板锚点: 按钮在,贴着它")
        expectEqual(anchor.rect(buttonShown: false, live: nil), nil, "面板锚点: 按钮没了就不画")
        expectEqual(anchor.rect(buttonShown: true, live: a), a, "面板锚点: 有 → 无 → 有,照样画得出")
        expectEqual(anchor.rect(buttonShown: false, live: a), nil, "面板锚点: 按钮没了、锚点还是旧值,不画")
        expectEqual(anchor.rect(buttonShown: true, live: nil), a, "面板锚点: 按钮回来了、锚点那一次漏报,用最近一次的位置画")
        expectEqual(anchor.rect(buttonShown: true, live: b), b, "面板锚点: 改了窗宽跟着走")
        expectEqual(anchor.rect(buttonShown: true, live: nil), b, "面板锚点: 漏报时用的是最近那次,不是第一次")
        expectEqual(PanelButtonAnchor().rect(buttonShown: true, live: nil), nil, "面板锚点: 从没量到过不画在 (0,0)")

        let full = sourceBody("private var fullBody: some View", in: window)
        expectEqual(sourceHas(full, "let moreButtonShown = showPlayerPane && !isIdle"), true,
                    "面板锚点(契约): 按钮在不在按窗口自己的状态判,不看锚点有没有值")
        expectEqual(sourceHas(full, """
                    if let rect = moreAnchor.rect(buttonShown: moreButtonShown, live: anchor.map { geo[$0].integral }) {
                        moreMenuPanels(anchor: rect, topInset: geo.safeAreaInsets.top)
                    }
                    """), true, "面板锚点(契约): 四块面板当场拿锚点画,不等回调存一份")
        expectEqual(sourceHas(full, ".onChange(of: moreButtonShown) { _, shown in if !shown { closeMorePanels() } }"), true,
                    "面板锚点(契约): 按钮没了收掉面板")
        let close = sourceBody("private func closeMorePanels()", in: window)
        expectEqual(["showsMoreMenu = false", "showsInfoPanel = false", "editorialPanel = nil", "showsChartsPanel = false"]
            .allSatisfy { close.contains($0) }, true, "面板锚点(契约): 四块一起收")
        let panels = sourceBody("private func moreMenuPanels(anchor: CGRect, topInset: CGFloat) -> some View", in: window)
        expectEqual(panels.components(separatedBy: "anchoredPanel(x: x, y: y,").count - 1, 4, "面板锚点(契约): 四块都贴同一个锚点")
    }

    // MARK: 歌词时间轴那一行(07 章决策 252)
    do {
        func row(_ value: CGFloat, reset: Bool) -> [String: CGRect] {
            slabFrames(CGSize(width: 320, height: 40), StableStepperRow(valueWidth: 52, showsReset: reset) {
                Slab("slab-title", 90, 20)
            } value: {
                Slab("slab-value", value, 16)
            } reset: {
                Slab("slab-reset", 24, 22)
            } steppers: {
                Slab("slab-minus", 24, 22)
                Slab("slab-plus", 24, 22)
            }.fixedSize())
        }
        let zero = row(1, reset: false)
        let some = row(38, reset: true)
        expectEqual([zero["minus"] != nil, zero["reset"] != nil], [true, true], "时间轴行: 偏移为 0 时「重置」照样占位")
        expectEqual([zero["minus"], zero["plus"]], [some["minus"], some["plus"]], "时间轴行: 数值变宽、「重置」出来,加减键不挪")
        let body = sourceBody("private var lyricsOffsetRow: some View", in: window)
        expectEqual(sourceHas(body, "StableStepperRow(valueWidth: Self.lyricsOffsetValueWidth, showsReset: trackMs != 0)"), true,
                    "时间轴行(契约): 用占位那套排版")
    }

    // MARK: 迷你窗装得下(07 章决策 253)
    do {
        let sizes = [CGSize(width: 420, height: 320), CGSize(width: 300, height: 200), CGSize(width: 300, height: 142)]
        for window in sizes {
            let size = miniContent(window)
            for volume in [false, true] {
                for lyrics in [CGFloat(20), 400] {
                    let f = miniFrames(size, lyricsHeight: lyrics, volume: volume)
                    let bounds = CGRect(origin: .zero, size: size)
                    let inside = ["bar", "transport", "middle", "settings"].allSatisfy { f[$0].map(bounds.contains) ?? false }
                    let tag = "\(Int(window.width))×\(Int(window.height)) 歌词高 \(Int(lyrics))\(volume ? " 带音量键" : "")"
                    expectEqual(inside, true, "迷你窗 \(tag): 进度条和每颗键都在窗内")
                    expectEqual(f["bar"]?.maxY, size.height, "迷你窗 \(tag): 进度条贴着窗底")
                    expectEqual(f["settings"].map { size.height - $0.maxY }, 18, "迷你窗 \(tag): 控制条离窗底不随歌词变")
                    expectEqual(f["header"] != nil, window.height >= 200, "迷你窗 \(tag): 矮到歌词剩不下两行时顶部信息让位")
                    if volume { expectEqual(f["volume"] != nil, size.width >= 420, "迷你窗 \(tag): 宽够才摆音量") }
                }
            }
        }
        let short = miniFrames(miniContent(CGSize(width: 300, height: 142)), lyricsHeight: 40, volume: false)
        expectEqual(short["lyrics"].map { $0.minY >= 12 && $0.maxY <= 110 - 56 }, true, "迷你窗: 顶部信息让位后,歌词不压右上角的窗口键,也不进控制条那一格")
        let long = miniFrames(miniContent(CGSize(width: 300, height: 200)), lyricsHeight: 20, volume: true, label: 52)
        expectEqual([long["middle"]?.width, long["volume"]?.width], [114, nil], "迷你窗: 300 宽时音量和「歌词」两个字都收")
        expectEqual(long["transport"].map { $0.minX >= 6 }, true, "迷你窗: 收完控制条两端仍在窗内")
        // 控制条关着时不给它留位置,歌词一直用到进度条上沿;正好占满时最后一行也不能压在进度条底下。
        for height in [CGFloat(200), 142] {
            let size = miniContent(CGSize(width: 300, height: height)), header: CGFloat = 42
            let full = miniFrames(size, lyricsHeight: size.height - header - 3, volume: false, deckReserve: 0)
            expectEqual([full["lyrics"]?.minY, full["lyrics"]?.maxY, full["bar"]?.minY], [header, size.height - 3, size.height - 3],
                        "迷你窗: 关掉控制条,歌词底边止于进度条上沿(高 \(Int(height)))")
        }
        // 默认大小下每种界面语言都看得到音量键:「歌词」译文长的先收那两个字。
        var noVolume: [String] = [], labelled: [String] = [], noVolumeSearching: [String] = []
        for language in reviewLanguages(sources) {
            let label = ceil((language.text("歌词") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width) + 4
            let f = miniFrames(miniContent(CGSize(width: 420, height: 320)), lyricsHeight: 20, volume: true, label: label)
            if f["volume"] == nil || !f.values.allSatisfy({ $0.minX >= 0 && $0.maxX <= 420 }) { noVolume.append(language.name) }
            if f["middle"].map({ $0.width > 114 }) ?? false { labelled.append(language.name) }
            // 没歌词时中间那格是「搜索歌词…」,文字两边各留 12。
            let search = ceil((language.text("搜索歌词…") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width) + 24
            let empty = miniFrames(miniContent(CGSize(width: 420, height: 320)), lyricsHeight: 20, volume: true, middle: search, label: 0)
            if empty["volume"] == nil || !empty.values.allSatisfy({ $0.minX >= 0 && $0.maxX <= 420 }) { noVolumeSearching.append(language.name) }
        }
        expectEqual(noVolume, [], "迷你窗: 420 宽、有歌词,每种语言都有音量键")
        expectEqual(noVolumeSearching, [], "迷你窗: 420 宽、没歌词,每种语言的「搜索歌词…」和音量键都放得下")
        expectEqual([labelled.contains("zh-hans"), labelled.contains("de")], [true, false],
                    "迷你窗: 420 宽放得下就写「歌词」,放不下先收这两个字")

        let mini = sourceBody("private var miniBody: some View", in: window)
        expectEqual(sourceHas(mini, "MiniWindowScaffold(deckReserve: miniDeckReserve, deckBottomInset: Self.miniDeckBottomInset, barHeight: Self.miniBarHeight, minLyricsHeight: Self.miniSmallestFontSize(fontSize) * 2.5) {"), true,
                    "迷你窗(契约): 用钉住窗底的骨架")
        let two = sourceBody("private func miniTwoLineLyrics(baseFontSize: CGFloat) -> some View", in: window)
        expectEqual(sourceHas(two, ".frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity) .clipped()"), true,
                    "迷你窗(契约): 歌词只在自己那块里画")
        let deck = sourceBody("private var miniDeck: some View", in: window)
        expectEqual(sourceHas(deck, "MiniDeckRow { density in") && sourceHas(deck, "if density.showsVolume { WindowVolumeCapsule(")
                    && deck.contains("miniOffsetPill(showsLabel: density.showsOffsetLabel)"), true,
                    "迷你窗(契约): 控制条按窗宽收「歌词」两个字、收音量")
    }

    // MARK: 滚动指示条(07 章决策 254)
    do {
        let widths: [CGFloat] = [641, 1020, 1475, 1700]
        expectEqual(widths.map { (LyricsWindowScrollIndicator.rightInset(windowWidth: $0) * 100).rounded() / 100 }, [25.64, 40.8, 59, 59],
                    "指示条: 离右缘 min(59, 0.04 × 窗宽)")
        expectEqual((520...2600).allSatisfy {
            LyricsWindowScrollIndicator.rightInset(windowWidth: CGFloat($0)) + 6 < LyricsWindowScrollIndicator.lyricsTrailing(windowWidth: CGFloat($0))
        }, true, "指示条: 任何窗宽都不压歌词")
        let full = sourceBody("private var fullBody: some View", in: window)
        expectEqual(sourceHas(full, "trailing: LyricsWindowScrollIndicator.lyricsTrailing(windowWidth: geo.size.width), indicatorInset: LyricsWindowScrollIndicator.rightInset(windowWidth: geo.size.width))"), true,
                    "指示条(契约): 按整窗宽算,不按歌词那一栏")
        expectEqual(window.contains("indicatorRightInset: indicatorInset,")
                    && window.contains("layerLyricsList(leading: leading, trailing: trailing, indicatorInset: indicatorInset,")
                    && layer.contains("let centerX = bounds.width - (spec?.indicatorRightInset ?? 59)")
                    && window.contains(".padding(.trailing, max(0, indicatorInset - 6))"), true,
                    "指示条(契约): 图层版和 SwiftUI 版用同一个数")
    }

    // MARK: 没词可调时放什么(07 章决策 255)
    do {
        let all: [(LyricsLineDisplay, LyricsWindowTimelineSlot)] = [
            (.words, .timeline), (.plain, .timeline), (.idle, .timeline), (.searching, .timeline), (.engineNotRunning, .timeline),
            (.noLyrics, .search), (.networkDown, .search),
            (.instrumental, .none), (.adBreak, .none), (.radioTalk, .none),
        ]
        for (state, slot) in all {
            expectEqual(LyricsWindowTimelineSlot.resolve(state, usesTranscript: false), slot, "这一格放什么: \(state)")
        }
        expectEqual([LyricsLineDisplay.noLyrics, .networkDown].map { LyricsWindowTimelineSlot.resolve($0, usesTranscript: true) }, [.none, .none],
                    "这一格放什么: 词只来自文字稿时不给搜索,也没有时间轴")
        expectEqual([LyricsLineDisplay.networkDown.offersTimelineControls, LyricsLineDisplay.searching.offersTimelineControls], [true, true],
                    "这一格放什么: 菜单栏面板和灵动岛断网、搜索中照旧留着时间轴")
        let deck = sourceBody("private var miniDeck: some View", in: window)
        expectEqual(sourceHas(deck, "switch timelineSlot { case .timeline: miniOffsetPill(showsLabel: density.showsOffsetLabel) case .search: miniSearchPill case .none: EmptyView() } miniSettingsButton"), true,
                    "这一格放什么(契约): 迷你控制条按它摆,「设置…」在最右")
        expectEqual(sourceHas(sourceBody("private var moreMenuPanel: some View", in: window), "if timelineSlot == .timeline { lyricsOffsetRow"), true,
                    "这一格放什么(契约): 「…」菜单按它收起时间轴")
        expectEqual(sourceHas(window, "LyricsWindowTimelineSlot { .resolve(lyricsLineDisplay, usesTranscript: playback.currentTrackUsesTranscript) }"), true,
                    "这一格放什么(契约): 两处同一个判据")
        let lyrics = sourceBody("private func miniLyrics(fontSize: CGFloat, showsNext: Bool = true, showsSubLines: Bool = true) -> some View", in: window)
        expectEqual(sourceHas(lyrics, "let plainOnly = showsPlainLyrics")
                    && lyrics.contains("plainOnly ? L10n.t(\"仅有纯文本歌词\") : emptyStateSpec.text") && lyrics.contains("L10n.t(\"可在完整窗口中查看\")"), true,
                    "仅有纯文本(契约): 迷你窗照实说,不说暂无歌词")
    }

    // MARK: 旁白焦点框(07 章决策 257)
    do {
        let height: CGFloat = 600
        let first = LyricsAccessibilityFrame.inParentSpace(topDown: CGRect(x: 40, y: 200, width: 300, height: 40), parentHeight: height)
        let second = LyricsAccessibilityFrame.inParentSpace(topDown: CGRect(x: 40, y: 260, width: 300, height: 40), parentHeight: height)
        expectEqual(first, CGRect(x: 40, y: 360, width: 300, height: 40), "旁白焦点框: 换成左下原点")
        expectEqual(first.minY > second.maxY, true, "旁白焦点框: 第一句在第二句上方")
        expectEqual(sourceHas(layer, "LyricsAccessibilityFrame.inParentSpace(topDown: convert(rect, from: document), parentHeight: bounds.height)")
                    && sourceCount(layer, "return accessibilityFrame(document: ") == 2
                    && sourceCount(layer, "setAccessibilityFrameInParentSpace(") == 1, true, "旁白焦点框(契约): 歌词行和署名都经它换算")
        let children = sourceBody("override func accessibilityChildren() -> [Any]?", in: layer)
        expectEqual(sourceHas(children, "if let accessibilityRows { return accessibilityRows }")
                    && sourceHas(children, "accessibilityRows = rows")
                    && sourceHas(sourceBody("private func install(", in: layer), "accessibilityRows = nil"), true,
                    "旁白读歌词(契约): 元素由列表留着,换歌重建")
    }

    // MARK: 纯文本歌词的渐隐(07 章决策 194)
    do {
        for h: CGFloat in [420, 628, 812, 1300] {
            let inset = LyricsWindowEdgeFade.plainTextInsets(viewportHeight: h)
            expectEqual([LyricsWindowEdgeFade.opacity(y: inset.top, viewportHeight: h),
                         LyricsWindowEdgeFade.opacity(y: h - inset.bottom, viewportHeight: h)], [1, 1],
                        "纯文本渐隐: 视口高 \(Int(h)),滚到头时第一句、最后一句都在全显的那一段")
        }
        expectEqual([LyricsWindowEdgeFade.opacity(y: 10, viewportHeight: 600), LyricsWindowEdgeFade.opacity(y: 600, viewportHeight: 600)], [0, 0],
                    "纯文本渐隐: 顶上、底边仍淡掉")
        let page = sourceBody("private func plainLyricsPage(leading: CGFloat, trailing: CGFloat, insets: (top: CGFloat, bottom: CGFloat)) -> some View", in: window)
        expectEqual(window.contains("insets: LyricsWindowEdgeFade.plainTextInsets(viewportHeight: viewport.size.height))")
                    && page.contains(".padding(.top, insets.top)") && page.contains(".padding(.bottom, insets.bottom)")
                    && page.contains("location: LyricsWindowEdgeFade.topSolid") && page.contains("location: LyricsWindowEdgeFade.bottomSolid"), true,
                    "纯文本渐隐(契约): 遮罩和上下留白用同一组数")
    }

    // MARK: 选中的按钮(07 章决策 256)
    do {
        expectEqual([LyricsWindowActivePill.resolve(onArtwork: true), .resolve(onArtwork: false)], [.whiteDisc, .accentDisc],
                    "选中按钮: 有封面白圆,没封面强调色")
        let fill = sourceBody("private var pillActiveFill: Color", in: window), icon = sourceBody("private var pillActiveIconColor: Color", in: window)
        expectEqual(sourceHas(fill, "case .whiteDisc: return Color.white.opacity(0.84) case .accentDisc: return Color.accentColor")
                    && sourceHas(icon, "case .whiteDisc: return Color.black.opacity(0.75) case .accentDisc: return Color.white"), true,
                    "选中按钮(契约): 圆底和字形的颜色")
        expectEqual(sourceHas(window, ".foregroundStyle(pillActiveIconColor) .frame(width: 36 * controlFactor, height: 36 * controlFactor) .background(Circle().fill(pillActiveFill))")
                    && sourceHas(window, ".foregroundStyle(active ? AnyShapeStyle(pillActiveIconColor)")
                    && sourceHas(window, ".background(Circle().fill(active ? pillActiveFill : Color.clear))"), true,
                    "选中按钮(契约): 译文键和歌词 / 播放记录键两处都用它")
    }

    // MARK: 浮层的上下次序(07 章决策 261)
    do {
        let body = sourceBody("private var fullBody: some View", in: window)
        func at(_ needle: String) -> Int? { body.range(of: needle).map { body.utf8.distance(from: body.startIndex, to: $0.lowerBound) } }
        let corner = [at("LyricsWindowActionsCapsule(onArtwork:"), at("lyricsQueuePill(showPlayerPane:"), at("LyricsWindowActionCaption(currentTitle:"),
                      at("WindowVolumeCapsule(onArtwork:"), at("windowActionsCapsule()")]
        let panels = [at(".overlayPreferenceValue(MoreMenuButtonBoundsKey.self)"), at(".overlayPreferenceValue(TranslationMenuButtonBoundsKey.self)"),
                      at(".overlayPreferenceValue(OutputMenuButtonBoundsKey.self)")]
        expectEqual(corner.allSatisfy { $0 != nil } && panels.allSatisfy { $0 != nil }, true, "浮层次序: 认得出常驻按钮和三处弹出面板")
        expectEqual((corner.compactMap { $0 }.max() ?? .max) < (panels.compactMap { $0 }.min() ?? 0), true,
                    "浮层次序(契约): 弹出的面板都画在常驻按钮和说明条之后,小窗口里不被盖住")
    }

    // MARK: 「歌词引擎未运行」的「打开设置」(07 章决策 262)
    do {
        let engineRow = SettingsSearchCatalog.entries.first { $0.titleKey == "歌词引擎" }
        let section = SettingsDeepLink.section(in: SettingsDeepLink.engineServicePath)
        expectEqual([section?.storageKey, section?.value], [engineRow?.sectionKey, engineRow?.sectionValue],
                    "打开引擎设置: 落到「歌词引擎」那一行所在的分段")
        expectEqual(SettingsDeepLink(path: SettingsDeepLink.pagePath(of: SettingsDeepLink.engineServicePath)), .tab("player"),
                    "打开引擎设置: 翻到播放器页")
        expectEqual([SettingsDeepLink.permissionsPath, SettingsDeepLink.playersPath].map { SettingsDeepLink.section(in: $0)?.value },
                    ["permissions", "players"], "打开设置: 权限、播放器两个分段的路径都认得")
        expectEqual(sourceHas(sourceBody("private func openEngineSettings()", in: window), "AppActions.shared.openSettings(path: SettingsDeepLink.engineServicePath)"), true,
                    "打开引擎设置(契约): 歌词窗口按路径翻过去")
        let actions = sourceBody("func requestSettings(path: String)", in: source("lyrimuse/Settings/AppActions.swift"))
        let writes = actions.range(of: "UserDefaults.standard.set(section.value, forKey: section.storageKey)")?.lowerBound
        let turns = actions.range(of: "requestSettings(item)")?.lowerBound
        expectEqual(writes != nil && turns != nil && writes! < turns!, true, "打开设置(契约): 先写分段、再翻页")
        // 只写 `.tab(.player)` 会停在上次的分段。
        expectEqual(appCodeOccurrences(of: "requestSettings(.tab(.player))"), [], "打开设置(契约): 去播放器页的都带分段")
        let mini = sourceBody("private func miniLyrics(fontSize:", in: window)
        expectEqual(sourceHas(mini, "let offersSettings = !plainOnly && emptyStateSpec.offersEngineSettings") && sourceHas(mini, "if offersSettings { miniEngineSettingsButton"), true,
                    "打开引擎设置(契约): 迷你窗口也有这颗按钮")
    }

    // MARK: 长简介底边淡出(07 章决策 263)
    do {
        func shown(_ content: CGFloat, _ offset: CGFloat) -> [CGFloat]? { EditorialNotesScroll.thumb(viewport: 200, content: content, offset: offset).map { [$0.y, $0.height] } }
        expectEqual([shown(150, 0), shown(200, 0)], [nil, nil], "长简介: 放得下就不画滚动条")
        expectEqual([shown(400, 0), shown(400, 100), shown(400, 200)], [[0, 100], [50, 100], [100, 100]], "长简介: 滚动条从顶走到底,滚到底时贴着底边")
        expectEqual([shown(400, -30), shown(400, 260)], [[0, 100], [100, 100]], "长简介: 回弹时滚动条不出界")
        expectEqual(shown(100_000, 0)?.last, 24, "长简介: 再长也留得下能看见的一截")
        let file = source("lyrimuse/UI/EditorialNotes.swift")
        let notes = sourceBody("struct EditorialNotesContent: View {", in: file)
        let scrolling = sourceBody("private struct EditorialScrollingText<Content: View>: View {", in: file)
        expectEqual(sourceHas(notes, "EditorialScrollingText(height: maxTextHeight, ink: primary) { paragraph(card.text) }")
                    && sourceHas(scrolling, "content .padding(.bottom, EditorialNotesScroll.fade)") && sourceHas(scrolling, ".frame(height: height) .mask {")
                    && sourceHas(scrolling, "LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) .frame(height: EditorialNotesScroll.fade)")
                    && scrolling.contains("EditorialNotesScroll.thumb(viewport: height, content: frame.height, offset: -frame.minY)"), true,
                    "长简介(契约): 底边淡出、有滚动条,末尾留出淡出那么高,高度仍是定的")
        expectEqual(sourceHas(notes, "} else { paragraph(card.text) }"), true, "长简介(契约): 短的整段铺开,不加淡出")
    }

    // MARK: 停播页走势图的日均(07 章决策 264)
    do {
        let idle = source("lyrimuse/UI/IdleStandbyView.swift")
        expectEqual(sourceBody("private func plot(size:", in: idle).contains("日均"), false, "停播页走势图(契约): 日均不写在曲线上")
        expectEqual(sourceHas(sourceBody("private var trendCaption: String", in: idle),
                              "String(format: L10n.t(\"近 %1$@ 天 · 日均 %2$@ · 最高 %3$@（%4$@）\"), \"\\(Self.sparkDays)\", Self.grouped(average), Self.grouped(peak),"), true,
                    "停播页走势图(契约): 日均写在图下面那行说明里")
    }

    // MARK: 取 App 名不带「.app」
    for (path, variable) in [("lyrimuse/LyricsManager/LyricsExternalEditor.swift", "app"), ("lyrimuse/Settings/AccessibilityPermission.swift", "$0"),
                             ("lyrimuse/Settings/BrowserPairing.swift", "url"), ("lyrimuse/SettingsView.swift", "url")] {
        let text = source(path)
        expectEqual(sourceHas(text, "LocalizedAppName.name(bundleURL: \(variable), uiLanguage: L10n.current) ?? \(variable).deletingPathExtension().lastPathComponent")
                    && !text.contains("displayName(atPath:"), true, "App 名(契约): \(path.split(separator: "/").last ?? "") 不用带后缀的取名")
    }

    // MARK: 没连账号的播放记录
    do {
        let panel = source("lyrimuse/UI/RecentListensPanel.swift")
        expectEqual(sourceCount(panel, "Text(L10n.t(\"播放记录\"))") == 2 && !panel.contains("L10n.t(\"最近播放\")"), true,
                    "播放记录(契约): 连没连账号标题都叫播放记录")
        expectEqual(panel.contains("Text(L10n.t(\"暂无播放记录\"))")
                    && panel.contains("Text(L10n.t(\"这里显示本机记录的播放，连接账号可同步\"))") && !panel.contains("L10n.t(\"待补交的收听\")"), true,
                    "没连账号的播放记录(契约): 标题叫播放记录,空着时说这里是什么")
    }
}
